'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261218190000_platform_finance_setup_review_rpc.sql'),
    'utf8'
);
const endpoint = fs.readFileSync(
    path.join(root, 'api/platform-finance/review.js'),
    'utf8'
);

const functionBody = migration.match(/AS \$function\$([\s\S]*?)\$function\$;/i)?.[1] || '';

test('setup review RPC is a narrowly granted SECURITY DEFINER function with an empty search_path', () => {
    assert.match(
        migration,
        /CREATE FUNCTION public\.platform_finance_get_setup_review\(\)[\s\S]*?SECURITY DEFINER\s+SET search_path = ''/i
    );
    assert.match(migration, /ALTER FUNCTION public\.platform_finance_get_setup_review\(\)[\s\S]*OWNER TO postgres/i);
    assert.match(migration, /FROM PUBLIC, anon, service_role/i);
    assert.match(migration, /TO authenticated/i);
});

test('database authorization derives from auth.uid and canonical Super Admin authorization', () => {
    assert.match(functionBody, /v_actor := auth\.uid\(\)/i);
    assert.match(functionBody, /public\.is_super_admin\(\) IS DISTINCT FROM TRUE/i);
    assert.doesNotMatch(functionBody, /p_user_id|p_actor_id|request\.body|current_setting\('app\.test_super_admin'/i);
});

test('review RPC reads private data but contains no data-changing SQL statements', () => {
    assert.match(functionBody, /private\.platform_finance_settings/i);
    assert.match(functionBody, /private\.platform_finance_audit_log/i);
    assert.match(functionBody, /recent_setup_changes/i);
    assert.doesNotMatch(functionBody, /^\s*(INSERT|UPDATE|DELETE|TRUNCATE|CALL)\b/im);
});

test('review response excludes raw audit snapshots and keeps approval/posting unavailable', () => {
    assert.match(functionBody, /'actor_user_id'/i);
    assert.match(functionBody, /'reason'/i);
    assert.match(functionBody, /'approval_action_available', false/i);
    assert.match(functionBody, /'posting_activation_available', false/i);
    assert.doesNotMatch(functionBody, /'before_data'|'after_data'/i);
});

test('HTTP review endpoint is GET-only and calls only the read-only user-context RPC', () => {
    assert.match(endpoint, /authorize\s*=\s*authorizePlatformFinanceRequest/);
    assert.match(endpoint, /req\.method !== 'GET'/);
    assert.match(endpoint, /Cache-Control', 'no-store'/);
    assert.match(endpoint, /userContext\.rpc\(\s*'platform_finance_get_setup_review'/);
    assert.doesNotMatch(endpoint, /\.from\(|service_role|getSupabaseAdmin|posting_enabled:|setup_status:/);
});
