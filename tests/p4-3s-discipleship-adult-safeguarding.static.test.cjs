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
  assert.match(migration, /CREATE TABLE private\.discipleship_adult_eligibility/);
  assert.match(migration, /UNIQUE \(organization_id, church_id, user_id\)/);
  assert.match(migration, /FOREIGN KEY \(organization_id, church_id\)/);
  assert.match(migration, /first_attested_by <> user_id/);
  assert.match(migration, /second_attested_by <> first_attested_by/);
  assert.match(migration, /second_attested_by <> user_id/);
  assert.match(migration, /verification_status IN \('pending', 'verified', 'revoked'\)/);
  const tableStart = migration.indexOf('CREATE TABLE private.discipleship_adult_eligibility (');
  const tableEnd = migration.indexOf('\n);', tableStart);
  const table = migration.slice(tableStart, tableEnd);
  assert.doesNotMatch(table, /date_of_birth|birth_date|dob|identity_document|passport|id_number|document_image/i);
  assert.match(migration, /CREATE OR REPLACE FUNCTION private\.discipleship_user_is_verified_adult/);
  assert.match(migration, /eligibility\.verification_status = 'verified'/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION private\.discipleship_user_is_branch_admin/);
  assert.match(migration, /role_assignment\.role_code = 'branch_admin'/);
  assert.match(migration, /role_assignment\.assignment_status = 'active'/);
});

test('first and second attestation are separate actions; self-attestation and non-admin access fail closed', () => {
  const attest = functionSection('public.record_my_discipleship_adult_attestation');
  assert.match(attest, /p_user_id = v_actor_id/);
  assert.match(attest, /private\.discipleship_user_is_branch_admin/);
  assert.match(attest, /private\.discipleship_user_is_eligible_branch_member/);
  assert.match(attest, /pg_advisory_xact_lock/);
  assert.match(attest, /verification_status = 'pending'/);
  assert.match(attest, /v_eligibility\.first_attested_by = v_actor_id/);
  assert.match(attest, /'verification_completed'/);
  assert.match(attest, /'reverification_started'/);
  assert.match(attest, /second_attested_by = v_actor_id/);
  assert.match(functionSection('public.revoke_my_discipleship_adult_verification'), /private\.discipleship_user_is_branch_admin/);
  assert.match(functionSection('public.revoke_my_discipleship_adult_verification'), /revocation_code IS NULL/);
  assert.match(functionSection('public.list_my_discipleship_adult_verification_workspace'), /private\.discipleship_user_is_branch_admin/);
  assert.doesNotMatch(functionSection('public.list_my_discipleship_adult_verification_workspace'), /date_of_birth|birth_date|identity_document|passport|id_number/i);
});

test('adult eligibility event evidence is append-only and private records have RLS with no browser grants', () => {
  assert.match(migration, /ALTER TABLE private\.discipleship_adult_eligibility ENABLE ROW LEVEL SECURITY/);
  assert.match(migration, /ALTER TABLE private\.discipleship_adult_eligibility_events ENABLE ROW LEVEL SECURITY/);
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(migration, /CREATE TRIGGER discipleship_adult_eligibility_events_immutable/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.discipleship_adult_eligibility_events/);
  assert.match(functionSection('private.prevent_discipleship_adult_eligibility_event_mutation'), /ERRCODE = '55000'/);
});

