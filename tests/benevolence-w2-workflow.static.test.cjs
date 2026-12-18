'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const candidate = read('tests/fixtures/benevolence-w2-workflow-candidate.sql');
const runtime = read('tests/benevolence-w2-workflow.runtime.sql');
const migration = read('supabase/migrations/20261218203000_benevolence_w1_w2_foundation.sql');
const retentionMigration = read('supabase/migrations/20261218214000_benevolence_retention_engine.sql');
const workflow = read('.github/workflows/benevolence-w2-workflow-security.yml');

test('source SQL fixtures remain test-only and one combined migration is explicit', () => {
    assert.match(candidate, /TEST-ONLY Benevolence W2 workflow candidate/i);
    assert.match(candidate, /NOT a Supabase migration/i);
    assert.doesNotMatch(candidate, /^(?:BEGIN|COMMIT);/m);
    assert.doesNotMatch(candidate, /CREATE TABLE\s+public\./i);
    assert.doesNotMatch(candidate, /INSERT INTO\s+public\./i);
    assert.doesNotMatch(candidate, /CREATE TABLE\s+(?:auth|storage)\./i);
    const migrations = path.join(root, 'supabase', 'migrations');
    const names = fs.readdirSync(migrations).filter(name => /benevolence|welfare/i.test(name));
    assert.deepEqual(names, [
        '20261218203000_benevolence_w1_w2_foundation.sql',
        '20261218214000_benevolence_retention_engine.sql'
    ]);
    assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261218203000_benevolence_w1_w2_foundation\.sql/);
    assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261218214000_benevolence_retention_engine\.sql/);
});

test('combined W1/W2 migration is forward-only, fail-closed and contains both schema and RPC layers', () => {
    assert.match(migration, /Benevolence W1 \+ W2 forward-only foundation migration/i);
    assert.match(migration, /migration_preflight/i);
    assert.match(migration, /auth\.uid\(\)/i);
    assert.match(migration, /CREATE TABLE private\.benevolence_cases/i);
    assert.match(migration, /CREATE TABLE private\.benevolence_church_settings/i);
    assert.match(migration, /CREATE TABLE private\.benevolence_assessments/i);
    assert.match(migration, /CREATE FUNCTION public\.benevolence_submit_request/i);
    assert.match(migration, /p_consent_accepted IS NOT TRUE/i);
    assert.match(migration, /intake_enabled boolean NOT NULL DEFAULT false/i);
    assert.match(migration, /SET status = 'awaiting_decision'/i);
    assert.match(migration, /revocation_reason_code = 'appointment_revoked'/i);
    assert.match(migration, /ENABLE ROW LEVEL SECURITY/i);
    assert.match(migration, /FORCE ROW LEVEL SECURITY/i);
    assert.doesNotMatch(migration, /\bDROP\s+(?:TABLE|SCHEMA|FUNCTION|TRIGGER|POLICY)\b/i);
    assert.doesNotMatch(migration, /\\ir\s+/i);
    assert.doesNotMatch(migration, /TEST-ONLY|NOT a Supabase migration/i);
    assert.doesNotMatch(migration, /intake_enabled boolean NOT NULL DEFAULT true/i);
});

test('W2 additions remain in private schema with intake disabled by default', () => {
    for (const table of [
        'benevolence_church_settings',
        'benevolence_staff_appointments',
        'benevolence_staff_appointment_events',
        'benevolence_assessments',
        'benevolence_information_requests',
        'benevolence_information_responses'
    ]) {
        assert.match(candidate, new RegExp('CREATE TABLE private\\.' + table + '\\b', 'i'));
        assert.match(candidate, new RegExp('ALTER TABLE private\\.' + table + ' ENABLE ROW LEVEL SECURITY', 'i'));
        assert.match(candidate, new RegExp('ALTER TABLE private\\.' + table + ' FORCE ROW LEVEL SECURITY', 'i'));
    }
    assert.match(candidate, /intake_enabled boolean NOT NULL DEFAULT false/i);
    assert.match(candidate, /local_legal_reviewed_at IS NULL/i);
    assert.match(candidate, /church_controller_approved_at IS NULL/i);
    assert.match(candidate, /retention_policy_approved_at IS NULL/i);
    assert.match(candidate, /retention_worker_heartbeat_at IS NULL/i);
    assert.match(candidate, /retention_worker_heartbeat_at < \(v_submitted_at - interval '24 hours'\)/i);
});

