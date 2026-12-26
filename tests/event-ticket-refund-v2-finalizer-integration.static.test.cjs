const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..');
const read = (relativePath) => fs.readFileSync(path.join(root, relativePath), 'utf8');

const accounting = read('supabase/migrations/20261121100000_accounting_double_entry_journals.sql');
const eventAccounting = read('supabase/migrations/20261129190000_event_ticket_deferred_revenue_accounting.sql');
const ticketMulticurrency = read('supabase/migrations/20261130100000_event_ticket_multicurrency_foundation.sql');
const capacity = read('supabase/migrations/20261224160000_event_capacity_v1.sql');
const checkin = read('supabase/migrations/20261208141907_secure_event_ticket_checkin.sql');
const attendeeFulfilment = read('supabase/migrations/20261129200000_event_ticket_attendee_registration_integration.sql');
const refundV2 = read('supabase/migrations/20261226180000_event_ticket_refund_v2_ledger.sql');

function functionBody(source, declaration) {
    const start = source.indexOf(declaration);
    assert.notEqual(start, -1, 'missing function declaration: ' + declaration);
    const end = source.indexOf('$function$', start + declaration.length);
    assert.notEqual(end, -1, 'missing function body terminator for: ' + declaration);
    return source.slice(start, end + '$function$'.length);
}

test('refund Accounting source event and journal types require a dedicated V2 extension', () => {
    assert.match(eventAccounting, /CHECK \(event_type IN \([\s\S]*?'ticket_payment_completed'[\s\S]*?'ticket_payment_reversed'[\s\S]*?'ticket_revenue_recognized'[\s\S]*?\)\) NOT VALID/);
    assert.match(eventAccounting, /CHECK \(source_type IN \([\s\S]*?'event_ticket_payment'[\s\S]*?'event_ticket_revenue'[\s\S]*?\)\) NOT VALID/);
    assert.doesNotMatch(eventAccounting, /ticket_refund_settled|event_ticket_refund/);

    const sourceGuard = functionBody(
        ticketMulticurrency,
        'CREATE OR REPLACE FUNCTION public.accounting_source_event_currency_precision_guard()'
    );
    const ticketEventBranch = sourceGuard.slice(
        sourceGuard.indexOf('IF NEW.event_type IN ('),
        sourceGuard.indexOf(') THEN', sourceGuard.indexOf('IF NEW.event_type IN (')) + 7
    );
    assert.match(ticketEventBranch, /ticket_payment_completed/);
    assert.match(ticketEventBranch, /ticket_payment_reversed/);
    assert.match(ticketEventBranch, /ticket_revenue_recognized/);
    assert.doesNotMatch(ticketEventBranch, /ticket_refund_settled/);

    const journalBuilder = functionBody(
        eventAccounting,
        'CREATE FUNCTION public.accounting_event_ticket_create_journal('
    );
    assert.match(journalBuilder, /p_source_type NOT IN \('event_ticket_payment','event_ticket_revenue'\)/);
    assert.match(journalBuilder, /approval_required = v_totals\.total_debits >= v_threshold/);
});

test('refund journal posting must use the existing independent Accounting approval and posting gates', () => {
    const approval = functionBody(accounting, 'CREATE FUNCTION public.accounting_approve_journal(');
    const posting = functionBody(accounting, 'CREATE FUNCTION public.accounting_post_journal(');

    assert.match(approval, /accounting\.journals\.approve/);
    assert.match(approval, /Only submitted journals can be approved/);
    assert.match(approval, /journal creator cannot approve their own journal/i);

    assert.match(posting, /accounting\.journals\.post/);
    assert.match(posting, /v_actual_debits <> v_actual_credits/);
    assert.match(posting, /Every fund represented in a journal must balance independently/);
    assert.match(posting, /requires independent approval before posting/);
    assert.match(posting, /Journal cannot post because its accounting period is not open/);
    assert.match(posting, /a\.is_active IS NOT TRUE OR a\.allow_direct_posting IS NOT TRUE/);
    assert.match(posting, /status = 'journal_posted'/);
});

