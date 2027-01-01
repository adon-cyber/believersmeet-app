'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270101235000_p43s_discipleship_adult_safeguarding.sql');
const page = read('discipleship-safeguarding.html');
const script = read('js/discipleship-safeguarding.js');
const adminPage = read('discipleship-admin.html');

function functionSection(name) {
  const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(startToken);
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('adult eligibility is branch-scoped, requires two distinct attestations and stores no identity-document data', () => {
  assert.ok(migration.includes('CREATE TABLE private.discipleship_adult_eligibility ('));
  assert.ok(migration.includes('UNIQUE (organization_id, church_id, user_id)'));
  assert.ok(migration.includes('FOREIGN KEY (organization_id, church_id)'));
  assert.ok(migration.includes('first_attested_by <> user_id'));
  assert.ok(migration.includes('second_attested_by <> first_attested_by'));
  assert.ok(migration.includes('second_attested_by <> user_id'));
  assert.ok(migration.includes("verification_status IN ('pending', 'verified', 'revoked')"));
  const tableStart = migration.indexOf('CREATE TABLE private.discipleship_adult_eligibility (');
  const tableEnd = migration.indexOf('\n);', tableStart);
  const table = migration.slice(tableStart, tableEnd);
  assert.doesNotMatch(table, /date_of_birth|birth_date|dob|identity_document|passport|id_number|document_image/i);
  assert.ok(functionSection('private.discipleship_user_is_verified_adult').includes("eligibility.verification_status = 'verified'"));
  assert.ok(functionSection('private.discipleship_user_is_branch_admin').includes("role_assignment.role_code = 'branch_admin'"));
  assert.ok(functionSection('private.discipleship_user_is_branch_admin').includes("role_assignment.assignment_status = 'active'"));
});

test('first and second attestation are separate actions; self-attestation and non-admin access fail closed', () => {
  const attest = functionSection('public.record_my_discipleship_adult_attestation');
  for (const token of [
    'p_user_id = v_actor_id',
    'private.discipleship_user_is_branch_admin',
    'private.discipleship_user_is_eligible_branch_member',
    'pg_advisory_xact_lock',
    "verification_status = 'pending'",
    'v_eligibility.first_attested_by = v_actor_id',
    "'verification_completed'",
    "'reverification_started'",
    'second_attested_by = v_actor_id',
    'private.discipleship_user_is_branch_admin(\n        v_eligibility.first_attested_by'
  ]) assert.ok(attest.includes(token), 'Missing attestation contract: ' + token);
  const revoke = functionSection('public.revoke_my_discipleship_adult_verification');
  assert.ok(revoke.includes('private.discipleship_user_is_branch_admin'));
  assert.ok(revoke.includes('p_revocation_code IS NULL'));
  assert.ok(revoke.includes('FOR UPDATE'));
  assert.ok(revoke.includes('public.end_my_discipleship_mentor_assignment'));
  assert.ok(revoke.includes("assignment.assignment_status IN ('proposed', 'mentor_accepted', 'active')"));
  const ownHistory = functionSection('public.list_my_discipleship_mentorships');
  assert.ok(ownHistory.includes('private.discipleship_user_is_verified_adult'));
  assert.ok(!ownHistory.includes("AND private.discipleship_user_is_verified_adult(\n            assignment.learner_user_id"));
  const adminHistory = functionSection('public.list_my_discipleship_mentor_admin_workspace');
  assert.ok(adminHistory.includes('private.discipleship_user_is_verified_adult'));
  assert.ok(adminHistory.includes('has_current_eligibility'));
  assert.ok(!adminHistory.includes("AND private.discipleship_user_is_verified_adult(\n            assignment.learner_user_id"));
  assert.ok(functionSection('public.list_my_discipleship_adult_verification_workspace').includes('private.discipleship_user_is_branch_admin'));
});

test('adult eligibility event evidence is append-only and private records have RLS with no browser grants', () => {
  for (const token of [
    'ALTER TABLE private.discipleship_adult_eligibility ENABLE ROW LEVEL SECURITY',
    'ALTER TABLE private.discipleship_adult_eligibility_events ENABLE ROW LEVEL SECURITY',
    'FROM PUBLIC, anon, authenticated, service_role',
    'CREATE TRIGGER discipleship_adult_eligibility_events_immutable',
    'BEFORE UPDATE OR DELETE ON private.discipleship_adult_eligibility_events',
    "ERRCODE = '55000'"
  ]) assert.ok(migration.includes(token), 'Missing private/audit contract: ' + token);
});

test('mentorship proposal, acceptance, consent and read access require verified adults on both sides', () => {
  for (const name of [
    'public.propose_my_discipleship_mentorship',
    'public.accept_my_discipleship_mentorship',
    'public.grant_my_discipleship_mentorship_consent',
    'private.discipleship_user_can_view_mentored_learner',
    'public.list_my_discipleship_mentor_candidates',
    'public.list_my_discipleship_mentor_learner_candidates'
  ]) {
    const fn = functionSection(name);
    assert.ok(fn.includes('private.discipleship_user_is_verified_adult'), 'Missing adult check: ' + name);
  }
  const access = functionSection('private.discipleship_user_can_view_mentored_learner');
  assert.ok(access.includes('assignment.mentor_user_id'));
  assert.ok(access.includes('assignment.learner_user_id'));
  assert.ok(migration.includes('CREATE TRIGGER discipleship_adult_mentorship_insert_guard'));
  assert.ok(functionSection('public.revoke_my_discipleship_adult_verification').includes('public.end_my_discipleship_mentor_assignment'));
});

test('every learner-facing assessment read/write path requires verified adult eligibility', () => {
  for (const name of [
    'public.list_my_discipleship_assessments',
    'public.get_my_discipleship_assessment',
    'public.start_my_discipleship_assessment',
    'public.submit_my_discipleship_assessment',
    'public.list_my_discipleship_assessment_attempts',
    'public.get_my_discipleship_assessment_attempt',
    'public.list_my_discipleship_cohort_assessment_summaries'
  ]) assert.ok(functionSection(name).includes('private.discipleship_user_is_verified_adult'), 'Missing adult check: ' + name);
  assert.ok(migration.includes('CREATE TRIGGER discipleship_adult_assessment_insert_guard'));
});

test('new and replacement certificates require verified adult eligibility without invalidating existing issued certificates', () => {
  assert.ok(functionSection('public.issue_my_discipleship_certificate').includes('private.discipleship_user_is_verified_adult'));
  assert.ok(functionSection('public.list_my_discipleship_certificate_eligibility').includes('private.discipleship_user_is_verified_adult'));
  assert.ok(migration.includes('CREATE TRIGGER discipleship_adult_certificate_insert_guard'));
  assert.ok(migration.includes('BEFORE INSERT ON private.discipleship_certificates'));
  assert.ok(migration.includes('CREATE TABLE private.discipleship_adult_eligibility_events'));
});

test('all new public RPCs are SECURITY DEFINER, empty-search-path and authenticated-only', () => {
  for (const [name, signature] of [
    ['public.record_my_discipleship_adult_attestation', 'uuid,uuid'],
    ['public.revoke_my_discipleship_adult_verification', 'uuid,uuid,text'],
    ['public.list_my_discipleship_adult_verification_workspace', 'uuid']
  ]) {
    const fn = functionSection(name);
    assert.ok(fn.includes('SECURITY DEFINER'));
    assert.ok(fn.includes("SET search_path = ''"));
    const grantStart = migration.indexOf('GRANT EXECUTE ON FUNCTION ' + name + '(' + signature + ')');
    assert.notEqual(grantStart, -1, 'Missing authenticated grant for ' + name);
    assert.ok(migration.slice(grantStart, grantStart + 180).includes('TO authenticated'));
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + name + '(' + signature + ')'));
  }
  assert.ok(migration.includes('ALTER FUNCTION public.record_my_discipleship_adult_attestation(uuid,uuid) OWNER TO postgres'));
  assert.ok(migration.includes('ALTER FUNCTION public.revoke_my_discipleship_adult_verification(uuid,uuid,text) OWNER TO postgres'));
});

