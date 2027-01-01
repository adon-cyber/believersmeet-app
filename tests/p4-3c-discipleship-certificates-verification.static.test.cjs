'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270101230000_p43c_discipleship_certificates_verification.sql');
const walletPage = read('discipleship-certificates.html');
const walletScript = read('js/discipleship-certificates.js');
const verifyPage = read('certificate-verify.html');
const verifyScript = read('js/certificate-verify.js');

function functionSection(name) {
  const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(startToken);
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.3-C is bound to exact P4.0–P4.3-B course, enrolment and assessment foundations', () => {
  for (const token of [
    'private.discipleship_course_versions',
    'private.discipleship_branch_publications',
    'private.discipleship_enrolments',
    'private.discipleship_lesson_progress',
    'private.discipleship_assessment_definitions',
    'private.discipleship_assessment_attempts',
    'private.discipleship_user_is_eligible_branch_member',
    'private.discipleship_user_can_manage_branch',
    'private.discipleship_course_lesson_count'
  ]) assert.ok(migration.includes(token), 'Missing prerequisite: ' + token);

  assert.match(migration, /UNIQUE \(id, organization_id, church_id, publication_id, learner_user_id\)/);
  assert.match(migration, /UNIQUE \(organization_id, church_id, id, curriculum_id, course_version_id\)/);
  assert.match(migration, /UNIQUE \(id, assessment_definition_id, enrolment_id, learner_user_id\)/);
  assert.match(migration, /FOREIGN KEY \(\s*enrolment_id,\s*organization_id, church_id, publication_id, learner_user_id\s*\)/);
  assert.match(migration, /FOREIGN KEY\s*\(\s*organization_id,\s*church_id,\s*publication_id,\s*curriculum_id,\s*course_version_id\s*\)/);
  assert.match(migration, /FOREIGN KEY\s*\(\s*assessment_attempt_id,\s*assessment_definition_id,\s*enrolment_id,\s*learner_user_id\s*\)/);
});

test('certificate issuance is self-only and requires every lesson plus the latest required passing assessment', () => {
  const issue = functionSection('public.issue_my_discipleship_certificate');
  const eligibility = functionSection('public.list_my_discipleship_certificate_eligibility');
  assert.match(issue, /enrolment\.learner_user_id = v_actor_id/);
  assert.match(issue, /v_enrolment\.enrolment_status <> 'completed'/);
  assert.match(issue, /v_completed_lessons <> v_total_lessons/);
  assert.match(issue, /attempt\.assessment_definition_id = v_assessment_id/);
  assert.match(issue, /attempt\.enrolment_id = v_enrolment\.id/);
  assert.match(issue, /ORDER BY attempt\.attempt_number DESC, attempt\.submitted_at DESC/);
  assert.match(issue, /v_assessment_passed IS NOT TRUE/);
  assert.match(issue, /'already_issued'/);
  assert.match(migration, /verification_token uuid NOT NULL DEFAULT gen_random_uuid\(\)/);
  assert.match(eligibility, /'latest_assessment_passed'/);
  assert.match(eligibility, /'eligible'/);
});

test('certificate snapshots and event evidence are immutable except one revoke/replace lifecycle transition', () => {
  assert.match(migration, /CREATE TRIGGER discipleship_certificates_guard_transition/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.discipleship_certificates/);
  assert.match(migration, /CREATE TRIGGER discipleship_certificate_events_immutable/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.discipleship_certificate_events/);
  assert.match(migration, /OLD\.certificate_status <> 'issued'/);
  assert.match(migration, /NEW\.certificate_status NOT IN \('revoked', 'replaced'\)/);
  assert.match(migration, /CREATE UNIQUE INDEX discipleship_certificates_one_current_per_enrolment_idx/);
  assert.match(migration, /CREATE UNIQUE INDEX discipleship_certificates_verification_token_key/);
});

test('replacement chain preserves exact learner, branch, course version and assessment basis', () => {
  const link = functionSection('private.validate_discipleship_certificate_replacement_link');
  const review = functionSection('public.review_my_discipleship_certificate_replacement');
  const request = functionSection('public.request_my_discipleship_certificate_replacement');
  assert.match(link, /v_original\.organization_id IS DISTINCT FROM NEW\.organization_id/);
  assert.match(link, /v_original\.church_id IS DISTINCT FROM NEW\.church_id/);
  assert.match(link, /v_original\.enrolment_id IS DISTINCT FROM NEW\.enrolment_id/);
  assert.match(link, /v_original\.learner_user_id IS DISTINCT FROM NEW\.learner_user_id/);
  assert.match(link, /v_original\.course_version_id IS DISTINCT FROM NEW\.course_version_id/);
  assert.match(link, /v_original\.assessment_attempt_id IS DISTINCT FROM NEW\.assessment_attempt_id/);
  assert.match(review, /v_certificate\.assessment_attempt_id/);
  assert.match(review, /p_decision IS NULL/);
  assert.match(review, /private\.discipleship_user_can_manage_branch/);
  assert.match(review, /certificate_status = 'replaced'/);
  assert.match(review, /'replacement_certificate_id', v_new_certificate_id/);
  assert.match(review, /'replaces_certificate_id', v_certificate\.id/);
  assert.match(request, /certificate\.learner_user_id = v_actor_id/);
  assert.match(request, /'already_requested'/);
  assert.match(migration, /CREATE TRIGGER discipleship_certificate_replacement_requests_guard_transition/);
});

test('revocation is branch-scoped, audited and one-way', () => {
  const revoke = functionSection('public.revoke_my_discipleship_certificate');
  assert.match(revoke, /private\.discipleship_user_can_manage_branch/);
  assert.match(revoke, /v_certificate\.certificate_status <> 'issued'/);
  assert.match(revoke, /certificate_status = 'revoked'/);
  assert.match(revoke, /'certificate_revoked'/);
});