test('refund seat release must explicitly acquire the Capacity V1 event lock', () => {
    const capacityGuard = functionBody(
        capacity,
        'CREATE FUNCTION private.enforce_event_ticket_order_capacity()'
    );
    const earlyReturn = capacityGuard.indexOf('IF NOT v_new_order_occupies_seat THEN');
    const eventLock = capacityGuard.indexOf('PERFORM private.lock_event_capacity(NEW.event_id)');

    assert.notEqual(earlyReturn, -1);
    assert.notEqual(eventLock, -1);
    assert.ok(earlyReturn < eventLock, 'the current trigger returns before taking the event lock when a new state releases a seat');
    assert.match(capacity, /CREATE FUNCTION private\.lock_event_capacity\(p_event_id uuid\)/);
    assert.match(capacity, /pg_advisory_xact_lock\(/);
});

test('check-in and payment fulfilment currently have opposite row-lock order and require a reconciled concurrency contract', () => {
    const checkinFunction = functionBody(
        checkin,
        'CREATE OR REPLACE FUNCTION public.event_ticket_check_in('
    );
    const registrationLock = checkinFunction.indexOf('FOR UPDATE OF r');
    const ticketPaymentLock = checkinFunction.indexOf('FOR SHARE OF o, t');

    assert.notEqual(registrationLock, -1);
    assert.notEqual(ticketPaymentLock, -1);
    assert.ok(registrationLock < ticketPaymentLock, 'check-in locks registration before linked order and transaction');

    const fulfilmentFunction = functionBody(
        attendeeFulfilment,
        'CREATE OR REPLACE FUNCTION public.event_ticket_process_verified_transaction('
    );
    const transactionLock = fulfilmentFunction.indexOf('FROM public.transactions t');
    const orderLock = fulfilmentFunction.indexOf('FROM public.event_ticket_orders o');
    const syncRegistration = fulfilmentFunction.indexOf('public.event_ticket_sync_registration(v_order.id)');

    assert.notEqual(transactionLock, -1);
    assert.notEqual(orderLock, -1);
    assert.notEqual(syncRegistration, -1);
    assert.ok(transactionLock < orderLock && orderLock < syncRegistration,
        'fulfilment locks transaction and order before registration synchronization');
});

test('completed-payment replay cannot reactivate a refund-finalized ticket', () => {
    const fulfilmentFunction = functionBody(
        attendeeFulfilment,
        'CREATE OR REPLACE FUNCTION public.event_ticket_process_verified_transaction('
    );
    assert.match(fulfilmentFunction, /v_order\.payment_status IN \('REVERSED', 'REFUNDED'\)/);
    assert.match(fulfilmentFunction, /v_order\.ticket_status = 'REVOKED'/);
    assert.match(fulfilmentFunction, /A reversed or revoked ticket order cannot be reactivated by a completion notification/);
});

test('V2 ledger remains a non-finalizing source tranche until the approved Accounting/admission policy exists', () => {
    assert.match(refundV2, /event_ticket_refund_settlement_evidence/);
    assert.match(refundV2, /event_ticket_refund_settlement_verifications/);
    assert.match(refundV2, /event_ticket_refund_claim_provider_submission/);
    assert.doesNotMatch(refundV2, /CREATE FUNCTION public\.event_ticket_refund_finalize/i);
    assert.doesNotMatch(refundV2, /UPDATE\s+public\.event_ticket_orders/i);
    assert.doesNotMatch(refundV2, /INSERT\s+INTO\s+public\.accounting_source_events/i);
});
, start + declaration.length);
    assert.notEqual(end, -1, 'missing function body terminator for: ' + declaration);
    const semicolon = source.indexOf(';', end + '$function

test('refund Accounting source event and journal types require a dedicated V2 extension', () => {
    assert.match(eventAccounting, /CHECK \(event_type IN \([\s\S]*?'ticket_payment_completed'[\s\S]*?'ticket_payment_reversed'[\s\S]*?'ticket_revenue_recognized'[\s\S]*?\)\) NOT VALID/);
    assert.match(eventAccounting, /CHECK \(source_type IN \([\s\S]*?'event_ticket_payment'[\s\S]*?'event_ticket_revenue'[\s\S]*?\)\) NOT VALID/);
    assert.doesNotMatch(eventAccounting, /ticket_refund_settled|event_ticket_refund/);

    const sourceGuard = functionBody(
        ticketMulticurrency,
        'CREATE OR REPLACE FUNCTION public.accounting_source_event_currency_precision_guard()'
    );
    const ticketEventBranch = sourceGuard.slice(
        sourceGuard.indexOf('IF NEW.event_type IN ('),
        sourceGuard.indexOf(') THEN', sourceGuard.indexOf('IF NEW.event_type IN (')) + 7
    );
    assert.match(ticketEventBranch, /ticket_payment_completed/);
    assert.match(ticketEventBranch, /ticket_payment_reversed/);
    assert.match(ticketEventBranch, /ticket_revenue_recognized/);
    assert.doesNotMatch(ticketEventBranch, /ticket_refund_settled/);

    const journalBuilder = functionBody(
        eventAccounting,
        'CREATE FUNCTION public.accounting_event_ticket_create_journal('
    );
    assert.match(journalBuilder, /p_source_type NOT IN \('event_ticket_payment','event_ticket_revenue'\)/);
    assert.match(journalBuilder, /approval_required = v_totals\.total_debits >= v_threshold/);
});

test('refund journal posting must use the existing independent Accounting approval and posting gates', () => {
    const approval = functionBody(accounting, 'CREATE FUNCTION public.accounting_approve_journal(');
    const posting = functionBody(accounting, 'CREATE FUNCTION public.accounting_post_journal(');

    assert.match(approval, /accounting\.journals\.approve/);
    assert.match(approval, /Only submitted journals can be approved/);
    assert.match(approval, /journal creator cannot approve their own journal/i);

    assert.match(posting, /accounting\.journals\.post/);
    assert.match(posting, /v_actual_debits <> v_actual_credits/);
    assert.match(posting, /Every fund represented in a journal must balance independently/);
    assert.match(posting, /requires independent approval before posting/);
    assert.match(posting, /Journal cannot post because its accounting period is not open/);
    assert.match(posting, /a\.is_active IS NOT TRUE OR a\.allow_direct_posting IS NOT TRUE/);
    assert.match(posting, /status = 'journal_posted'/);
});

test('refund seat release must explicitly acquire the Capacity V1 event lock', () => {
    const capacityGuard = functionBody(
        capacity,
        'CREATE FUNCTION private.enforce_event_ticket_order_capacity()'
    );
    const earlyReturn = capacityGuard.indexOf('IF NOT v_new_order_occupies_seat THEN');
    const eventLock = capacityGuard.indexOf('PERFORM private.lock_event_capacity(NEW.event_id)');

    assert.notEqual(earlyReturn, -1);
    assert.notEqual(eventLock, -1);
    assert.ok(earlyReturn < eventLock, 'the current trigger returns before taking the event lock when a new state releases a seat');
    assert.match(capacity, /CREATE FUNCTION private\.lock_event_capacity\(p_event_id uuid\)/);
    assert.match(capacity, /pg_advisory_xact_lock\(/);
});

test('check-in and payment fulfilment currently have opposite row-lock order and require a reconciled concurrency contract', () => {
    const checkinFunction = functionBody(
        checkin,
        'CREATE OR REPLACE FUNCTION public.event_ticket_check_in('
    );
    const registrationLock = checkinFunction.indexOf('FOR UPDATE OF r');
    const ticketPaymentLock = checkinFunction.indexOf('FOR SHARE OF o, t');

    assert.notEqual(registrationLock, -1);
    assert.notEqual(ticketPaymentLock, -1);
    assert.ok(registrationLock < ticketPaymentLock, 'check-in locks registration before linked order and transaction');

    const fulfilmentFunction = functionBody(
        attendeeFulfilment,
        'CREATE OR REPLACE FUNCTION public.event_ticket_process_verified_transaction('
    );
    const transactionLock = fulfilmentFunction.indexOf('FROM public.transactions t');
    const orderLock = fulfilmentFunction.indexOf('FROM public.event_ticket_orders o');
    const syncRegistration = fulfilmentFunction.indexOf('public.event_ticket_sync_registration(v_order.id)');

    assert.notEqual(transactionLock, -1);
    assert.notEqual(orderLock, -1);
    assert.notEqual(syncRegistration, -1);
    assert.ok(transactionLock < orderLock && orderLock < syncRegistration,
        'fulfilment locks transaction and order before registration synchronization');
});

test('completed-payment replay cannot reactivate a refund-finalized ticket', () => {
    const fulfilmentFunction = functionBody(
        attendeeFulfilment,
        'CREATE OR REPLACE FUNCTION public.event_ticket_process_verified_transaction('
    );
    assert.match(fulfilmentFunction, /v_order\.payment_status IN \('REVERSED', 'REFUNDED'\)/);
    assert.match(fulfilmentFunction, /v_order\.ticket_status = 'REVOKED'/);
    assert.match(fulfilmentFunction, /A reversed or revoked ticket order cannot be reactivated by a completion notification/);
});

test('V2 ledger remains a non-finalizing source tranche until the approved Accounting/admission policy exists', () => {
    assert.match(refundV2, /event_ticket_refund_settlement_evidence/);
    assert.match(refundV2, /event_ticket_refund_settlement_verifications/);
    assert.match(refundV2, /event_ticket_refund_claim_provider_submission/);
    assert.doesNotMatch(refundV2, /CREATE FUNCTION public\.event_ticket_refund_finalize/i);
    assert.doesNotMatch(refundV2, /UPDATE\s+public\.event_ticket_orders/i);
    assert.doesNotMatch(refundV2, /INSERT\s+INTO\s+public\.accounting_source_events/i);
});
.length);
    assert.notEqual(semicolon, -1, 'missing function statement terminator for: ' + declaration);
    return source.slice(start, semicolon + 1);
}

