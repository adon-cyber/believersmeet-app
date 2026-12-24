const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = process.cwd();
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const migration = read('supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql');
const auditMigration = read('supabase/migrations/20261224130000_allow_fiscal_year_close_audit_actions.sql');
const snapshotGuardMigration = read('supabase/migrations/20261224131500_guard_fiscal_year_close_snapshot.sql');
const workflow = read('.github/workflows/reconciliation-transaction-matching-acceptance.yml');
const runtime = read('supabase/tests/accounting_reconciliation_v2_behavior.sql');
const admin = read('js/accounting-admin-ui.js');

const between = (source, startText, endText) => {
    const start = source.indexOf(startText);
    assert.notEqual(start, -1, 'Missing function start: ' + startText);
    const end = source.indexOf(endText, start);
    assert.notEqual(end, -1, 'Missing function end: ' + endText);
    return source.slice(start, end);
};

test('fiscal-year audit migration adds both actions and the close-run entity while preserving prior vocabulary', () => {
    assert.match(auditMigration, /accounting_period_closed/);
    assert.match(auditMigration, /accounting_period_reopened/);
    assert.match(auditMigration, /reconciliation_completed/);
    assert.match(auditMigration, /fiscal_year_close_prepared/);
    assert.match(auditMigration, /fiscal_year_closed/);
    assert.match(auditMigration, /fund_net_asset_mapping_updated/);
    assert.match(auditMigration, /'fiscal_year_close'/);
    assert.match(auditMigration, /'fund_net_asset_mapping'/);
    assert.match(auditMigration, /journal_created/);
    assert.match(auditMigration, /payment_event_recorded/);
    assert.match(auditMigration, /DROP CONSTRAINT accounting_audit_log_action_chk/);
    assert.match(auditMigration, /DROP CONSTRAINT accounting_audit_log_entity_chk/);
    assert.match(auditMigration, /expected period\/reconciliation definition/);
});

test('fiscal-year preparation requires an elapsed configured year and the twelve monthly-period state machine', () => {
    const prepare = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_prepare_fiscal_year_close(',
        'ALTER FUNCTION public.accounting_prepare_fiscal_year_close('
    );
    assert.match(prepare, /accounting\.fiscal_year\.prepare/);
    assert.match(prepare, /accounting\.journals\.create/);
    assert.match(prepare, /fiscal_year_start_month/);
    assert.match(prepare, /first day of the configured fiscal-year start month/);
    assert.match(prepare, /fully elapsed in the church timezone/);
    assert.match(prepare, /duplicate preparation is blocked/);
    assert.match(prepare, /generate_series\(0, 11\)/);
    assert.match(prepare, /month_offset = 11 THEN 'open' ELSE 'closed'/);
    assert.match(prepare, /every active reconciliation account needs a completed statement covering the fiscal-year end date/);
    assert.match(prepare, /foreign-currency monetary positions require a completed final-period FX valuation/);
    assert.match(prepare, /prior-year closing history first/);
    assert.match(prepare, /valid explicit net-asset mapping/);
});

test('fiscal-year preparation snapshots account/fund/department movements and creates only a standard manual draft journal', () => {
    const prepare = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_prepare_fiscal_year_close(',
        'ALTER FUNCTION public.accounting_prepare_fiscal_year_close('
    );
    assert.match(prepare, /accounting_fiscal_year_close_items/);
    assert.match(prepare, /GROUP BY l\.fund_id, l\.account_id, l\.department_id/);
    assert.match(prepare, /'temporary_account'/);
    assert.match(prepare, /'net_asset_offset'/);
    assert.match(prepare, /accounting_create_journal/);
    assert.match(prepare, /UPDATE public\.accounting_fiscal_year_close_items i/);
    assert.match(prepare, /journal_line_id = jl\.id/);
    assert.match(prepare, /'fiscal_year_close_prepared'/);
});

test('fiscal-year finalization enforces independent finalizer and approved, posted manual close journal', () => {
    const finalize = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_finalize_fiscal_year_close(',
        'ALTER FUNCTION public.accounting_finalize_fiscal_year_close('
    );
    assert.match(finalize, /accounting\.fiscal_year\.close/);
    assert.match(finalize, /v_run\.prepared_by = v_actor/);
    assert.match(finalize, /v_run\.status <> 'prepared'/);
    assert.match(finalize, /v_journal\.status <> 'posted'/);
    assert.match(finalize, /v_journal\.approved_by = v_journal\.created_by/);
    assert.match(finalize, /v_journal\.created_by <> v_run\.prepared_by/);
    assert.match(finalize, /v_journal\.source_type <> 'manual'/);
    assert.match(finalize, /v_journal\.journal_date <> v_run\.fiscal_year_end/);
    assert.match(finalize, /accounting_assert_period_close_ready/);
    assert.match(finalize, /unresolved journals remain in the fiscal year/);
    assert.match(finalize, /unresolved accounting source events/);
    assert.match(finalize, /income\/expense accounts still have nonzero balances after the closing journal/);
    assert.match(finalize, /'fiscal_year_closed'/);
});

