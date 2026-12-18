'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261218180000_platform_finance_settings_mutation_rpc.sql'),
    'utf8'
);
const endpoint = fs.readFileSync(
    path.join(root, 'api/platform-finance/settings.js'),
    'utf8'
);
const preflight = fs.readFileSync(
    path.join(root, 'tests/platform-finance-ledger-foundation.preflight.sql'),
    'utf8'
);

test('setup mutation uses one typed SECURITY DEFINER RPC with a pinned search_path', () => {
    assert.match(
        migration,
        /CREATE FUNCTION public\.platform_finance_update_setup\([\s\S]*?SECURITY DEFINER\s+SET search_path = ''/i
    );
    assert.match(migration, /ALTER FUNCTION public\.platform_finance_update_setup[\s\S]*OWNER TO postgres/i);
    assert.match(migration, /FROM PUBLIC, anon, service_role/i);
    assert.match(migration, /TO authenticated/i);
    assert.doesNotMatch(migration, /EXECUTE format|\bdynamic SQL\b|pg_catalog\.execute/i);
});

test('database authority and audit actor come from the authenticated transaction', () => {
    assert.match(migration, /v_actor := auth\.uid\(\)/i);
    assert.match(migration, /public\.is_super_admin\(\) IS DISTINCT FROM TRUE/i);
    assert.match(migration, /app\.platform_finance_actor_user_id[\s\S]*?v_actor::text[\s\S]*?true/i);
    assert.match(migration, /app\.platform_finance_reason[\s\S]*?v_change_reason[\s\S]*?true/i);
    assert.match(migration, /SELECT s\.[\s\S]*?FOR UPDATE/i);
    assert.match(migration, /j\.status = 'posted'/i);
    assert.doesNotMatch(migration, /p_user_id|p_actor_id|p_role|p_posting_enabled|p_setup_status|p_functional_currency/i);
});

test('setup RPC can only place setup into review and cannot enable posting', () => {
    assert.match(migration, /setup_status = 'configuration_review'/i);
    assert.match(migration, /posting_enabled = false/i);
    assert.doesNotMatch(migration, /setup_status = 'ready'|posting_enabled = true|functional_currency_code\s*=/i);
});

test('isolated fixture provides the Supabase JWT identity contract', () => {
    assert.match(preflight, /CREATE FUNCTION auth\.uid\(\)/i);
    assert.match(preflight, /CREATE OR REPLACE FUNCTION public\.is_super_admin\(\)/i);
});

test('HTTP endpoint calls only the typed setup RPC and never accepts readiness controls', () => {
    assert.match(endpoint, /authorize\s*=\s*authorizePlatformFinanceRequest/);
    assert.match(endpoint, /req\.method !== 'POST'/);
    assert.match(endpoint, /Cache-Control', 'no-store'/);
    assert.match(endpoint, /platform_finance_update_setup/);
    assert.match(endpoint, /p_legal_entity_name: legalEntityName/);
    assert.match(endpoint, /p_timezone_name: timezoneName/);
    assert.match(endpoint, /p_fiscal_year_start_month: fiscalYearStartMonth/);
    assert.match(endpoint, /p_fx_rate_max_age_days: fxRateMaxAgeDays/);
    assert.doesNotMatch(endpoint, /\.from\(['"]platform_finance_|service_role|posting_enabled:|setup_status:|functional_currency_code:/);
});