test('W2 uses a separate church-scoped capability appointment model', () => {
    assert.match(candidate, /capability_code IN \('coordinator', 'assessor'\)/i);
    assert.match(candidate, /p\.role = 'church_admin'/i);
    assert.match(candidate, /does not modify profiles\.role or Finance roles/i);
    assert.match(candidate, /appointment_status = 'active'/i);
    assert.match(candidate, /assignment_status = 'active'/i);
    assert.match(candidate, /p\.status = 'active'/i);
    assert.match(candidate, /COALESCE\(p\.is_blocked, false\) IS FALSE/i);
    assert.match(candidate, /c\.status = 'approved'/i);
});

test('member intake derives its member/church identity and validates category and notice version', () => {
    assert.match(candidate, /public\.benevolence_submit_request/i);
    assert.match(candidate, /public\.benevolence_get_my_access/i);
    assert.match(candidate, /public\.benevolence_admin_list_eligible_members/i);
    assert.match(candidate, /public\.benevolence_admin_list_appointments/i);
    assert.match(candidate, /public\.benevolence_assessor_list_my_assignments/i);
    assert.match(candidate, /open_information_request_id uuid/i);
    assert.match(candidate, /v_actor_id uuid := auth\.uid\(\)/i);
    assert.match(candidate, /SELECT p\.church_id INTO v_church_id/i);
    assert.match(candidate, /p_notice_version <> v_settings\.notice_version/i);
    assert.match(candidate, /p_consent_accepted boolean/i);
    assert.match(candidate, /p_consent_accepted IS NOT TRUE/i);
    assert.match(runtime, /Expected missing affirmative consent to be rejected/i);
    for (const code of [
        'food_household',
        'emergency_practical',
        'education_costs',
        'medical_costs',
        'transport',
        'bereavement_funeral'
    ]) {
        assert.ok(candidate.includes("'" + code + "'"), 'missing approved category ' + code);
    }
});

test('coordinator queue is metadata-only and assessor access is assignment-bound', () => {
    assert.match(candidate, /benevolence_coordinator_list_queue/i);
    assert.match(candidate, /has_active_assessor boolean/i);
    assert.match(candidate, /benevolence_require_case_assignment/i);
    assert.match(candidate, /a\.assignee_profile_id = v_actor_id/i);
    assert.match(candidate, /a\.assignment_status = 'active'/i);
    assert.match(candidate, /requester_profile_id IS DISTINCT FROM v_actor_id/i);
    assert.match(candidate, /p_assessor_profile_id = v_requester_profile_id/i);
    assert.match(candidate, /p_assessor_profile_id = v_actor_id/i);
    assert.match(candidate, /benevolence_coordinator_assign_assessor/i);
    assert.match(candidate, /assignment_status = 'revoked'/i);
});

