'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261218200000_platform_finance_setup_maker_checker_approval.sql'),
    'utf8'
);
const runtime = fs.readFileSync(
    path.join(root, 'tests/platform-finance-setup-approval.runtime.sql'),
    'utf8'
);
const endpoint = fs.readFileSync(
    path.join(root, 'api/platform-finance/settings.js'),
    'utf8'
);

function functionBody(source, marker) {
    const start = source.indexOf(marker);
    if (start < 0) return '';
    const endMarker = '$function$;';
    const end = source.indexOf(endMarker, start);
    return end < 0 ? '' : source.slice(start, end + endMarker.length);
}

const submit = functionBody(
    migration,
    'CREATE OR REPLACE FUNCTION public.platform_finance_update_setup('
);
const confirm = functionBody(
    migration,
    'CREATE FUNCTION public.platform_finance_approve_setup('
);
const cancel = functionBody(
    migration,
    'CREATE FUNCTION public.platform_finance_reject_setup('
);
const review = functionBody(
    migration,
    'CREATE OR REPLACE FUNCTION public.platform_finance_get_setup_review()'
);

test('setup snapshots remain private, RLS-forced, immutable and unavailable directly to clients', () => {
    assert.ok(migration.includes('CREATE TABLE private.platform_finance_setup_approvals'));
    assert.ok(migration.includes('ENABLE ROW LEVEL SECURITY'));
    assert.ok(migration.includes('FORCE ROW LEVEL SECURITY'));
    assert.ok(migration.includes('platform_finance_setup_approvals_deny_clients'));
    assert.ok(migration.includes('USING (false) WITH CHECK (false)'));
    assert.ok(migration.includes('FROM PUBLIC, anon, authenticated'));
    assert.ok(migration.includes('GRANT SELECT, INSERT, UPDATE ON TABLE private.platform_finance_setup_approvals'));
    assert.ok(!migration.includes('GRANT DELETE ON TABLE private.platform_finance_setup_approvals'));
    assert.ok(migration.includes('A submitted platform finance setup snapshot is immutable'));
    assert.ok(migration.includes('Platform finance setup approval history cannot be deleted'));
    assert.ok(!migration.includes('approved_by <> submitted_by'));
    assert.ok(!migration.includes('rejected_by <> submitted_by'));
});

test('setup save is tied to auth.uid and the canonical Super Admin check', () => {
    assert.ok(submit.includes('v_actor := auth.uid()'));
    assert.ok(submit.includes('public.is_super_admin() IS DISTINCT FROM TRUE'));
    assert.ok(submit.includes('INSERT INTO private.platform_finance_setup_approvals'));
    assert.ok(submit.includes('v_pending.submitted_by <> v_actor'));
    assert.ok(submit.includes('Only its original submitter may revise or confirm it'));
    assert.ok(submit.includes("'configuration_review'"));
    assert.ok(submit.includes('posting_enabled = false'));
    assert.ok(submit.includes('app.platform_finance_actor_user_id'));
    assert.ok(!submit.includes('p_user_id'));
    assert.ok(!submit.includes('p_actor_id'));
    assert.ok(!submit.includes('p_posting_enabled'));
    assert.ok(!submit.includes('p_setup_status'));
});

test('confirm and cancel require the same authenticated Super Admin identity that saved the snapshot', () => {
    for (const body of [confirm, cancel]) {
        assert.ok(body.includes('v_actor := auth.uid()'));
        assert.ok(body.includes('public.is_super_admin() IS DISTINCT FROM TRUE'));
        assert.ok(body.includes('v_request.submitted_by IS DISTINCT FROM v_actor'));
        assert.ok(body.includes('FOR UPDATE'));
        assert.ok(body.includes('app.platform_finance_actor_user_id'));
        assert.ok(!body.includes('p_user_id'));
        assert.ok(!body.includes('p_actor_id'));
        assert.ok(!body.includes('independent Super Admin'));
        assert.ok(!body.includes('different checker'));
    }
    assert.ok(confirm.includes("status = 'approved'"));
    assert.ok(confirm.includes('approved_by = v_actor'));
    assert.ok(confirm.includes('approval_reason = v_reason'));
    assert.ok(cancel.includes("status = 'rejected'"));
    assert.ok(cancel.includes('rejected_by = v_actor'));
    assert.ok(cancel.includes('rejection_reason = v_reason'));
});

test('confirmation can mark setup ready but never enables journal posting', () => {
    assert.ok(confirm.includes("setup_status = 'ready'"));
    assert.ok(confirm.includes('posting_enabled = false'));
    assert.ok(!confirm.includes('posting_enabled = true'));
    assert.ok(migration.includes("'posting_activation_available', false"));
    assert.ok(migration.includes('not independent maker/checker'));
});

test('review actions are available only to the original submitter and the review RPC is read-only', () => {
    assert.ok(review.includes("'approval_action_available', a.status = 'pending' AND a.submitted_by = v_actor"));
    assert.ok(review.includes("'rejection_action_available', a.status = 'pending' AND a.submitted_by = v_actor"));
    assert.ok(review.includes("'posting_activation_available', false"));
    assert.ok(!review.includes("'submitted_by',"));
    assert.ok(!review.includes("'approved_by',"));
    assert.ok(!review.includes("'rejected_by',"));
    assert.ok(!review.includes("'before_data'"));
    assert.ok(!review.includes("'after_data'"));
    assert.ok(!/^\s*(INSERT|UPDATE|DELETE|TRUNCATE|CALL)\b/im.test(review));
});

test('settings API accepts only typed submit, confirm and cancel operations', () => {
    assert.ok(endpoint.includes("action === 'confirm' || action === 'cancel'"));
    assert.ok(endpoint.includes("action === 'confirm'"));
    assert.ok(endpoint.includes("'platform_finance_approve_setup'"));
    assert.ok(endpoint.includes("'platform_finance_reject_setup'"));
    assert.ok(endpoint.includes("'platform_finance_update_setup'"));
    assert.ok(endpoint.includes("Cache-Control', 'no-store'"));
    assert.ok(endpoint.includes('authorizePlatformFinanceRequest'));
    assert.ok(!endpoint.includes('service_role'));
    assert.ok(!endpoint.includes('getSupabaseAdmin'));
    assert.ok(!endpoint.includes(".from('platform_finance_"));
});

test('rollback-only PostgreSQL fixture tests same-user confirmation, different-identity denial and posting lock', () => {
    assert.ok(runtime.includes('BEGIN;'));
    assert.ok(runtime.includes('ROLLBACK;'));
    assert.ok(runtime.includes('same submitting Super Admin'));
    assert.ok(runtime.includes('different Super Admin identity'));
    assert.ok(runtime.includes('immutable setup snapshot'));
    assert.ok(runtime.includes('posting_enabled'));
    assert.ok(runtime.includes('cancel'));
});
