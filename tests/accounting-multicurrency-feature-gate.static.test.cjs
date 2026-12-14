const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20261213202455_accounting_native_multicurrency_feature_gate.sql');
const controller = read('js/accounting-admin-ui.js');

test('native multicurrency readiness requires currency accounts, closing rates and valid fund mappings', () => {
    assert.match(migration, /FUNCTION public\.accounting_get_native_multicurrency_readiness\(p_church_id uuid\)/);
    assert.match(migration, /assert_church_accounting_permission\([\s\S]*?'accounting\.settings\.manage'/);
    assert.match(migration, /accounting_church_currencies/);
    assert.match(migration, /account\.is_monetary_account IS TRUE/);
    assert.match(migration, /account\.allow_direct_posting IS TRUE/);
    assert.match(migration, /account\.monetary_account_kind IN \('cash','bank','mobile_money'\)/);
    assert.match(migration, /rate\.rate_type = 'closing'/);
    assert.match(migration, /rate\.status = 'approved'/);
    assert.match(migration, /rate\.approved_by IS NOT NULL/);
    assert.match(migration, /accounting_fx_account_config/);
    assert.match(migration, /realized_gain\.account_type = 'income'/);
    assert.match(migration, /realized_loss\.account_type = 'expense'/);
    assert.match(migration, /unrealized_gain\.normal_balance = 'credit'/);
    assert.match(migration, /unrealized_loss\.normal_balance = 'debit'/);
    assert.match(migration, /'can_enable', pg_catalog\.jsonb_array_length\(v_blockers\) = 0/);
    assert.match(migration, /'missing_closing_rate_currencies'/);
    assert.match(migration, /'funds_without_valid_fx_mapping'/);
});

test('feature gate setter is Finance-Administrator scoped, reason-required and audited', () => {
    const setter = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.accounting_set_native_multicurrency_journals_enabled'));
    assert.match(setter, /SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
    assert.match(setter, /assert_church_accounting_permission\([\s\S]*?'accounting\.settings\.manage'/);
    assert.match(setter, /pg_advisory_xact_lock/);
    assert.match(setter, /FOR UPDATE/);
    assert.match(setter, /length\(pg_catalog\.btrim\(p_reason\)\) < 10/);
    assert.match(setter, /v_readiness->>'can_enable'/);
    assert.match(setter, /v_readiness->>'can_disable'/);
    assert.match(setter, /UPDATE public\.accounting_settings[\s\S]*?native_multicurrency_journals_enabled = p_enabled/);
    assert.match(setter, /INSERT INTO public\.accounting_audit_log/);
    assert.match(setter, /native_multicurrency_journals_enabled/);
    assert.match(setter, /'reason', pg_catalog\.btrim\(p_reason\)/);
    assert.match(setter, /GRANT EXECUTE ON FUNCTION public\.accounting_set_native_multicurrency_journals_enabled\(uuid, boolean, text\) TO authenticated/);
    assert.match(setter, /REVOKE ALL ON FUNCTION public\.accounting_set_native_multicurrency_journals_enabled\(uuid, boolean, text\) FROM PUBLIC, anon, authenticated/);
});

test('disabling multicurrency is blocked by non-zero FX positions and unfinished valuations', () => {
    assert.match(migration, /position\.native_balance <> 0/);
    assert.match(migration, /position\.functional_carrying_amount <> 0/);
    assert.match(migration, /run\.status IN \('draft','calculated','submitted','approved','journal_created'\)/);
    assert.match(migration, /'can_disable', pg_catalog\.jsonb_array_length\(v_disable_blockers\) = 0/);
});

test('Accounting Settings displays readiness and uses audited RPC, never direct table UPDATE', () => {
    assert.match(controller, /accounting_get_native_multicurrency_readiness/);
    assert.match(controller, /nativeMulticurrencyGateMarkup/);
    assert.match(controller, /data-native-multicurrency-form/);
    assert.match(controller, /readiness\.enable_blockers/);
    assert.match(controller, /readiness\.disable_blockers/);
    assert.match(controller, /accounting_set_native_multicurrency_journals_enabled/);
    assert.match(controller, /p_reason: reason/);
    assert.match(controller, /data-native-multicurrency-form/);
    assert.doesNotMatch(controller, /\.from\(['"]accounting_settings['"]\)[\s\S]{0,300}\.update\(/);
});


const auditMigration = read('supabase/migrations/20261214113000_accounting_native_multicurrency_audit_actions.sql');

test('native multicurrency feature-gate audit actions are allowed by the Accounting audit constraint', () => {
    assert.match(auditMigration, /DROP CONSTRAINT IF EXISTS accounting_audit_log_action_chk/);
    assert.match(auditMigration, /ADD CONSTRAINT accounting_audit_log_action_chk/);
    assert.match(auditMigration, /'native_multicurrency_journals_enabled'::text/);
    assert.match(auditMigration, /'native_multicurrency_journals_disabled'::text/);
    assert.match(auditMigration, /'fx_valuation_reversed'::text/);
    assert.match(auditMigration, /'fiscal_year_closed'::text/);
});


test('guided multicurrency setup uses the existing permission-checked RPC workflows', () => {
    for (const permission of [
        'accounting.currencies.manage',
        'accounting.accounts.currency.manage',
        'accounting.fx_accounts.manage',
        'accounting.exchange_rates.read',
        'accounting.exchange_rates.manage',
        'accounting.exchange_rates.approve'
    ]) assert.ok(controller.includes(permission), 'Missing permission: ' + permission);
    assert.match(controller, /accounting_enable_church_currency/);
    assert.match(controller, /accounting_configure_monetary_account/);
    assert.match(controller, /accounting_upsert_fx_account_config/);
    assert.match(controller, /accounting_create_exchange_rate/);
    assert.match(controller, /accounting_approve_exchange_rate/);
    assert.match(controller, /data-enable-currency-form/);
    assert.match(controller, /data-monetary-account-form/);
    assert.match(controller, /data-fx-mapping-form/);
    assert.match(controller, /data-fx-rate-form/);
});

test('native currency setup enforces eligibility in the UI and keeps exchange-rate approval independent', () => {
    assert.match(controller, /account_type === 'asset'[\s\S]*?normal_balance === 'debit'[\s\S]*?allow_direct_posting === true/);
    assert.match(controller, /account_type === 'income'[\s\S]*?normal_balance === 'credit'/);
    assert.match(controller, /account_type === 'expense'[\s\S]*?normal_balance === 'debit'/);
    assert.match(controller, /rate\.status === 'draft' && rate\.created_by !== state\.user\?\.id/);
    assert.match(controller, /rate\.created_by === state\.user\?\.id/);
    assert.match(controller, /no more than 12 decimal places/);
    assert.match(controller, /accounting_get_native_multicurrency_readiness/);
});

test('financial approvers can load the rate queue without Finance Administrator settings access', () => {
    assert.match(controller, /if \(\(!state\.settings \|\| !state\.settings\.setup_completed_at\) && !can\('accounting\.exchange_rates\.read'\)\) return ''/);
    assert.match(controller, /accounting_exchange_rates'[\s\S]*?accounting\.exchange_rates\.read/);
    assert.match(controller, /data-approve-rate/);
    assert.match(controller, /accounting_approve_exchange_rate/);
});