test('assessment is non-binding and W2 defines no approvals or financial execution', () => {
    assert.match(candidate, /assessment_outcome_code IN \('supports_review', 'does_not_support_review'\)/i);
    assert.match(candidate, /SET status = 'awaiting_decision'/i);
    assert.match(candidate, /revocation_reason_code = 'appointment_revoked'/i);
    assert.match(runtime, /Revoking Assessor appointment did not revoke active case assignments/i);
    assert.match(runtime, /A new appointment restored an old revoked case assignment/i);
    assert.match(runtime, /Completed assessment remained in the Coordinator open queue/i);
    assert.match(candidate, /non-binding structured recommendation/i);
    assert.match(candidate, /FOREIGN KEY \(church_id, appointment_id\)/i);
    assert.match(candidate, /FOREIGN KEY \(church_id, case_id, information_request_id\)/i);
    assert.match(candidate, /existing_assessment\.assignment_id = v_scope\.assignment_id/i);
    assert.match(candidate, /request_code IN \([\s\S]*'clarify_assistance_need'/i);
    assert.match(candidate, /information_responses/i);
    assert.doesNotMatch(candidate, /CREATE TABLE private\.benevolence_(?:approvals|fund_reservations|disbursements|payouts|journals)/i);
    assert.doesNotMatch(candidate, /accounting_source_events|accounting_create_journal|public\.transactions/i);
    assert.doesNotMatch(candidate, /CREATE POLICY/i);
    assert.doesNotMatch(candidate, /CREATE TABLE private\.benevolence_attachments/i);
});

test('public RPCs pin search_path and grant execution only to authenticated', () => {
    const functions = [
        'benevolence_get_my_access',
        'benevolence_admin_list_eligible_members',
        'benevolence_admin_list_appointments',
        'benevolence_admin_grant_appointment',
        'benevolence_admin_revoke_appointment',
        'benevolence_coordinator_list_assessors',
        'benevolence_submit_request',
        'benevolence_get_my_requests',
        'benevolence_coordinator_list_queue',
        'benevolence_coordinator_assign_assessor',
        'benevolence_assessor_list_my_assignments',
        'benevolence_assessor_get_assigned_case',
        'benevolence_assessor_submit_assessment',
        'benevolence_assessor_request_information',
        'benevolence_member_respond_information',
        'benevolence_assessor_list_information_responses'
    ];
    for (const name of functions) {
        const start = candidate.indexOf('CREATE FUNCTION public.' + name);
        assert.notEqual(start, -1, 'missing RPC ' + name);
        const next = candidate.indexOf('CREATE FUNCTION public.', start + 1);
        const section = candidate.slice(start, next === -1 ? candidate.length : next);
        assert.match(section, /SECURITY DEFINER/i, name + ' must be definer');
        assert.match(section, /SET search_path = ''/i, name + ' must pin empty search_path');
        assert.match(candidate, new RegExp('REVOKE ALL ON FUNCTION public\\.' + name + '\\(', 'i'));
        assert.match(candidate, new RegExp('GRANT EXECUTE ON FUNCTION public\\.' + name + '\\(', 'i'));
    }
    assert.match(candidate, /FROM PUBLIC, anon, service_role/i);
    assert.match(candidate, /TO authenticated/i);
});

test('runtime fixture covers fail-closed intake, privacy, role scope, revocation and rollback', () => {
    for (const phrase of [
        'Expected intake to fail closed when settings are absent',
        'Expected stale retention heartbeat to block intake',
        'Member receipt did not return only the member own case',
        'Coordinator unexpectedly read private assigned-case data',
        'A requester who is appointed Assessor was assigned to their own case',
        'Assigned assessor did not receive the private case summary',
        'Previous assessor retained access after reassignment',
        'Assessor retained access after appointment revocation',
        'Revoking Assessor appointment did not revoke active case assignments',
        'A new appointment restored an old revoked case assignment',
        'Completed assessment remained in the Coordinator open queue',
        'Submitted assessment did not move to awaiting_decision with a completed assessor projection',
        'Blocked member unexpectedly received a receipt',
        'W2 private-table privilege/RLS contract failed',
        'W1/W2/W2.1 function EXECUTE grants are not restricted as expected'
    ]) {
        assert.ok(runtime.includes(phrase), 'runtime fixture is missing: ' + phrase);
    }
    assert.match(runtime, /ROLLBACK;/);
    assert.match(workflow, /node --test tests\/benevolence-w2-workflow\.static\.test\.cjs/);
    assert.match(workflow, /node --test/);
    assert.match(workflow, /postgres:17/);
    assert.match(workflow, /tests\/benevolence-w2-workflow\.runtime\.sql/);
});
