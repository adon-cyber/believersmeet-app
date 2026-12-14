const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = process.cwd();
const read = (p) => fs.readFileSync(path.join(root, p), 'utf8');
const migrations = [
  'supabase/migrations/20261209091853_accounting_recovered_support_foundation.sql',
  'supabase/migrations/20261209091854_accounting_native_multicurrency_foundation.sql',
  'supabase/migrations/20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql',
  'supabase/migrations/20261209091856_accounting_native_journal_and_fx_workflows.sql',
  'supabase/migrations/20261209091858_allow_member_to_recheck_own_event_ticket_payment.sql',
  'supabase/migrations/20261211142152_accounting_threshold_iso_4217_precision.sql',
  'supabase/migrations/20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql',
  'supabase/migrations/20261213202455_accounting_native_multicurrency_feature_gate.sql',
  'supabase/migrations/20261214113000_accounting_native_multicurrency_audit_actions.sql',
  'supabase/migrations/20261214170000_accounting_fx_valuation_reversal_snapshot_fix.sql'
];

test('recovered Accounting migrations exist in dependency order', () => {
  for (const file of migrations) assert.ok(fs.existsSync(path.join(root, file)), file);
  const versions = migrations.map((file) => path.basename(file).split('_')[0]);
  assert.deepEqual(versions, [...versions].sort());
});

test('support migration reconstructs all 11 missing Accounting support tables', () => {
  const sql = read(migrations[0]);
  const tables = [
    'accounting_event_ticket_accounting_snapshots',
    'accounting_event_ticket_mapping_audit',
    'accounting_event_ticket_mappings',
    'accounting_fiscal_year_close_items',
    'accounting_fiscal_year_close_runs',
    'accounting_fund_net_asset_mappings',
    'accounting_reconciliation_accounts',
    'accounting_reconciliation_matches',
    'accounting_reconciliation_statement_lines',
    'accounting_reconciliation_statements',
    'accounting_reconciliations'
  ];
  for (const name of tables) assert.match(sql, new RegExp('CREATE TABLE public\\.' + name + '\\b'));
  assert.equal((sql.match(/CREATE POLICY/g) || []).length, 11);
  assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
  assert.match(sql, /FORCE ROW LEVEL SECURITY/);
  assert.match(sql, /REVOKE ALL ON TABLE/);
  assert.doesNotMatch(sql, /GRANT (?:INSERT|UPDATE|DELETE|ALL) ON TABLE [^;]+ TO authenticated/i);
});

test('native currency foundation has guarded denomination and journal-history backfills', () => {
  const sql = read(migrations[1]);
  for (const name of [
    'accounting_church_currencies',
    'accounting_exchange_rates',
    'accounting_fx_account_config',
    'accounting_fx_account_fund_positions',
    'accounting_fx_valuation_runs',
    'accounting_fx_valuation_items'
  ]) assert.match(sql, new RegExp('CREATE TABLE public\\.' + name + '\\b'));
  assert.match(sql, /currency_code\s*=\s*s\.functional_currency/);
  assert.match(sql, /account_backfill_check/);
  assert.match(sql, /reversal_backfill_check/);
  assert.match(sql, /match_count\s*<>\s*1/);
  assert.match(sql, /native_snapshot_backfill_check/);
  assert.match(sql, /ALTER COLUMN account_currency SET NOT NULL/);
  assert.match(sql, /ALTER COLUMN account_rate_effective_date SET NOT NULL/);
  assert.match(sql, /native_multicurrency_journals_enabled boolean DEFAULT false NOT NULL/);
  assert.doesNotMatch(sql, /INSERT INTO public\.accounting_fx_account_fund_positions/i);
  assert.doesNotMatch(sql, /UPDATE public\.accounting_journal_lines[^;]*transaction_currency\s*=/is);
});

test('native journal and valuation workflows preserve server-side approvals and role catalogue', () => {
  const sql = read(migrations[3]);
  for (const name of [
    'accounting_assert_journal_native_snapshots',
    'accounting_replace_journal_lines',
    'accounting_submit_journal',
    'accounting_approve_journal',
    'accounting_post_journal',
    'accounting_reverse_journal',
    'accounting_prepare_fx_valuation',
    'accounting_calculate_fx_valuation',
    'accounting_validate_fx_valuation_snapshot',
    'accounting_approve_fx_valuation',
    'accounting_create_fx_valuation_journal',
    'accounting_complete_fx_valuation_no_adjustment',
    'accounting_cancel_fx_valuation'
  ]) assert.match(sql, new RegExp('FUNCTION public\\.' + name + '\\b'));
  assert.match(read(migrations[1]), /The creator cannot approve their own exchange rate/);
  assert.match(sql, /prepared_by/);
  assert.match(sql, /submitted_by/);
  assert.match(sql, /app\.accounting_setup_in_progress/);
  assert.match(sql, /is_system_account IS TRUE/);
  assert.match(sql, /139|40/);
});

