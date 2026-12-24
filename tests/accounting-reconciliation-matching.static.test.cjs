const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = process.cwd();
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const migration = read('supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql');
const runtime = read('supabase/tests/accounting_reconciliation_v2_behavior.sql');
const controller = read('js/accounting-reconciliation-v2.js');

const between = (source, startText, endText) => {
    const start = source.indexOf(startText);
    assert.notEqual(start, -1, 'Missing SQL function start: ' + startText);
    const end = source.indexOf(endText, start);
    assert.notEqual(end, -1, 'Missing SQL function end: ' + endText);
    return source.slice(start, end);
};

test('matching RPC is authenticated, permission-gated and serialized by church/account', () => {
    const match = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_match_reconciliation_line_v2(',
        'ALTER FUNCTION public.accounting_match_reconciliation_line_v2('
    );
    assert.match(match, /auth\.uid\(\)/);
    assert.match(match, /accounting\.reconciliation\.manage/);
    assert.match(match, /pg_advisory_xact_lock/);
    assert.match(match, /FOR UPDATE/);
    assert.match(match, /Matches can only change on draft or returned reconciliations/);
});

test('matching RPC enforces native account currency, movement direction, precision and both line capacities', () => {
    const match = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_match_reconciliation_line_v2(',
        'ALTER FUNCTION public.accounting_match_reconciliation_line_v2('
    );
    assert.match(match, /Journal line native currency does not match the reconciliation account/);
    assert.match(match, /Statement direction does not match the native ledger movement side/);
    assert.match(match, /accounting_currency_minor_unit/);
    assert.match(match, /Matched amount exceeds remaining statement-line or native journal-line capacity/);
    assert.match(match, /These two lines are already matched/);
    assert.match(match, /functional_matched_amount/);
    assert.match(match, /reconciliation_match_created/);
});

test('unmatch RPC is permission-gated, state-locked and audited', () => {
    const unmatch = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_unmatch_reconciliation_line_v2(',
        'ALTER FUNCTION public.accounting_unmatch_reconciliation_line_v2('
    );
    assert.match(unmatch, /accounting\.reconciliation\.manage/);
    assert.match(unmatch, /Matches can only be removed from draft or returned reconciliations/);
    assert.match(unmatch, /DELETE FROM public\.accounting_reconciliation_matches/);
    assert.match(unmatch, /reconciliation_match_removed/);
});

test('runtime contract creates posted ledger movements and exercises split/partial matching', () => {
    assert.match(runtime, /accounting_create_journal\(/);
    assert.match(runtime, /accounting_submit_journal\(/);
    assert.match(runtime, /accounting_post_journal\(/);
    assert.match(runtime, /accounting_match_reconciliation_line_v2/);
    assert.match(runtime, /Expected six split\/partial reconciliation match rows/);
    assert.match(runtime, /Expected the same statement\/journal pair accepted a duplicate match row|same statement\/journal pair accepted a duplicate match row/i);
    assert.match(runtime, /Statement matching accepted an allocation beyond the remaining statement-line amount/);
    assert.match(runtime, /same-account ledger credit movement/);
    assert.match(runtime, /UGX reconciliation match accepted fractional minor units/);
});

test('runtime contract proves release of matching capacity and submitted-state locking', () => {
    assert.match(runtime, /accounting_unmatch_reconciliation_line_v2/);
    assert.match(runtime, /Removing a partial match did not release 500 native units/);
    assert.match(runtime, /Submitted reconciliation unexpectedly allowed a match to be removed/);
    assert.match(runtime, /ROLLBACK/);
});

test('frontend submits a native amount and reloads the authoritative match state', () => {
    assert.match(controller, /parseAmount\(amountInput\?\.value,\s*'Matching amount',\s*nativeCurrency,\s*false\)/);
    assert.match(controller, /accounting_match_reconciliation_line_v2/);
    assert.match(controller, /accounting_unmatch_reconciliation_line_v2/);
    assert.match(controller, /await openReconciliation\(state\.selectedReconciliation\)/);
});
