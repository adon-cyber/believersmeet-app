'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const migrationDirectory = path.join(process.cwd(), 'supabase/migrations');
const readMigration = (name) => fs.readFileSync(path.join(migrationDirectory, name), 'utf8');

const recoveryName = '20261216185000_restore_subscription_entitlement_helpers.sql';
const visitorName = '20261216190000_church_visitor_management_foundation.sql';
const checkoutName = '20261219132512_church_subscription_checkout_and_renewal.sql';

const recovery = readMigration(recoveryName);
const visitor = readMigration(visitorName);
const checkout = readMigration(checkoutName);

test('subscription entitlement helpers are restored before Visitor Management calls them', () => {
    assert.ok(recoveryName < visitorName, 'Entitlement prerequisite must precede Visitor Management');
    assert.ok(visitorName < checkoutName, 'Recovery must not reorder the later subscription checkout migration');
    assert.match(recovery, /CREATE OR REPLACE FUNCTION private\.church_has_subscription_entitlement\s*\(\s*p_church_id uuid,\s*p_as_of timestamptz/i);
    assert.match(recovery, /CREATE OR REPLACE FUNCTION public\.get_my_subscription_entitlement\(\)/i);
    assert.match(visitor, /private\.church_has_subscription_entitlement\(/);
    assert.match(checkout, /v_helper_count NOT IN \(0, 2\)/);
});

test('recovered helpers preserve the secure maker boundary and invoice-level past-due gate', () => {
    assert.match(recovery, /SECURITY DEFINER[\s\S]*?SET search_path TO ''/i);
    assert.match(recovery, /ALTER FUNCTION private\.church_has_subscription_entitlement\(uuid,timestamptz\) OWNER TO postgres/i);
    assert.match(recovery, /REVOKE ALL ON FUNCTION private\.church_has_subscription_entitlement\(uuid,timestamptz\)[\s\S]*?FROM PUBLIC, anon, authenticated, service_role/i);
    assert.match(recovery, /GRANT EXECUTE ON FUNCTION public\.get_my_subscription_entitlement\(\) TO authenticated/i);
    assert.match(recovery, /grace_period_days_snapshot IS NOT NULL/);
    assert.match(recovery, /grace_expires_at > p_as_of/);
    assert.match(recovery, /cp\.status = 'completed'/);
    assert.match(recovery, /WHEN 'suspended' THEN RETURN false/);
    assert.match(recovery, /WHEN 'cancelled' THEN RETURN false/);
});

test('invoice grace snapshots are nullable and no historical grace period is fabricated', () => {
    assert.match(recovery, /ADD COLUMN IF NOT EXISTS grace_period_days_snapshot integer/i);
    assert.match(recovery, /ADD COLUMN IF NOT EXISTS grace_expires_at timestamptz/i);
    assert.match(recovery, /invoices are not backfilled with invented grace dates/i);
    assert.doesNotMatch(recovery, /UPDATE public\.church_invoices/i);
});




const feedAccessName = '20261107160000_restore_feed_church_access_helper.sql';
const documentAuthorizationName = '20261118130000_restore_important_document_authorization_helper.sql';
const feedAccess = readMigration(feedAccessName);
const documentAuthorization = readMigration(documentAuthorizationName);
const reconciliationBehavior = fs.readFileSync(
    path.join(process.cwd(), 'supabase/tests/accounting_reconciliation_v2_behavior.sql'),
    'utf8'
);

test('restored feed and important-document helpers defer the private entitlement call safely', () => {
    for (const source of [feedAccess, documentAuthorization]) {
        assert.match(source, /LANGUAGE plpgsql[\s\S]*?SECURITY DEFINER[\s\S]*?SET search_path TO ''/i);
        assert.match(
            source,
            /EXECUTE\s+'SELECT private\.church_has_subscription_entitlement\(\$1, \$2\)'[\s\S]*?USING v_church_id, v_as_of/i
        );
        assert.doesNotMatch(source, /public\.has_valid_church_subscription/i);
    }
    assert.match(feedAccess, /p\.church_id::text = p_church_id/);
    assert.match(documentAuthorization, /p\.role = 'church_admin'/);
});

test('PostgreSQL runtime fixture exercises entitlement, member and no-subscription outcomes', () => {
    assert.match(reconciliationBehavior, /SET role='church_admin'[\s\S]*?000000000101/i);
    assert.match(reconciliationBehavior, /INSERT INTO public\.church_subscriptions[\s\S]*?'trial'/i);
    assert.match(reconciliationBehavior, /public\.can_access_feed_church\(/);
    assert.match(reconciliationBehavior, /public\.can_manage_important_documents\(/);
    assert.match(reconciliationBehavior, /Entitled active Church Admin must pass feed and important-document authorization/);
    assert.match(reconciliationBehavior, /Entitled active member must pass feed access but fail document management/);
    assert.match(reconciliationBehavior, /Church without a subscription entitlement must fail feed and document authorization/);
});