test('public verifier is token-only and returns a strict six-field allowlist', () => {
  const verify = functionSection('public.verify_discipleship_certificate');
  assert.match(verify, /p_verification_token uuid/);
  assert.match(verify, /certificate\.verification_token = p_verification_token/);
  assert.match(verify, /'rate_limited'/);
  assert.match(verify, /interval '10 minutes'/);
  assert.match(verify, /v_request_count > 30/);
  assert.match(verify, /LEAST\(current_limit\.request_count \+ 1, 31\)/);
  assert.match(verify, /'status', 'valid'/);
  for (const field of [
    'learner_display_name',
    'course_title',
    'course_version_number',
    'issuing_church_name',
    'issued_at'
  ]) assert.ok(verify.includes("'" + field + "'"), 'Missing public field: ' + field);
  assert.doesNotMatch(verify, /'certificate_id'|'verification_token'|'learner_user_id'|'email'|'phone'|'closure_reason'|'assessment_attempt_id'|'score_percentage'/);
  assert.match(verify, /IF v_certificate\.certificate_status = 'revoked' THEN\s+RETURN pg_catalog\.jsonb_build_object\('status', 'revoked'\)/);
  assert.match(verify, /IF v_certificate\.certificate_status = 'replaced' THEN\s+RETURN pg_catalog\.jsonb_build_object\('status', 'replaced'\)/);
  assert.match(verify, /RETURN pg_catalog\.jsonb_build_object\('status', 'not_found'\)/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.verify_discipleship_certificate\(uuid\) TO anon, authenticated/);
});

test('all certificate private tables remain private and authenticated RPCs are not anonymous', () => {
  const functions = [
    ['public.list_my_discipleship_certificate_eligibility', 'uuid'],
    ['public.issue_my_discipleship_certificate', 'uuid'],
    ['public.list_my_discipleship_certificates', ''],
    ['public.request_my_discipleship_certificate_replacement', 'uuid,text'],
    ['public.list_my_discipleship_certificate_admin_workspace', 'uuid'],
    ['public.review_my_discipleship_certificate_replacement', 'uuid,text,text'],
    ['public.revoke_my_discipleship_certificate', 'uuid,text'],
    ['public.verify_discipleship_certificate', 'uuid']
  ];
  for (const [name, args] of functions) {
    const section = functionSection(name);
    assert.match(section, /SECURITY DEFINER/);
    assert.match(section, /SET search_path = ''/);
    const signature = name + '(' + args + ')';
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + signature + ' FROM PUBLIC, anon'));
  }
  for (const table of [
    'private.discipleship_certificates',
    'private.discipleship_certificate_events',
    'private.discipleship_certificate_replacement_requests',
    'private.discipleship_certificate_verification_rate_limits'
  ]) {
    assert.ok(migration.includes('ALTER TABLE ' + table + ' ENABLE ROW LEVEL SECURITY'));
    assert.ok(migration.includes(table));
  }
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.issue_my_discipleship_certificate\(uuid\) TO authenticated/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.revoke_my_discipleship_certificate\(uuid,text\) TO authenticated/);
});

test('learner wallet and admin links use the shared exact-branch context and safe DOM rendering', () => {
  const academy = read('discipleship-academy.html');
  const admin = read('discipleship-admin.html');

  assert.match(academy, /href="discipleship-certificates\.html"/);
  assert.match(admin, /href="discipleship-certificates\.html"/);
  assert.match(walletPage, /data-bm-active-branch-workspace="true"/);
  assert.match(walletScript, /BelieversMeetBranchContextReady/);
  assert.match(walletScript, /getSelectedBranch/);

  for (const rpc of [
    'list_my_discipleship_certificate_eligibility',
    'issue_my_discipleship_certificate',
    'list_my_discipleship_certificates',
    'request_my_discipleship_certificate_replacement',
    'list_my_discipleship_certificate_admin_workspace',
    'review_my_discipleship_certificate_replacement',
    'revoke_my_discipleship_certificate'
  ]) assert.ok(walletScript.includes(rpc), 'Missing wallet RPC: ' + rpc);

  assert.match(walletScript, /textContent/);
  assert.doesNotMatch(walletScript, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.match(walletPage, /Certificate wallet/);
  assert.match(walletPage, /Print wallet/i);
  assert.match(walletScript, /Print certificate/);
  assert.doesNotMatch(walletScript, /list_all_certificates|search.*member/i);
  assert.doesNotThrow(() => new vm.Script(walletScript, { filename: 'discipleship-certificates.js' }));
});

test('public verification page has no authentication gate, accepts only a UUID token and renders only returned allowlisted fields', () => {
  assert.doesNotMatch(verifyPage, /auth-guard\.js/);
  assert.match(verifyPage, /certificate-verification-token/);
  assert.match(verifyPage, /This page confirms the certificate status; it is not a member search/);
  assert.match(verifyScript, /verify_discipleship_certificate/);
  assert.match(verifyScript, /uuidPattern/);
  assert.match(verifyScript, /learner_display_name/);
  assert.match(verifyScript, /course_version_number/);
  assert.match(verifyScript, /issuing_church_name/);
  assert.match(verifyScript, /rate_limited/);
  assert.match(verifyScript, /replaced/);
  assert.match(verifyScript, /revoked/);
  assert.match(verifyScript, /textContent/);
  assert.doesNotMatch(verifyScript, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.doesNotMatch(verifyScript, /learner_user_id|certificate_id|email|phone|assessment_attempt_id|score_percentage/);
  assert.doesNotThrow(() => new vm.Script(verifyScript, { filename: 'certificate-verify.js' }));
});
