'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261218170000_platform_finance_currency_mutation_rpc.sql'),
    'utf8'
);
const endpoint = fs.readFileSync(
    path.join(root, 'api/platform-finance/currency.js'),
    'utf8'
);
const preflight = fs.readFileSync(
    path.join(root, 'tests/platform-finance-ledger-foundation.preflight.sql'),
    'utf8'
);

test('currency write is one typed SECURITY DEFINER RPC with an empty search_path', () => {
    assert.match(
        migration,
        /CREATE FUNCTION public\.platform_finance_set_currency_enabled\([\s\S]*?SECURITY DEFINER\s+SET search_path = ''/i
    );
    assert.match(migration, /ALTER FUNCTION public\.platform_finance_set_currency_enabled[\s\S]*OWNER TO postgres/i);
    assert.match(migration, /FROM PUBLIC, anon, service_role/i);
    assert.match(migration, /TO authenticated/i);
    assert.doesNotMatch(migration, /EXECUTE format|\bdynamic SQL\b|pg_catalog\.execute/i);
});

test('database authorization and audit actor are bound to the verified JWT transaction', () => {
    assert.match(migration, /v_actor := auth\.uid\(\)/i);
    assert.match(migration, /public\.is_super_admin\(\) IS DISTINCT FROM TRUE/i);
    assert.match(migration, /app\.platform_finance_actor_user_id[\s\S]*?v_actor::text[\s\S]*?true/i);
    assert.match(migration, /app\.platform_finance_reason[\s\S]*?v_change_reason[\s\S]*?true/i);
    assert.match(migration, /UPDATE private\.platform_finance_currencies/i);
    assert.match(migration, /FOR UPDATE/i);
    assert.match(migration, /p_currency_code text,[\s\S]*?p_is_enabled boolean,[\s\S]*?p_change_reason text/i);
    assert.doesNotMatch(migration, /p_user_id|p_actor_id|p_role/i);
});

test('isolated PostgreSQL fixture models Supabase auth.uid and canonical Super Admin RPC', () => {
    assert.match(preflight, /CREATE SCHEMA auth/i);
    assert.match(preflight, /CREATE FUNCTION auth\.uid\(\)/i);
    assert.match(preflight, /CREATE OR REPLACE FUNCTION public\.is_super_admin\(\)/i);
});

test('HTTP endpoint is typed, fail-closed and calls only the narrow currency RPC', () => {
    assert.match(endpoint, /authorize\\s*=\\s*authorizePlatformFinanceRequest/);
    assert.match(endpoint, /req\.method !== 'POST'/);
    assert.match(endpoint, /Cache-Control', 'no-store'/);
    assert.match(endpoint, /platform_finance_set_currency_enabled/);
    assert.match(endpoint, /p_currency_code: currencyCode/);
    assert.match(endpoint, /p_is_enabled: body\.is_enabled/);
    assert.match(endpoint, /p_change_reason: changeReason/);
    assert.doesNotMatch(endpoint, /\.from\(['"]platform_finance_|service_role|adminClient/);
});
