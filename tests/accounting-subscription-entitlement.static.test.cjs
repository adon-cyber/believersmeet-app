'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261228135000_accounting_subscription_entitlement_action_gate.sql'),
    'utf8'
);
const runtime = fs.readFileSync(
    path.join(root, 'supabase/tests/accounting_subscription_entitlement_behavior.sql'),
    'utf8'
);
const workflow = fs.readFileSync(
    path.join(root, '.github/workflows/staging-static-checks.yml'),
    'utf8'
);
const accountingModule = fs.readFileSync(
    path.join(root, 'js/accounting.js'),
    'utf8'
);
const actionFixtures = [
    'accounting_trial_balance_behavior.sql',
    'accounting_budget_creator_checker_behavior.sql',
    'accounting_expense_requests_behavior.sql'
].map(file => fs.readFileSync(
    path.join(root, 'supabase/tests', file),
    'utf8'
));

function functionBody(source) {
    const start = source.indexOf('CREATE OR REPLACE FUNCTION public.assert_church_accounting_permission');
    const end = source.indexOf('$function$;', start);
    assert.ok(start >= 0 && end > start, 'missing Accounting permission assertion replacement');
    return source.slice(start, end);
}

test('Accounting action permissions require the canonical church subscription entitlement', () => {
    const body = functionBody(migration);
    assert.match(body, /v_requires_subscription\s*:=\s*pg_catalog\.right\(v_permission_key,\s*5\)\s*<>\s*'\.read'/);
    assert.match(body, /private\.church_has_subscription_entitlement\(\s*p_church_id,\s*pg_catalog\.statement_timestamp\(\)\s*\)/);
    assert.match(body, /does not currently permit new financial actions/i);
    assert.match(migration, /ALTER FUNCTION public\.assert_church_accounting_permission\(uuid,text\)\s+OWNER TO postgres/);
    assert.match(migration, /SECURITY DEFINER\s+SET search_path TO ''/);
});

test('Historical read permissions remain available without current subscription entitlement', () => {
    const body = functionBody(migration);
    assert.match(migration, /Existing read-only financial access remains available/);
    assert.match(body, /v_requires_subscription[\s\S]*?private\.church_has_subscription_entitlement/);
    assert.doesNotMatch(migration, /CREATE OR REPLACE FUNCTION public\.has_church_financial_permission/);
});

test('Entitlement is rechecked after active membership and church locks are acquired', () => {
    const body = functionBody(migration);
    const firstEntitlement = body.indexOf('private.church_has_subscription_entitlement');
    const membershipLock = body.indexOf('FOR SHARE OF p, c');
    const secondEntitlement = body.lastIndexOf('private.church_has_subscription_entitlement');
    assert.ok(firstEntitlement >= 0 && membershipLock > firstEntitlement);
    assert.ok(secondEntitlement > membershipLock);
    assert.match(body, /p\.status = 'active'/);
    assert.match(body, /p\.is_blocked IS FALSE/);
    assert.match(body, /c\.status = 'approved'/);
});

test('Disposable PostgreSQL acceptance covers trials, paid/grace, exemption and expired/suspended denial', () => {
    for (const marker of [
        'accounting_create_active_trial_action',
        'accounting_create_grace_period_action',
        'accounting_create_exempt_action',
        'suspended subscription denied',
        'expired trial denied',
        'expired grace denied',
        'Historical Trial Balance read remains available',
        'Historical read permissions must remain available without entitlement',
        'Subscription entitlement action gate PostgreSQL contract passed'
    ]) {
        assert.ok(runtime.includes(marker), 'missing entitlement runtime marker: ' + marker);
    }
    assert.match(runtime, /ROLLBACK;\s*$/);
});

test('Existing Accounting action fixtures seed valid trial subscriptions', () => {
    for (const fixture of actionFixtures) {
        assert.ok(fixture.includes('INSERT INTO public.church_subscriptions'));
        assert.match(fixture, /status,trial_starts_at,trial_ends_at,currency/);
        assert.match(fixture, /INTERVAL '30 days'/);
    }
});

test('Accounting dashboard switches to read-only presentation when entitlement is missing', () => {
    assert.match(accountingModule, /get_my_subscription_entitlement/);
    assert.match(accountingModule, /entitlement\?\.has_subscription_entitlement === true/);
    assert.match(accountingModule, /!permissionKey\.endsWith\('\.read'\)/);
    assert.match(accountingModule, /This workspace is in read-only mode/);
    assert.match(accountingModule, /Existing financial records and reports remain available/);
    assert.match(accountingModule, /state\.isSuperAdmin && requestedChurchId/);
});

test('Canonical V4 workflow runs subscription entitlement static and PostgreSQL acceptance', () => {
    assert.match(workflow, /node --test tests\/accounting-subscription-entitlement\.static\.test\.cjs/);
    assert.match(workflow, /--file supabase\/tests\/accounting_subscription_entitlement_behavior\.sql/);
});
