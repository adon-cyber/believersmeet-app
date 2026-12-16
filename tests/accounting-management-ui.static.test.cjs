const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Accounting Admin workspace is loaded on the main accounting page and active reconciliation remains V2', () => {
    const html = read('accounting.html');
    assert.match(html, /id="accounting-admin-tools"/);
    assert.match(html, /js\/accounting-admin-ui\.js/);
    assert.match(html, /js\/accounting-reconciliation-v2\.js/);
    assert.doesNotMatch(html, /js\/accounting-reconciliation-v4_2\.js/);
});

test('Accounting Admin actions use church-scoped permissions and secured RPCs', () => {
    const admin = read('js/accounting-admin-ui.js');
    assert.match(admin, /has_church_financial_permission/);
    assert.match(admin, /accounting\.accounts\.manage/);
    assert.match(admin, /accounting\.funds\.manage/);
    assert.match(admin, /accounting\.periods\.manage/);
    assert.match(admin, /accounting\.periods\.reopen/);
    assert.match(admin, /accounting\.settings\.manage/);
    assert.match(admin, /create_accounting_account/);
    assert.match(admin, /create_accounting_fund/);
    assert.match(admin, /initialize_church_accounting/);
    assert.match(admin, /update_church_accounting_settings/);
    assert.match(admin, /create_next_church_accounting_fiscal_year/);
    assert.match(admin, /accounting_close_period/);
    assert.match(admin, /accounting_reopen_period/);
    assert.doesNotMatch(admin, /from\(['"]accounting_(accounts|funds|periods|settings)['"]\)\s*\.(insert|update|upsert|delete)\s*\(/i);
});

test('First-time accounting setup requires an explicit supported currency, timezone and fiscal month', () => {
    const admin = read('js/accounting-admin-ui.js');
    assert.match(admin, /name="functional_currency" required/);
    assert.match(admin, /name="timezone_name" required/);
    assert.match(admin, /name="fiscal_year_start_month" required/);
    assert.match(admin, /accounting_currency_minor_unit/);
    assert.match(admin, /is_platform_supported/);
    assert.ok(admin.includes("['UGX', 'USD'].includes(item.currency_code)"));
    assert.match(admin, /Partial accounting configuration/);
    assert.doesNotMatch(admin, /value="UGX"/);
    assert.doesNotMatch(admin, /value="Africa\/Kampala"/);
});

test('Accounting period controls require reasons and remain separated by permission', () => {
    const admin = read('js/accounting-admin-ui.js');
    assert.match(admin, /accounting\.periods\.manage/);
    assert.match(admin, /accounting\.periods\.reopen/);
    assert.match(admin, /10–500 characters/);
    assert.match(admin, /accounting_close_period/);
    assert.match(admin, /accounting_reopen_period/);
    assert.match(admin, /create_next_church_accounting_fiscal_year/);
});

test('Dashboard monthly journal totals paginate journal and account rows without fixed truncation', () => {
    const accounting = read('js/accounting.js');
    assert.match(accounting, /async function calculatePostedMonthTotals\(settings\)/);
    assert.match(accounting, /\.range\(offset, offset \+ pageSize - 1\)/);
    assert.match(accounting, /for \(let offset = 0; ; offset \+= pageSize\)/);
    assert.doesNotMatch(accounting, /\.limit\(5000\)/);
    assert.doesNotMatch(accounting, /Math\.max\(0,\s*income\)/);
    assert.doesNotMatch(accounting, /Math\.max\(0,\s*expenses\)/);
    assert.doesNotMatch(accounting, /currency:\s*settings\?\.functional_currency\s*\|\|\s*['"]UGX['"]/);
});

test('Active reconciliation uses each ledger/reconciliation account native currency', () => {
    const html = read('accounting.html');
    const reconciliation = read('js/accounting-reconciliation-v2.js');
    assert.match(html, /js\/accounting-reconciliation-v2\.js/);
    assert.match(reconciliation, /const currency = ledgerAccount\.currency_code/);
    assert.match(reconciliation, /const currency = account\.currency/);
    assert.match(reconciliation, /accounting_create_reconciliation_account_v2/);
    assert.match(reconciliation, /accounting_import_reconciliation_statement_v2/);
    assert.match(reconciliation, /p_currency:\s*currency/);
});


test('Journal approval threshold uses the church currency precision, exact approval semantics and audited RPC', () => {
    const admin = read('js/accounting-admin-ui.js');
    const migration = read('supabase/migrations/20261211142152_accounting_threshold_iso_4217_precision.sql');
    assert.match(admin, /Journal approval threshold/);
    assert.match(admin, /total debits are equal to or greater than this amount/);
    assert.match(admin, /A value of zero requires approval for every submitted journal/);
    assert.match(admin, /accounting_update_journal_approval_threshold/);
    assert.match(admin, /minor_unit_exponent/);
    assert.ok(migration.includes('accounting_currency_minor_unit(v_currency)'));
    assert.match(migration, /journal_approval_threshold_updated/);
    assert.ok(!migration.includes("CASE v_currency WHEN 'UGX'"));
});

test('Fund net-asset mapping is permission-gated and validates active credit-normal functional-currency accounts', () => {
    const admin = read('js/accounting-admin-ui.js');
    assert.ok(admin.includes('accounting.fiscal_year.configure'));
    assert.match(admin, /accounting_set_fund_net_asset_mapping/);
    assert.match(admin, /account_type === 'net_assets'/);
    assert.match(admin, /normal_balance === 'credit'/);
    assert.match(admin, /allow_direct_posting === true/);
    assert.ok(admin.includes('currency_code === state.settings?.functional_currency'));
    assert.ok(admin.includes('reason.length < 10 || reason.length > 500'));
    assert.ok(!admin.includes(".from('accounting_fund_net_asset_mappings').insert("));
    assert.ok(!admin.includes(".from('accounting_fund_net_asset_mappings').update("));
    assert.ok(!admin.includes(".from('accounting_fund_net_asset_mappings').upsert("));
    assert.ok(!admin.includes(".from('accounting_fund_net_asset_mappings').delete("));
});

test('Fiscal-year close requires elapsed year, first eleven periods closed, final open and independent finalizer', () => {
    const admin = read('js/accounting-admin-ui.js');
    assert.ok(admin.includes('function eligibleFiscalYearStarts()'));
    assert.match(admin, /end >= today/);
    assert.ok(admin.includes("month === 11 ? 'open' : 'closed'"));
    assert.match(admin, /accounting_prepare_fiscal_year_close/);
    assert.match(admin, /accounting_finalize_fiscal_year_close/);
    assert.ok(admin.includes('run.prepared_by !== state.user?.id'));
    assert.ok(admin.includes('run.prepared_by === state.user?.id'));
    assert.ok(admin.includes("state.closeJournalStatuses[run.journal_id] !== 'posted'"));
    assert.match(admin, /different authorized Finance Administrator must finalize/);
    assert.match(admin, /normal independent journal approval workflow/);
});

test('Only the current functional-currency scope supported by the accounting trigger is offered at setup', () => {
    const admin = read('js/accounting-admin-ui.js');
    assert.ok(admin.includes("functionalCurrencies = state.currencies.filter((item) => ['UGX', 'USD'].includes(item.currency_code))"));
    assert.match(admin, /supports UGX and USD as functional currencies/);
    assert.ok(admin.includes("!['UGX', 'USD'].includes(currency)"));
});

test('Accounting Admin does not activate the staged native-multicurrency journal feature gate', () => {
    const admin = read('js/accounting-admin-ui.js');
    assert.match(admin, /native_multicurrency_journals_enabled/);
    assert.doesNotMatch(admin, /native_multicurrency_journals_enabled\s*:\s*true/);
    assert.doesNotMatch(admin, /update\(\s*\{\s*native_multicurrency_journals_enabled/);
});

test('Accounting administration and calculation scripts parse without syntax errors', () => {
    const files = [
        'js/accounting-admin-ui.js',
        'js/accounting.js',
        'js/accounting-journals.js',
        'js/accounting-budgets.js',
        'js/accounting-reconciliation-v2.js',
        'js/accounting-exchange-rates.js',
        'js/accounting-fx-valuation.js',
        'js/accounting-reports.js',
        'js/accounting-income-expenditure.js',
        'js/accounting-financial-position.js'
    ];
    for (const file of files) {
        assert.doesNotThrow(() => new vm.Script(read(file)), file + ' must parse');
    }
});


test('Giving-category accounting mappings are permission-gated, validated and saved through the audited RPC', () => {
    const admin = read('js/accounting-admin-ui.js');
    assert.match(admin, /GIVING_CATEGORIES = \['Tithes', 'Offerings', 'Building Fund', 'Missions & Outreach', 'Special Seed'\]/);
    assert.match(admin, /from\(['"]accounting_giving_category_mappings['"]\)/);
    assert.match(admin, /can\('accounting\.settings\.read'\)/);
    assert.match(admin, /can\('accounting\.settings\.manage'\)/);
    assert.match(admin, /account\.account_type === 'income'/);
    assert.match(admin, /account\.normal_balance === 'credit'/);
    assert.match(admin, /account\.account_type === 'asset'/);
    assert.match(admin, /account\.normal_balance === 'debit'/);
    assert.match(admin, /account\.allow_direct_posting === true/);
    assert.match(admin, /account\.currency_code === currency/);
    assert.match(admin, /accounting_upsert_giving_category_mapping/);
    assert.match(admin, /p_department_id: mapping\?\.department_id \|\| null/);
    assert.match(admin, /p_is_active: active/);
    assert.match(admin, /givingCategoryMappingMarkup\(\)/);
    assert.doesNotMatch(admin, /from\(['"]accounting_giving_category_mappings['"]\)\s*\.(insert|update|upsert|delete)\s*\(/i);
});


test('FX rate creation defaults from foreign source currency to church functional currency', () => {
    const exchange = read('js/accounting-exchange-rates.js');
    assert.match(exchange, /Rates are stored as quote-currency units for one base-currency unit/);
    assert.match(exchange, /const enabledCurrencies = state\.currencyMeta\?\.options\?\.\(\{ enabledOnly: true \}\) \|\| \[\]/);
    assert.match(exchange, /enabledCurrencies\.find\(\(currency\) => currency\.currencyCode !== state\.functionalCurrency\)/);
    assert.match(exchange, /const defaultQuote = selected\?\.quote_currency \|\|/);
    assert.match(exchange, /defaultBase !== state\.functionalCurrency/);
    assert.match(exchange, /state\.functionalCurrency\s*\n\s*\? state\.functionalCurrency/);
    assert.match(exchange, /Never invert implicitly/);
});
