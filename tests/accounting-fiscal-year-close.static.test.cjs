const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = process.cwd();
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const migration = read('supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql');
const periodAuditMigration = read('supabase/migrations/20261224124500_allow_period_close_audit_actions.sql');
const journalMigration = read('supabase/migrations/20261121100000_accounting_double_entry_journals.sql');
const nativeWorkflowMigration = read('supabase/migrations/20261209091856_accounting_native_journal_and_fx_workflows.sql');
const runtime = read('supabase/tests/accounting_reconciliation_v2_behavior.sql');

const between = (source, startText, endText) => {
    const start = source.indexOf(startText);
    assert.notEqual(start, -1, 'Missing function start: ' + startText);
    const end = source.indexOf(endText, start);
    assert.notEqual(end, -1, 'Missing function end: ' + endText);
    return source.slice(start, end);
};

test('fiscal-year preparation enforces elapsed year-end, all monthly periods, completed reconciliations and fund mapping', () => {
    const prepare = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_prepare_fiscal_year_close(',
        'ALTER FUNCTION public.accounting_prepare_fiscal_year_close('
    );
    assert.match(prepare, /accounting\.fiscal_year\.prepare/);
    assert.match(prepare, /accounting\.journals\.create/);
    assert.match(prepare, /v_end >= v_local_today/);
    assert.match(prepare, /v_month_count <> 12/);
    assert.match(prepare, /p\.status = CASE WHEN gs\.month_offset = 11 THEN 'open' ELSE 'closed' END/);
    assert.match(prepare, /r\.status = 'completed'/);
    assert.match(prepare, /st\.status = 'reconciled'/);
    assert.match(prepare, /st\.statement_end_date >= v_end/);
    assert.match(prepare, /accounting_fund_net_asset_mappings/);
    assert.match(prepare, /accounting_create_journal/);
    assert.match(prepare, /fiscal_year_close_prepared/);
});

test('fiscal-year net-asset mapping validates fund, account classification and reason before auditing', () => {
    const mapping = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_set_fund_net_asset_mapping(',
        'ALTER FUNCTION public.accounting_set_fund_net_asset_mapping('
    );
    assert.match(mapping, /accounting\.fiscal_year\.configure/);
    assert.match(mapping, /length\(btrim\(COALESCE\(p_reason, ''\)\)\) NOT BETWEEN 10 AND 500/);
    assert.match(mapping, /v_account_type <> 'net_assets'/);
    assert.match(mapping, /v_account_normal_balance <> 'credit'/);
    assert.match(mapping, /v_account_active IS NOT TRUE/);
    assert.match(mapping, /v_direct_posting IS NOT TRUE/);
    assert.match(mapping, /v_account_currency <> v_functional_currency/);
    assert.match(mapping, /fund_net_asset_mapping_updated/);
});

test('fiscal-year finalization requires an independent finalizer and a posted independently approved close journal', () => {
    const finalize = between(
        migration,
        'CREATE OR REPLACE FUNCTION public.accounting_finalize_fiscal_year_close(',
        'ALTER FUNCTION public.accounting_finalize_fiscal_year_close('
    );
    assert.match(finalize, /accounting\.fiscal_year\.close/);
    assert.match(finalize, /v_run\.prepared_by = v_actor/);
    assert.match(finalize, /v_journal\.status <> 'posted'/);
    assert.match(finalize, /v_journal\.approved_by IS NULL/);
    assert.match(finalize, /v_journal\.approved_by = v_journal\.created_by/);
    assert.match(finalize, /v_journal\.created_by <> v_run\.prepared_by/);
    assert.match(finalize, /accounting_assert_period_close_ready/);
    assert.match(finalize, /v_month_count <> 12/);
    assert.match(finalize, /HAVING pg_catalog\.sum\(l\.debit_amount - l\.credit_amount\) <> 0/);
    assert.match(finalize, /SET status = 'closed'/);
    assert.match(finalize, /fiscal_year_closed/);
});

test('period-audit follow-up preserves all 24 supported Accounting audit entities', () => {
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

test('fiscal-year close authority is separated from Financial Approver journal approval', () => {
    assert.match(nativeWorkflowMigration, /\('finance_administrator', 'accounting\.fiscal_year\.close'/);
    assert.doesNotMatch(nativeWorkflowMigration, /\('financial_approver', 'accounting\.fiscal_year\.close'/);
    const approve = between(
        journalMigration,
        'CREATE FUNCTION public.accounting_approve_journal(',
        'ALTER FUNCTION public.accounting_approve_journal('
    );
    assert.match(approve, /accounting\.journals\.approve/);
    assert.match(approve, /v_created_by IS NOT NULL AND v_created_by = v_actor/);
});

test('PostgreSQL runtime contract proves fiscal-year guardrails and the full maker-checker lifecycle', () => {
    assert.match(runtime, /Fiscal-year preparation did not enforce the church-local elapsed year-end guard/);
    assert.match(runtime, /Fiscal-year preparation did not block a fund without its explicit net-asset mapping/);
    assert.match(runtime, /Fiscal-year preparation accepted a duplicate close run/);
    assert.match(runtime, /Fiscal-year close preparer unexpectedly finalized their own close/);
    assert.match(runtime, /Financial Approver without fiscal-year-close permission unexpectedly finalized the year/);
    assert.match(runtime, /Financial Viewer unexpectedly finalized a fiscal-year close/);
    assert.match(runtime, /accounting_submit_journal/);
    assert.match(runtime, /accounting_approve_journal/);
    assert.match(runtime, /Fiscal-year preparer with an additional Financial Approver role unexpectedly approved their own closing journal/);
    assert.match(runtime, /Financial Viewer unexpectedly posted the approved closing journal/);
    assert.match(runtime, /accounting_post_journal/);
    assert.match(runtime, /accounting_finalize_fiscal_year_close/);
    assert.match(runtime, /creator\/approver\/poster separation/);
    assert.match(runtime, /all 12 monthly periods closed/);
    assert.match(runtime, /fiscal_year_close_prepared/);
    assert.match(runtime, /fiscal_year_closed/);
    assert.match(runtime, /ROLLBACK/);
});