test('mentorship proposal, acceptance, consent and read access require verified adults on both sides', () => {
  for (const name of [
    'public.propose_my_discipleship_mentorship',
    'public.accept_my_discipleship_mentorship',
    'public.grant_my_discipleship_mentorship_consent'
  ]) {
    const fn = functionSection(name);
    assert.match(fn, /private\.discipleship_user_is_verified_adult/);
    assert.match(fn, /SET search_path = ''/);
  }
  const access = functionSection('private.discipleship_user_can_view_mentored_learner');
  assert.match(access, /private\.discipleship_user_is_verified_adult\(\s*assignment\.mentor_user_id/);
  assert.match(access, /private\.discipleship_user_is_verified_adult\(\s*assignment\.learner_user_id/);
  assert.match(functionSection('public.list_my_discipleship_mentor_candidates'), /private\.discipleship_user_is_verified_adult/);
  assert.match(functionSection('public.list_my_discipleship_mentor_learner_candidates'), /private\.discipleship_user_is_verified_adult/);
  assert.match(functionSection('public.list_my_discipleship_mentored_learners'), /private\.discipleship_user_can_view_mentored_learner/);
  assert.match(migration, /CREATE TRIGGER discipleship_adult_mentorship_insert_guard/);
});

test('every learner-facing assessment read/write path requires verified adult eligibility', () => {
  for (const name of [
    'public.list_my_discipleship_assessments',
    'public.get_my_discipleship_assessment',
    'public.start_my_discipleship_assessment',
    'public.submit_my_discipleship_assessment',
    'public.list_my_discipleship_assessment_attempts',
    'public.get_my_discipleship_assessment_attempt'
  ]) {
    assert.match(functionSection(name), /private\.discipleship_user_is_verified_adult/);
  }
  assert.match(functionSection('public.list_my_discipleship_cohort_assessment_summaries'), /private\.discipleship_user_is_verified_adult/);
  assert.match(migration, /CREATE TRIGGER discipleship_adult_assessment_insert_guard/);
});

test('new course certificates and replacement certificates require verified adult eligibility', () => {
  assert.match(functionSection('public.issue_my_discipleship_certificate'), /private\.discipleship_user_is_verified_adult/);
  assert.match(functionSection('public.list_my_discipleship_certificate_eligibility'), /private\.discipleship_user_is_verified_adult/);
  assert.match(migration, /CREATE TRIGGER discipleship_adult_certificate_insert_guard/);
  assert.match(migration, /BEFORE INSERT ON private\.discipleship_certificates/);
});

test('all new public RPCs are SECURITY DEFINER, empty-search-path and authenticated-only', () => {
  for (const [name, signature] of [
    ['public.record_my_discipleship_adult_attestation', 'uuid,uuid'],
    ['public.revoke_my_discipleship_adult_verification', 'uuid,uuid,text'],
    ['public.list_my_discipleship_adult_verification_workspace', 'uuid']
  ]) {
    const fn = functionSection(name);
    assert.match(fn, /SECURITY DEFINER/);
    assert.match(fn, /SET search_path = ''/);
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + signature.replace(/^/, name + '(').replace(/$/, ')')));
    assert.match(migration, new RegExp('GRANT EXECUTE ON FUNCTION ' + name.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION ' + name + '(' + signature + ') TO authenticated'));') + '\\\\(' + signature.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION ' + name + '(' + signature + ') TO authenticated'));') + '\\\\)\\\\s+TO authenticated'));
  }
  assert.match(migration, /ALTER FUNCTION public\.record_my_discipleship_adult_attestation\(uuid,uuid\) OWNER TO postgres/);
  assert.match(migration, /ALTER FUNCTION public\.revoke_my_discipleship_adult_verification\(uuid,uuid,text\) OWNER TO postgres/);
});

test('safeguarding workspace uses the shared branch context and safe DOM text rendering', () => {
  assert.match(page, /data-bm-active-branch-workspace="true"/);
  assert.match(page, /css\/believersmeet-brand\.css/);
  assert.match(page, /css\/workspace-nav\.css/);
  assert.match(page, /js\/workspace-nav\.js/);
  assert.match(page, /two different active Branch Admins/);
  assert.match(page, /Do not enter or upload dates of birth/);
  assert.match(adminPage, /href="discipleship-safeguarding\.html"/);
  assert.match(script, /BelieversMeetBranchContextReady/);
  assert.match(script, /getSelectedBranch/);
  for (const rpc of [
    'list_my_discipleship_adult_verification_workspace',
    'record_my_discipleship_adult_attestation',
    'revoke_my_discipleship_adult_verification'
  ]) assert.ok(script.includes(rpc), 'Missing safeguarding RPC: ' + rpc);
  assert.match(script, /textContent/);
  assert.doesNotMatch(script, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.doesNotMatch(script, /date_of_birth|birth_date|identity_document|passport|id_number/i);
  assert.doesNotThrow(() => new vm.Script(script, { filename: 'discipleship-safeguarding.js' }));
});
