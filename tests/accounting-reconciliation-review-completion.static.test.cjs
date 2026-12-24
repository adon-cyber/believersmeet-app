const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = process.cwd();
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const migration = read('supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql');
const periodAuditMigration = read('supabase/migrations/20261224124500_allow_period_close_audit_actions.sql');
const nativeAuditMigration = read('supabase/migrations/20261214113000_accounting_native_multicurrency_audit_actions.sql');
const runtime = read('supabase/tests/accounting_reconciliation_v2_behavior.sql');

const between = (source, startText, endText) => {
    const start = source.indexOf(startText);
    assert.notEqual(start, -1, 'Missing function start: ' + startText);
    const end = source.indexOf(endText, start);
    assert.notEqual(end, -1, 'Missing function end: ' + endText);
    return source.slice(start, end);
};

test('approval requires an independent authorized reviewer and revalidates submitted evidence', () => {
    const approval = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_approve_reconciliation_v2(',
        'ALTER FUNCTION public.accounting_approve_reconciliation_v2('
    );
    assert.match(approval, /accounting\.reconciliation\.approve/);
    assert.match(approval, /v_actor=v_prepared OR v_actor=v_submitted/);
    assert.match(approval, /Native or functional ledger changed after submission/);
    assert.match(approval, /Statement matching is incomplete or has changed/);
    assert.match(approval, /reconciliation_approved/);
});

test('return requires an independent approver and a 10–500 character reason', () => {
    const returned = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_return_reconciliation_v2(',
        'ALTER FUNCTION public.accounting_return_reconciliation_v2('
    );
    assert.match(returned, /BETWEEN 10 AND 500/);
    assert.match(returned, /accounting\.reconciliation\.approve/);
    assert.match(returned, /v_actor=v_prepared OR v_actor=v_submitted/);
    assert.match(returned, /status='returned'/);
    assert.match(returned, /reconciliation_returned/);
});

test('completion is a separate approved-state transition with preparer and permission controls', () => {
    const complete = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_complete_reconciliation_v2(',
        'ALTER FUNCTION public.accounting_complete_reconciliation_v2('
    );
    assert.match(complete, /v_status<>'approved'/);
    assert.match(complete, /v_prepared=v_actor/);
    assert.match(complete, /accounting\.reconciliation\.approve/);
    assert.match(complete, /accounting\.reconciliation\.manage/);
    assert.match(complete, /status='completed'/);
    assert.match(complete, /reconciliation_completed/);
});

test('period close requires a completed reconciliation for every active account through period end', () => {
    const ready = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_assert_period_close_ready(',
        'ALTER FUNCTION public.accounting_assert_period_close_ready('
    );
    assert.match(ready, /ra\.is_active IS TRUE/);
    assert.match(ready, /r\.status = 'completed'/);
    assert.match(ready, /st\.status = 'reconciled'/);
    assert.match(ready, /st\.statement_start_date <= p_period_end/);
    assert.match(ready, /st\.statement_end_date >= p_period_end/);

    const close = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_close_period(',
        'ALTER FUNCTION public.accounting_close_period('
    );
    assert.match(close, /accounting_assert_period_close_ready/);
    assert.match(close, /fully elapsed in the church timezone/);
    assert.match(close, /accounting_period_closed/);
});

test('period reopen requires a separate authorized actor and is audited', () => {
    const reopen = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_reopen_period(',
        'ALTER FUNCTION public.accounting_reopen_period('
    );
    assert.match(reopen, /accounting\.periods\.reopen/);
    assert.match(reopen, /v_closed_by = v_actor/);
    assert.match(reopen, /later_period\.status IN \('closed','locked'\)/);
    assert.match(reopen, /accounting_period_reopened/);
});

test('period close/reopen audit migration extends the action allowlist without removing prior actions', () => {
    assert.match(periodAuditMigration, /accounting_period_closed/);
    assert.match(periodAuditMigration, /accounting_period_reopened/);
    assert.match(periodAuditMigration, /reconciliation_completed/);
    assert.match(periodAuditMigration, /reconciliation_match_removed/);
    assert.match(periodAuditMigration, /journal_created/);
    assert.match(periodAuditMigration, /payment_event_recorded/);
    assert.match(periodAuditMigration, /accounting_period/);
    assert.match(periodAuditMigration, /DROP CONSTRAINT accounting_audit_log_action_chk/);
    assert.match(periodAuditMigration, /DROP CONSTRAINT accounting_audit_log_entity_chk/);
});

test('period audit migration restores the complete Accounting audit entity vocabulary', () => {
    for (const entity of [
        'church_setup', 'accounting_settings', 'department', 'fund', 'accounting_period',
        'account', 'journal', 'giving_category_mapping', 'source_event', 'budget',
        'budget_line', 'budget_allocation', 'church_currency', 'exchange_rate',
        'fx_account_config', 'reconciliation_account', 'reconciliation_statement',
        'reconciliation_statement_line', 'reconciliation', 'reconciliation_match',
        'fx_valuation_run', 'fx_valuation_item', 'fund_net_asset_mapping', 'fiscal_year_close'
    ]) {
        assert.ok(periodAuditMigration.includes("'" + entity + "'"), 'Period audit migration dropped entity: ' + entity);
    }
    assert.match(periodAuditMigration, /DROP CONSTRAINT accounting_audit_log_entity_chk/);
});

test('period audit migration preserves every existing native-multicurrency and fiscal-year audit action', () => {
    const nativeList = nativeAuditMigration.match(/ARRAY\s*\[\s*([\s\S]*?)\]\s*::text\[\]/);
    assert.ok(nativeList, 'Native-multicurrency audit migration must expose its canonical action list');
    const existingActions = [...nativeList[1].matchAll(/'([^']+)'::text/g)].map((match) => match[1]);
    assert.equal(existingActions.length, 71);
    for (const action of existingActions) {
        assert.ok(periodAuditMigration.includes("'" + action + "'"), 'Period audit migration dropped existing action: ' + action);
    }
    assert.match(periodAuditMigration, /quote_literal\('accounting_period_closed'\)\) = 0/);
    assert.match(periodAuditMigration, /quote_literal\('fiscal_year_close_prepared'\)\) = 0/);
});

test('runtime contract covers return, correction, resubmission, independent completion and immutable completed matches', () => {
    assert.match(runtime, /accounting_return_reconciliation_v2/);
    assert.match(runtime, /Reconciliation return accepted a reason shorter than ten characters/);
    assert.match(runtime, /Independent review did not return the reconciliation to the preparer/);
    assert.match(runtime, /accounting_submit_reconciliation_v2\(v_reconciliation_id\)/);
    assert.match(runtime, /accounting_complete_reconciliation_v2/);
    assert.match(runtime, /Completed reconciliation unexpectedly allowed a match to be removed/);
    assert.match(runtime, /already completed reconciliation was completed a second time/);
});

test('runtime contract proves period close is blocked before completion and succeeds after it', () => {
    assert.match(runtime, /Period close unexpectedly passed before active bank reconciliation completion/);
    assert.match(runtime, /Accounting period did not close after reconciliation completion/);
    assert.match(runtime, /The user who closed an accounting period unexpectedly reopened it/);
    assert.match(runtime, /Independent period reopen did not restore the period to open/);
    assert.match(runtime, /accounting_period_closed/);
    assert.match(runtime, /accounting_period_reopened/);
    assert.match(runtime, /ROLLBACK/);
});
