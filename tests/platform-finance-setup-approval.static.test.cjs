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
const reviewMigration = migration.match(
    /CREATE OR REPLACE FUNCTION public\.platform_finance_get_setup_review\(\)[\s\S]*?\$function\$;/i
)?.[0] || '';

test('setup approval history is private, RLS-forced and not directly available to clients', () => {
    assert.match(migration, /CREATE TABLE private\.platform_finance_setup_approvals/i);
    assert.match(migration, /ENABLE ROW LEVEL SECURITY[\s\S]*?FORCE ROW LEVEL SECURITY/i);
    assert.match(migration, /platform_finance_setup_approvals_deny_clients[\s\S]*?USING \(false\) WITH CHECK \(false\)/i);
    assert.match(migration, /FROM PUBLIC, anon, authenticated/i);
    assert.match(migration, /GRANT SELECT, INSERT, UPDATE ON TABLE private\.platform_finance_setup_approvals\s+TO service_role/i);
    assert.doesNotMatch(migration, /GRANT .*DELETE.*platform_finance_setup_approvals/i);
});

test('submission snapshots are immutable and only pending requests can receive a final decision', () => {
    assert.match(migration, /CREATE FUNCTION private\.platform_finance_setup_approval_guard\(\)/i);
    assert.match(migration, /A submitted platform finance setup snapshot is immutable/i);
    assert.match(migration, /Only a pending setup submission may receive one final decision/i);
    assert.match(migration, /A platform finance setup approval history cannot be deleted|Platform finance setup approval history cannot be deleted/i);
    assert.match(migration, /CREATE UNIQUE INDEX platform_finance_setup_approvals_one_pending_idx[\s\S]*?WHERE status = 'pending'/i);
});

test('setup submission is bound to auth.uid and atomically creates a pending review snapshot', () => {
    const submit = migration.match(
        /CREATE OR REPLACE FUNCTION public\.platform_finance_update_setup\([\s\S]*?\$function\$;/i
    )?.[0] || '';
    assert.match(submit, /v_actor := auth\.uid\(\)/i);
    assert.match(submit, /public\.is_super_admin\(\) IS DISTINCT FROM TRUE/i);
    assert.match(submit, /INSERT INTO private\.platform_finance_setup_approvals/i);
    assert.match(submit, /v_pending\.submitted_by <> v_actor/i);
    assert.match(submit, /must be approved or returned before a new configuration can be submitted/i);
    assert.match(submit, /'configuration_review'/i);
    assert.match(submit, /posting_enabled = false/i);
    assert.match(submit, /app\.platform_finance_actor_user_id[\s\S]*?v_actor::text[\s\S]*?true/i);
    assert.doesNotMatch(submit, /p_user_id|p_actor_id|p_role|p_posting_enabled|p_setup_status|p_functional_currency/i);
});

test('approval and rejection require an independent Super Admin and record decision reasons', () => {
    const approve = migration.match(
        /CREATE FUNCTION public\.platform_finance_approve_setup\([\s\S]*?\$function\$;/i
    )?.[0] || '';
    const reject = migration.match(
        /CREATE FUNCTION public\.platform_finance_reject_setup\([\s\S]*?\$function\$;/i
    )?.[0] || '';
    for (const body of [approve, reject]) {
        assert.match(body, /v_actor := auth\.uid\(\)/i);
        assert.match(body, /public\.is_super_admin\(\) IS DISTINCT FROM TRUE/i);
        assert.match(body, /v_request\.submitted_by = v_actor/i);
        assert.match(body, /FOR UPDATE/i);
        assert.match(body, /app\.platform_finance_actor_user_id[\s\S]*?v_actor::text[\s\S]*?true/i);
        assert.doesNotMatch(body, /p_user_id|p_actor_id|p_role/i);
    }
    assert.match(approve, /status = 'approved'[\s\S]*?approval_reason = v_reason/i);
    assert.match(reject, /status = 'rejected'[\s\S]*?rejection_reason = v_reason/i);
});

test('configuration approval never enables journal posting', () => {
    const approve = migration.match(
        /CREATE FUNCTION public\.platform_finance_approve_setup\([\s\S]*?\$function\$;/i
    )?.[0] || '';
    assert.match(approve, /setup_status = 'ready'/i);
    assert.match(approve, /posting_enabled = false/i);
    assert.doesNotMatch(approve, /posting_enabled\s*=\s*true/i);
    assert.match(migration, /posting_activation_available', false/i);
});

test('decision RPC grants are authenticated-only and review remains read-only', () => {
    assert.match(migration, /FROM PUBLIC, anon, service_role/i);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.platform_finance_approve_setup\(uuid,text\) TO authenticated/i);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.platform_finance_reject_setup\(uuid,text\) TO authenticated/i);
    assert.match(reviewMigration, /setup_approval/i);
    assert.match(reviewMigration, /approval_action_available/i);
    assert.match(reviewMigration, /posting_activation_available', false/i);
    assert.doesNotMatch(reviewMigration, /^\s*(INSERT|UPDATE|DELETE|TRUNCATE|CALL)\b/im);
    assert.doesNotMatch(reviewMigration, /'submitted_by'\s*,|'approved_by'\s*,|'rejected_by'\s*,|'before_data'|'after_data'/i);
});

test('existing settings API route reuses the serverless entry point for submit, approve and reject', () => {
    assert.match(endpoint, /platform_finance_update_setup/);
    assert.match(endpoint, /platform_finance_approve_setup/);
    assert.match(endpoint, /platform_finance_reject_setup/);
    assert.match(endpoint, /Cache-Control', 'no-store'/);
    assert.match(endpoint, /authorizePlatformFinanceRequest/);
    assert.doesNotMatch(endpoint, /\.from\(['"]platform_finance_|service_role|getSupabaseAdmin/i);
});

test('rollback-only PostgreSQL fixture covers maker-checker lifecycle and security boundaries', () => {
    assert.match(runtime, /BEGIN;[\s\S]*ROLLBACK;/);
    assert.match(runtime, /self-approval/i);
    assert.match(runtime, /independent Super Admin/i);
    assert.match(runtime, /posting_enabled/);
    assert.match(runtime, /immutable approval snapshot/i);
    assert.match(runtime, /rejected setup submission must be resubmittable/i);
});
