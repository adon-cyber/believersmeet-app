const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql'),
    'utf8'
);
const runtime = fs.readFileSync(
    path.join(root, 'supabase/tests/accounting_reconciliation_v2_behavior.sql'),
    'utf8'
);

test('Reconciliation V2 completion requires an approved state and blocks the preparer', () => {
    const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.accounting_complete_reconciliation_v2(');
    assert.notEqual(start, -1, 'Missing Reconciliation V2 completion RPC');

    const bodyStart = migration.indexOf('$function$', start);
    const bodyEnd = migration.indexOf('$function$', bodyStart + '$function$'.length);
    assert.notEqual(bodyStart, -1);
    assert.notEqual(bodyEnd, -1);
    const body = migration.slice(bodyStart, bodyEnd);

    assert.match(body, /v_status\s*<>\s*'approved'/i);
    assert.match(body, /v_prepared\s*=\s*v_actor/i);
    assert.match(body, /accounting\.reconciliation\.approve/);
    assert.match(body, /accounting\.reconciliation\.manage/);
    assert.match(body, /status\s*=\s*'completed'/i);
    assert.match(body, /reconciliation_completed/);
    assert.match(body, /completed_by\s*=\s*v_actor/i);
});

test('runtime fixture covers preparer denial, independent completion and duplicate completion denial', () => {
    assert.match(runtime, /preparer unexpectedly completed their own approved reconciliation/i);
    assert.match(runtime, /Denied preparer completion changed the approved reconciliation state/i);
    assert.match(runtime, /Independent Financial Approver who approved may complete/i);
    assert.match(runtime, /A completed reconciliation was completed a second time/i);
    assert.match(runtime, /reconciliation_completed/);
    assert.match(runtime, /exactly one reconciliation completion audit record/i);
});