test('refund Accounting source event and journal types require a dedicated V2 extension', () => {
    assert.match(eventAccounting, /CHECK \(event_type IN \([\s\S]*?'ticket_payment_completed'[\s\S]*?'ticket_payment_reversed'[\s\S]*?'ticket_revenue_recognized'[\s\S]*?\)\) NOT VALID/);
    assert.match(eventAccounting, /CHECK \(source_type IN \([\s\S]*?'event_ticket_payment'[\s\S]*?'event_ticket_revenue'[\s\S]*?\)\) NOT VALID/);
    assert.doesNotMatch(eventAccounting, /ticket_refund_settled|event_ticket_refund/);

    const sourceGuard = functionBody(
        ticketMulticurrency,
        'CREATE OR REPLACE FUNCTION public.accounting_source_event_currency_precision_guard()'
    );
    const ticketEventBranch = sourceGuard.slice(
        sourceGuard.indexOf('IF NEW.event_type IN ('),
        sourceGuard.indexOf(') THEN', sourceGuard.indexOf('IF NEW.event_type IN (')) + 7
    );
    assert.match(ticketEventBranch, /ticket_payment_completed/);
    assert.match(ticketEventBranch, /ticket_payment_reversed/);
    assert.match(ticketEventBranch, /ticket_revenue_recognized/);
    assert.doesNotMatch(ticketEventBranch, /ticket_refund_settled/);

    const journalBuilder = functionBody(
        eventAccounting,
        'CREATE FUNCTION public.accounting_event_ticket_create_journal('
    );
    assert.match(journalBuilder, /p_source_type NOT IN \('event_ticket_payment','event_ticket_revenue'\)/);
    assert.match(journalBuilder, /approval_required = v_totals\.total_debits >= v_threshold/);
});