test('fiscal-year close cannot transition to closed unless the posted journal exactly matches the prepared snapshot', () => {
    assert.match(snapshotGuardMigration, /BEFORE UPDATE OF status ON public\.accounting_fiscal_year_close_runs/);
    assert.match(snapshotGuardMigration, /OLD\.status IS DISTINCT FROM 'closed'/);
    assert.match(snapshotGuardMigration, /accounting_fiscal_year_close_items/);
    assert.match(snapshotGuardMigration, /accounting_journal_lines/);
    assert.match(snapshotGuardMigration, /jl\.line_number=i\.line_number/);
    assert.match(snapshotGuardMigration, /jl\.account_id IS DISTINCT FROM i\.account_id/);
    assert.match(snapshotGuardMigration, /jl\.fund_id IS DISTINCT FROM i\.fund_id/);
    assert.match(snapshotGuardMigration, /jl\.department_id IS DISTINCT FROM i\.department_id/);
    assert.match(snapshotGuardMigration, /jl\.line_description IS DISTINCT FROM i\.line_description_snapshot/);
    assert.match(snapshotGuardMigration, /jl\.debit_amount IS DISTINCT FROM i\.debit_amount/);
    assert.match(snapshotGuardMigration, /jl\.credit_amount IS DISTINCT FROM i\.credit_amount/);
    assert.match(snapshotGuardMigration, /posted closing journal no longer matches the prepared immutable snapshot/);
    assert.match(snapshotGuardMigration, /REVOKE ALL ON FUNCTION/);
});

test('fiscal-year UI separates preparer, standard journal approval and independent Finance Administrator finalization', () => {
    assert.match(admin, /accounting\.fiscal_year\.prepare/);
    assert.match(admin, /accounting\.fiscal_year\.close/);
    assert.match(admin, /accounting_prepare_fiscal_year_close/);
    assert.match(admin, /accounting_finalize_fiscal_year_close/);
    assert.match(admin, /run\.prepared_by !== state\.user\?\.id/);
    assert.match(admin, /state\.closeJournalStatuses\[run\.journal_id\] !== 'posted'/);
    assert.match(admin, /different authorized Finance Administrator must finalize/);
    assert.match(admin, /journal approval workflow/);
});

test('runtime fixture executes twelve completed monthly reconciliations and closes the first eleven periods', () => {
    assert.match(runtime, /FOR v_month_start IN/);
    assert.match(runtime, /generate_series\(0,11\)/);
    assert.match(runtime, /accounting_import_reconciliation_statement_v2/);
    assert.match(runtime, /accounting_create_reconciliation_v2/);
    assert.match(runtime, /accounting_submit_reconciliation_v2\(v_reconciliation_id\)/);
    assert.match(runtime, /accounting_approve_reconciliation_v2\(v_reconciliation_id\)/);
    assert.match(runtime, /accounting_complete_reconciliation_v2\(v_reconciliation_id\)/);
    assert.match(runtime, /accounting_close_period/);
    assert.match(runtime, /twelve completed monthly reconciliations/);
    assert.match(runtime, /first eleven closed and final month open/);
});

test('runtime fixture verifies generated close snapshot, independent journal approval/posting and year-end finalization', () => {
    assert.match(runtime, /accounting_set_fund_net_asset_mapping/);
    assert.match(runtime, /accounting_prepare_fiscal_year_close/);
    assert.match(runtime, /three mapped fiscal-year closing snapshot lines/);
    assert.match(runtime, /accounting_submit_journal\(v_journal_id\)/);
    assert.match(runtime, /accounting_approve_journal\(v_journal_id\)/);
    assert.match(runtime, /accounting_post_journal\(v_journal_id\)/);
    assert.match(runtime, /accounting_finalize_fiscal_year_close/);
    assert.match(runtime, /accounting_update_draft_journal/);
    assert.match(runtime, /Alternate Net Assets/);
    assert.match(runtime, /Fiscal-year close accepted a balanced posted journal that changed the prepared net-asset destination/);
    assert.match(runtime, /Rejected snapshot tampering did not restore the original draft journal/);
    assert.match(runtime, /Fiscal-year preparer unexpectedly finalized their own close/);
    assert.match(runtime, /Fiscal-year close finalized before its generated journal was posted/);
    assert.match(runtime, /Final monthly accounting period was not closed by the independent fiscal-year finalizer/);
    assert.match(runtime, /fiscal_year_close_prepared/);
    assert.match(runtime, /fiscal_year_closed/);
    assert.match(runtime, /ROLLBACK/);
});

test('acceptance workflow replays the fiscal-year audit migration before PostgreSQL 17 runtime execution', () => {
    assert.match(workflow, /accounting-fiscal-year-close\.static\.test\.cjs/);
    assert.match(workflow, /20261224130000_allow_fiscal_year_close_audit_actions\.sql/);
    assert.match(workflow, /20261224131500_guard_fiscal_year_close_snapshot\.sql/);
    assert.match(workflow, /cp "\$fiscal_year_audit_migration" "\$replay_migrations\/"/);
    assert.match(workflow, /cp "\$snapshot_guard_migration" "\$replay_migrations\/"/);
    assert.match(workflow, /Run full Reconciliation and Fiscal-Year Close PostgreSQL 17 runtime contract/);
});