test('source-event currency precision and audit entity allow-list are recovered', () => {
  const sql = read(migrations[6]);
  assert.match(sql, /source_currency_minor_unit_exponent smallint/);
  assert.match(sql, /accounting_source_events_currency_precision_guard_trg/);
  assert.match(sql, /accounting_source_events_source_currency_catalog_fk/);
  assert.match(sql, /accounting_source_events_event_ticket_chk/);
  assert.match(sql, /accounting_audit_log_entity_chk/);
  assert.match(sql, /Source-event precision backfill aborted/);
});

test('reconciliation and event ticket recovery contains multicurrency Trial Balance', () => {
  const sql = read(migrations[6]);
  for (const name of [
    'accounting_create_reconciliation_account_v2',
    'accounting_import_reconciliation_statement_v2',
    'accounting_create_reconciliation_v2',
    'accounting_approve_reconciliation_v2',
    'accounting_prepare_fiscal_year_close',
    'accounting_finalize_fiscal_year_close',
    'accounting_event_ticket_try_recognize_order',
    'accounting_process_event_ticket_transaction',
    'accounting_update_reporting_currency',
    'accounting_trial_balance'
  ]) assert.match(sql, new RegExp('FUNCTION public\\.' + name + '\\b'));
  assert.match(sql, /native and transaction currency amounts are never added here/i);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.accounting_trial_balance/);
});

test('tracked feature gate functions are syntactically terminated before ALTER statements', () => {
  const sql = read(migrations[7]);
  assert.equal((sql.match(/\$function\$;\s+ALTER FUNCTION/g) || []).length, 2);
});

test('recovered migrations contain no destructive cascade or database reset', () => {
  for (const file of migrations) {
    const sql = read(file);
    assert.doesNotMatch(sql, /DROP\s+(?:TABLE|SCHEMA|FUNCTION|POLICY)[^;]*CASCADE/i, file);
    assert.doesNotMatch(sql, /TRUNCATE\s+TABLE/i, file);
  }
});


test('FX valuation reversal zero-native exception remains linked to guarded FX revaluation snapshots', () => {
  const sql = read(migrations[9]);
  assert.match(sql, /accounting_journal_lines_account_native_amount_chk/);
  assert.ok(sql.includes("account_movement_basis='reversal_snapshot'"));
  assert.match(sql, /reversal_of_line_id IS NOT NULL/);
  assert.match(sql, /accounting_journal_lines_10_native_compat_trg/);
  assert.ok(sql.includes("original_line.account_movement_basis=''fx_revaluation''"));
});

test('Accounting frontend preserves exact decimal strings at monetary RPC boundaries', () => {
  const currency = read('js/accounting-currency.js');
  const journals = read('js/accounting-journals.js');
  const reconciliation = read('js/accounting-reconciliation-v2.js');
  const budgets = read('js/accounting-budgets.js');
  const incomeStatement = read('js/accounting-income-expenditure.js');
  const financialPosition = read('js/accounting-financial-position.js');
  const fxValuation = read('js/accounting-fx-valuation.js');
  const accountingDashboard = read('js/accounting.js');

  assert.match(currency, /function parseAmountText\(/);
  assert.match(currency, /function minorUnits\(/);
  assert.match(currency, /function signedMinorUnits\(/);
  assert.match(currency, /function amountFromMinorUnits\(/);
  assert.match(currency, /NUMERIC\(20,4\)/);

  assert.match(journals, /parseAmountText\(value, currency, label\)/);
  assert.match(journals, /debitUnits > 0n/);
  assert.match(journals, /amountFromMinorUnits\(debitUnits/);

  assert.match(reconciliation, /parseAmountText\(value, currency, fieldName, allowZero\)/);
  assert.match(reconciliation, /amountFromMinorUnits\(closingUnits, currency\)/);
  assert.match(reconciliation, /p_matched_amount: amount/);

  assert.match(budgets, /parseAmountText\(input\.value, state\.selectedBudget\.functional_currency/);
  assert.match(budgets, /function budgetTotalForBudget\(/);
  assert.match(budgets, /signedMinorUnits/);

  assert.match(incomeStatement, /amountUnits\(row\.period_credits\) - amountUnits\(row\.period_debits\)/);
  assert.match(incomeStatement, /totalIncomeUnits - totalExpenseUnits/);
  assert.doesNotMatch(incomeStatement, /Number\(row\.period_(?:credits|debits)/);

  assert.match(financialPosition, /amountUnits\(row\.closing_debit\)/);
  assert.match(financialPosition, /differenceUnits === 0n/);
  assert.doesNotMatch(financialPosition, /Number\(row\.closing_(?:debit|credit)/);

  assert.match(fxValuation, /signedMinorUnits/);
  assert.doesNotMatch(fxValuation, /Number\(item\.adjustment_amount/);

  assert.match(accountingDashboard, /let incomeUnits = 0n/);
  assert.match(accountingDashboard, /minorUnits\(String\(line\.debit_amount/);
  assert.match(accountingDashboard, /amountFromMinorUnits\(incomeUnits/);
  assert.doesNotMatch(accountingDashboard, /Number\(line\.(?:debit|credit)_amount/);
});