test('refund journal posting must use the existing independent Accounting approval and posting gates', () => {
    const approval = functionBody(accounting, 'CREATE FUNCTION public.accounting_approve_journal(');
    const posting = functionBody(accounting, 'CREATE FUNCTION public.accounting_post_journal(');

    assert.match(approval, /accounting\.journals\.approve/);
    assert.match(approval, /Only submitted journals can be approved/);
    assert.match(approval, /journal creator cannot approve their own journal/i);

    assert.match(posting, /accounting\.journals\.post/);
    assert.match(posting, /v_actual_debits <> v_actual_credits/);
    assert.match(posting, /Every fund represented in a journal must balance independently/);
    assert.match(posting, /requires independent approval before posting/);
    assert.match(posting, /Journal cannot post because its accounting period is not open/);
    assert.match(posting, /a\.is_active IS NOT TRUE OR a\.allow_direct_posting IS NOT TRUE/);
    assert.match(posting, /status = 'journal_posted'/);
});

test('refund seat release must explicitly acquire the Capacity V1 event lock', () => {
    const capacityGuard = functionBody(
        capacity,
        'CREATE FUNCTION private.enforce_event_ticket_order_capacity()'
    );
    const earlyReturn = capacityGuard.indexOf('IF NOT v_new_order_occupies_seat THEN');
    const eventLock = capacityGuard.indexOf('PERFORM private.lock_event_capacity(NEW.event_id)');

    assert.notEqual(earlyReturn, -1);
    assert.notEqual(eventLock, -1);
    assert.ok(earlyReturn < eventLock, 'the current trigger returns before taking the event lock when a new state releases a seat');
    assert.match(capacity, /CREATE FUNCTION private\.lock_event_capacity\(p_event_id uuid\)/);
    assert.match(capacity, /pg_advisory_xact_lock\(/);
});

test('check-in and payment fulfilment currently have opposite row-lock order and require a reconciled concurrency contract', () => {
    const checkinFunction = functionBody(
        checkin,
        'CREATE OR REPLACE FUNCTION public.event_ticket_check_in('
    );
    const registrationLock = checkinFunction.indexOf('FOR UPDATE OF r');
    const ticketPaymentLock = checkinFunction.indexOf('FOR SHARE OF o, t');

    assert.notEqual(registrationLock, -1);
    assert.notEqual(ticketPaymentLock, -1);
    assert.ok(registrationLock < ticketPaymentLock, 'check-in locks registration before linked order and transaction');

    const fulfilmentFunction = functionBody(
        attendeeFulfilment,
        'CREATE OR REPLACE FUNCTION public.event_ticket_process_verified_transaction('
    );
    const transactionLock = fulfilmentFunction.indexOf('FROM public.transactions t');
    const orderLock = fulfilmentFunction.indexOf('FROM public.event_ticket_orders o');
    const syncRegistration = fulfilmentFunction.indexOf('public.event_ticket_sync_registration(v_order.id)');

    assert.notEqual(transactionLock, -1);
    assert.notEqual(orderLock, -1);
    assert.notEqual(syncRegistration, -1);
    assert.ok(transactionLock < orderLock && orderLock < syncRegistration,
        'fulfilment locks transaction and order before registration synchronization');
});

test('completed-payment replay cannot reactivate a refund-finalized ticket', () => {
    const fulfilmentFunction = functionBody(
        attendeeFulfilment,
        'CREATE OR REPLACE FUNCTION public.event_ticket_process_verified_transaction('
    );
    assert.match(fulfilmentFunction, /v_order\.payment_status IN \('REVERSED', 'REFUNDED'\)/);
    assert.match(fulfilmentFunction, /v_order\.ticket_status = 'REVOKED'/);
    assert.match(fulfilmentFunction, /A reversed or revoked ticket order cannot be reactivated by a completion notification/);
});

test('V2 ledger remains a non-finalizing source tranche until the approved Accounting/admission policy exists', () => {
    assert.match(refundV2, /event_ticket_refund_settlement_evidence/);
    assert.match(refundV2, /event_ticket_refund_settlement_verifications/);
    assert.match(refundV2, /event_ticket_refund_claim_provider_submission/);
    assert.doesNotMatch(refundV2, /CREATE FUNCTION public\.event_ticket_refund_finalize/i);
    assert.doesNotMatch(refundV2, /UPDATE\s+public\.event_ticket_orders/i);
    assert.doesNotMatch(refundV2, /INSERT\s+INTO\s+public\.accounting_source_events/i);
});