test('safeguarding workspace uses the shared branch context and safe DOM text rendering', () => {
  for (const token of [
    'data-bm-active-branch-workspace="true"',
    'css/believersmeet-brand.css',
    'css/workspace-nav.css',
    'js/workspace-nav.js',
    'two different active Branch Admins',
    'Do not enter or upload dates of birth'
  ]) assert.ok(page.includes(token), 'Missing page contract: ' + token);
  assert.ok(adminPage.includes('href="discipleship-safeguarding.html"'));
  assert.ok(script.includes('BelieversMeetBranchContextReady'));
  assert.ok(script.includes('getSelectedBranch'));
  for (const rpc of [
    'list_my_discipleship_adult_verification_workspace',
    'record_my_discipleship_adult_attestation',
    'revoke_my_discipleship_adult_verification'
  ]) assert.ok(script.includes(rpc), 'Missing safeguarding RPC: ' + rpc);
  assert.ok(script.includes('textContent'));
  assert.doesNotMatch(script, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.doesNotMatch(script, /date_of_birth|birth_date|identity_document|passport|id_number/i);
  assert.doesNotThrow(() => new vm.Script(script, { filename: 'discipleship-safeguarding.js' }));
});


test('P4.3 feature writes hold the verified-adult row lock against concurrent revocation', () => {
    const helper = functionSection('private.assert_discipleship_user_verified_adult');
    assert.ok(helper.includes('FOR SHARE NOWAIT'));
    assert.ok(helper.includes('WHEN lock_not_available'));
    assert.ok(helper.includes("USING ERRCODE = '40001'"));
    assert.ok(helper.includes('private.discipleship_user_is_eligible_branch_member'));
    assert.ok(helper.includes("eligibility.verification_status = 'verified'"));
    assert.ok(helper.includes('eligibility.second_attested_by <> eligibility.first_attested_by'));
    assert.ok(helper.includes('eligibility.second_attested_by <> p_user_id'));

    const finalFunctionSection = name => {
        const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
        const start = migration.lastIndexOf(startToken);
        assert.notEqual(start, -1, 'Missing final trigger function definition: ' + name);
        const end = migration.indexOf('$function$;', start);
        assert.notEqual(end, -1, 'Missing final trigger function terminator: ' + name);
        return migration.slice(start, end + '$function$;'.length);
    };
    const mentorshipTrigger = finalFunctionSection('private.guard_discipleship_adult_mentorship_insert');
    const assessmentTrigger = finalFunctionSection('private.guard_discipleship_adult_assessment_insert');
    const certificateTrigger = finalFunctionSection('private.guard_discipleship_adult_certificate_insert');

    assert.ok(mentorshipTrigger.includes('private.assert_discipleship_user_verified_adult'));
    assert.ok(mentorshipTrigger.includes("NEW.assignment_status IN ('proposed', 'mentor_accepted', 'active')"));
    assert.ok(assessmentTrigger.includes('private.assert_discipleship_user_verified_adult'));
    assert.ok(assessmentTrigger.includes("NEW.attempt_status IN ('in_progress', 'submitted')"));
    assert.ok(certificateTrigger.includes('private.assert_discipleship_user_verified_adult'));
    assert.ok(certificateTrigger.includes("NEW.certificate_status = 'issued'"));

    assert.ok(migration.includes('BEFORE INSERT OR UPDATE ON private.discipleship_mentor_assignments'));
    assert.ok(migration.includes('BEFORE INSERT OR UPDATE ON private.discipleship_assessment_attempts'));
    assert.ok(migration.includes('BEFORE INSERT OR UPDATE ON private.discipleship_certificates'));

    for (const trigger of [mentorshipTrigger, assessmentTrigger, certificateTrigger]) {
        assert.ok(!trigger.includes('private.discipleship_user_is_verified_adult('),
            'Final trigger must use the row-locking assertion helper.');
    }
});
