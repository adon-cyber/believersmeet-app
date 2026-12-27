const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql'),
    'utf8'
);
const journalWorkflow = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261209091856_accounting_native_journal_and_fx_workflows.sql'),
    'utf8'
);
const receiptMigration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261129190000_event_ticket_deferred_revenue_accounting.sql'),
    'utf8'
);
const runtime = fs.readFileSync(
    path.join(root, 'supabase/tests/accounting_reconciliation_v2_behavior.sql'),
    'utf8'
);

function functionBody(source, name) {
    const escapedName = name.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\    const start = source.indexOf('CREATE OR REPLACE FUNCTION public.' + name + '(');
    assert.notEqual(start, -1, 'Missing SQL function ' + name);');
    const declaration = new RegExp('CREATE(?: OR REPLACE)? FUNCTION public\\\\.' + escapedName + '\\\\s*\\\\(', 'i');
    const match = declaration.exec(source);
    const start = match ? match.index : -1;
    assert.notEqual(start, -1, 'Missing SQL function ' + name);
    const bodyStart = source.indexOf('$function$', start);
    const bodyEnd = source.indexOf('$function$', bodyStart + '$function$'.length);
    assert.notEqual(bodyStart, -1);
    assert.notEqual(bodyEnd, -1);
    return source.slice(bodyStart, bodyEnd);
}

test('Pesapal event-ticket Accounting capture is service-role-only and idempotent', () => {
    const body = functionBody(migration, 'accounting_process_event_ticket_transaction');
    assert.match(body, /auth\.role\(\)/i);
    assert.match(body, /payment_type\s+IS DISTINCT FROM\s+'event_ticket'/i);
    assert.match(body, /payment_method/i);
    assert.match(body, /pesapal_completed_at/i);
    assert.match(body, /ticket_payment_completed/i);
    assert.match(body, /ON CONFLICT\s*\(church_id,\s*source_type,\s*source_transaction_id,\s*event_type\)\s*DO NOTHING/i);

    const grantStart = migration.indexOf('ALTER FUNCTION public.accounting_process_event_ticket_transaction(uuid)');
    const grantEnd = migration.indexOf('-- accounting_set_event_ticket_mapping', grantStart);
    const grants = migration.slice(grantStart, grantEnd);
    assert.match(grants, /REVOKE ALL ON FUNCTION public\.accounting_process_event_ticket_transaction\(uuid\) FROM PUBLIC, anon, authenticated, service_role/i);
    assert.match(grants, /GRANT EXECUTE ON FUNCTION public\.accounting_process_event_ticket_transaction\(uuid\) TO service_role/i);
    assert.doesNotMatch(grants, /TO authenticated/i);
});

test('ticket recognition requires issued fulfillment, explicit delivery, and a posted deferred receipt', () => {
    const body = functionBody(migration, 'accounting_event_ticket_try_recognize_order');
    assert.match(body, /payment_status IS DISTINCT FROM 'COMPLETED'/i);
    assert.match(body, /ticket_status IS DISTINCT FROM 'ISSUED'/i);
    assert.match(body, /event_ticket_delivery_confirmations/);
    assert.match(body, /waiting_for_event_delivery_confirmation/);
    assert.match(body, /waiting_for_payment_journal_posting/);
    assert.match(body, /v_payment_journal\.status IS DISTINCT FROM 'posted'/i);
    assert.match(body, /ticket_revenue_recognized/);
    assert.match(body, /ON CONFLICT\s*\(church_id,\s*source_type,\s*source_transaction_id,\s*event_type\)\s*DO NOTHING/i);

    const start = migration.indexOf('ALTER FUNCTION public.accounting_event_ticket_try_recognize_order(uuid)');
    const end = migration.indexOf('-- accounting_process_event_ticket_transaction', start);
    const grants = migration.slice(start, end);
    assert.match(grants, /REVOKE ALL ON FUNCTION public\.accounting_event_ticket_try_recognize_order\(uuid\) FROM PUBLIC, anon, authenticated, service_role/i);
    assert.doesNotMatch(grants, /GRANT EXECUTE/i);
});

test('delivery confirmation requires event-management authority and fully issued paid tickets', () => {
    const body = functionBody(migration, 'accounting_confirm_event_ticket_delivery');
    assert.match(body, /public\.can_manage_event\(e\.id\)/i);
    assert.match(body, /pricing_type IS DISTINCT FROM 'paid'/i);
    assert.match(body, /payment_status = 'COMPLETED'/i);
    assert.match(body, /ticket_status <> 'ISSUED'/i);
    assert.match(body, /ON CONFLICT \(event_id\) DO NOTHING/i);
    assert.match(body, /accounting_event_ticket_try_recognize_order/);
    assert.match(body, /idempotent_confirmation/);
});

test('receipt journal posting retries recognition only after the payment journal is posted', () => {
    const body = functionBody(receiptMigration, 'accounting_event_ticket_receipt_posted_trigger');
    assert.match(body, /NEW\.status = 'posted'/i);
    assert.match(body, /OLD\.status IS DISTINCT FROM NEW\.status/i);
    assert.match(body, /NEW\.source_type = 'event_ticket_payment'/i);
    assert.match(body, /accounting_event_ticket_try_recognize_order/);
    assert.match(receiptMigration, /AFTER UPDATE OF status ON public\.accounting_journals/i);
    assert.match(receiptMigration, /WHEN \(NEW\.status = 'posted'\)/i);
});

test('journal posting advances its source event to journal_posted', () => {
    const body = functionBody(journalWorkflow, 'accounting_post_journal');
    assert.match(body, /UPDATE public\.accounting_source_events[\s\S]*?SET status = 'journal_posted'/i);
    assert.match(body, /AND status = 'journal_created'/i);
});

test('runtime fixture covers deferred receipt, early-recognition denial, delivery and both ledger journals', () => {
    assert.match(runtime, /accounting_process_event_ticket_transaction/);
    assert.match(runtime, /idempotent_replay/);
    assert.match(runtime, /accounting_confirm_event_ticket_delivery/);
    assert.match(runtime, /waiting_for_receipt_posting_or_capture/);
    assert.match(runtime, /Ticket revenue was recognized before the deferred receipt journal posted/i);
    assert.match(runtime, /accounting_approve_journal/);
    assert.match(runtime, /accounting_post_journal/);
    assert.match(runtime, /ticket_revenue_recognized/);
    assert.match(runtime, /v_clearing_debit IS DISTINCT FROM 10000/i);
    assert.match(runtime, /v_deferred_receipt_credit IS DISTINCT FROM 10000/i);
    assert.match(runtime, /v_deferred_revenue_debit IS DISTINCT FROM 10000/i);
    assert.match(runtime, /v_ticket_income_credit IS DISTINCT FROM 10000/i);
    assert.match(runtime, /ROLLBACK;/);
});
