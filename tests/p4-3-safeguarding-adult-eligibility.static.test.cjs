'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270101233000_p43_safeguarding_adult_eligibility.sql');
const academy = read('discipleship-academy.html');
const admin = read('discipleship-admin.html');
const page = read('discipleship-safeguarding.html');
const script = read('js/discipleship-safeguarding.js');

function functionSection(name) {
    const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
    const start = migration.indexOf(startToken);
    assert.notEqual(start, -1, 'Missing function: ' + name);
    const end = migration.indexOf('$function$;', start);
    assert.notEqual(end, -1, 'Missing function terminator: ' + name);
    return migration.slice(start, end + '$function$;'.length);
}

test('safeguarding migration has a valid chronological UTC version and explicit Academy prerequisites', () => {
    const filename = '20270101233000_p43_safeguarding_adult_eligibility.sql';
    assert.match(filename, /^([0-9]{14})_/);
    assert.match(migration, /private\.discipleship_mentor_assignments/);
    assert.match(migration, /private\.discipleship_assessment_attempts/);
    assert.match(migration, /private\.discipleship_certificates/);
    assert.match(migration, /public\.branch_role_assignments/);
    assert.match(migration, /P4\.0–P4\.3-C/);
});

test('adult verification is branch-scoped, fail-closed and requires two different Branch Admins', () => {
    assert.match(migration, /CREATE TABLE private\.discipleship_adult_verification_requests/);
    assert.match(migration, /organization_id uuid NOT NULL/);
    assert.match(migration, /church_id uuid NOT NULL/);
    assert.match(migration, /first_reviewer_id uuid/);
    assert.match(migration, /second_reviewer_id uuid/);
    assert.match(migration, /second_reviewer_id IS DISTINCT FROM first_reviewer_id/);
    assert.match(migration, /first_reviewer_id <> subject_user_id/);
    assert.match(migration, /second_reviewer_id <> subject_user_id/);
    assert.match(migration, /pending_first_review/);
    assert.match(migration, /pending_second_review/);
    assert.match(migration, /request_status = 'verified'/);
    assert.match(functionSection('private.discipleship_user_is_verified_adult_member'), /request_status = 'verified'/);
    assert.match(functionSection('private.discipleship_user_is_verified_adult_member'), /private\.discipleship_user_is_eligible_branch_member/);
    assert.match(functionSection('public.review_my_discipleship_adult_verification'), /v_request\.first_reviewer_id = v_actor_id/);
    assert.match(functionSection('public.review_my_discipleship_adult_verification'), /v_actor_id = v_request\.subject_user_id/);
    assert.match(functionSection('private.discipleship_user_is_branch_admin'), /role_code = 'branch_admin'/);
});

test('no birth date or identity-document payload is stored', () => {
    for (const field of [
        'date_of_birth',
        'birth_date',
        'identity_document_number',
        'identity_document_image',
        'identity_document_url',
        'identity_document_payload',
        'guardian_document_number'
    ]) {
        assert.doesNotMatch(migration, new RegExp('\\b' + field + '\\b', 'i'));
    }
    assert.doesNotMatch(migration, /CREATE TABLE[^;]*(?:date of birth|identity document)/is);
    assert.match(migration, /Adult verification evidence is append-only/);
});

test('verification events are append-only and private tables have no browser-role access', () => {
    for (const table of [
        'private.discipleship_adult_verification_requests',
        'private.discipleship_adult_verification_events'
    ]) {
        assert.ok(migration.includes('ALTER TABLE ' + table + ' ENABLE ROW LEVEL SECURITY'));
    }
    assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(migration, /CREATE TRIGGER discipleship_adult_verification_events_immutable/);
    assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.discipleship_adult_verification_events/);
});

test('public verification RPCs use SECURITY DEFINER, empty search_path and authenticated-only execution', () => {
    const functions = [
        ['public.request_my_discipleship_adult_verification', 'uuid'],
        ['public.get_my_discipleship_adult_verification_status', 'uuid'],
        ['public.list_my_discipleship_adult_verification_requests', 'uuid'],
        ['public.review_my_discipleship_adult_verification', 'uuid,boolean'],
        ['public.revoke_my_discipleship_adult_verification', 'uuid']
    ];
    for (const [name, args] of functions) {
        const section = functionSection(name);
        assert.match(section, /SECURITY DEFINER/);
        assert.match(section, /SET search_path = ''/);
        const signature = name + '(' + args + ')';
        const escapedName = name.replaceAll('.', String.raw`\.`);
        assert.match(migration, new RegExp(String.raw`REVOKE ALL ON FUNCTION ${escapedName}\(${args}\)\s+FROM PUBLIC, anon`));
        assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION ' + signature + ' TO authenticated'));
    }
    assert.match(functionSection('public.list_my_discipleship_adult_verification_requests'), /private\.discipleship_user_is_branch_admin/);
    assert.doesNotMatch(functionSection('public.list_my_discipleship_adult_verification_requests'), /'subject_user_id'/);
});

test('database triggers protect mentorship assignments, assessment attempts and issued certificates', () => {
    const mentor = functionSection('private.enforce_discipleship_mentor_adult_eligibility');
    const assessment = functionSection('private.enforce_discipleship_assessment_adult_eligibility');
    const certificate = functionSection('private.enforce_discipleship_certificate_adult_eligibility');
    assert.match(mentor, /NEW\.learner_user_id/);
    assert.match(mentor, /NEW\.mentor_user_id/);
    assert.match(assessment, /NEW\.learner_user_id/);
    assert.match(certificate, /NEW\.learner_user_id/);
    assert.match(certificate, /NEW\.certificate_status = 'issued'/);
    assert.match(migration, /BEFORE INSERT OR UPDATE ON private\.discipleship_mentor_assignments/);
    assert.match(migration, /BEFORE INSERT OR UPDATE ON private\.discipleship_assessment_attempts/);
    assert.match(migration, /BEFORE INSERT OR UPDATE ON private\.discipleship_certificates/);
});

test('assessment and certificate RPC reads are also fail-closed for unverified adults', () => {
    const submit = functionSection('public.submit_my_discipleship_assessment');
    assert.equal((submit.match(/\\{0,63\\}\\
        'public.list_my_discipleship_assessments',
        'public.get_my_discipleship_assessment',
        'public.start_my_discipleship_assessment',
        'public.submit_my_discipleship_assessment',
        'public.list_my_discipleship_assessment_attempts',
        'public.get_my_discipleship_assessment_attempt',
        'public.list_my_discipleship_certificate_eligibility'
    ]) {
        const section = functionSection(name);
        assert.match(section, /private\.discipleship_user_is_verified_adult_member/);
    }
    assert.match(functionSection('public.list_my_discipleship_mentor_candidates'), /private\.discipleship_user_is_verified_adult_member/);
    assert.match(functionSection('public.list_my_discipleship_mentor_learner_candidates'), /private\.discipleship_user_is_verified_adult_member/);
    const mentorRead = functionSection('private.discipleship_user_can_view_mentored_learner');
    assert.match(mentorRead, /assignment\.mentor_user_id/);
    assert.match(mentorRead, /assignment\.learner_user_id/);
    assert.match(mentorRead, /private\.discipleship_user_is_verified_adult_member/);
});

test('revoking verification closes active mentorships and revokes previous learner consent', () => {
    const revoke = functionSection('public.revoke_my_discipleship_adult_verification');
    assert.match(revoke, /INSERT INTO private\.discipleship_mentor_consent_events/);
    assert.match(revoke, /UPDATE private\.discipleship_mentor_assignments/);
    assert.match(revoke, /assignment_status = 'revoked'/);
    assert.match(revoke, /WITH closed_assignments AS/);
    assert.match(revoke, /mentor_assignment_ended/);
    assert.match(revoke, /discipleship_adult_verification_events/);
});

test('member and Branch Admin workspace uses shared BelieversMeet shell and safe DOM rendering', () => {
    assert.match(page, /data-bm-active-branch-workspace="true"/);
    assert.match(page, /css\/believersmeet-brand\.css/);
    assert.match(page, /css\/workspace-nav\.css/);
    assert.match(page, /fonts\.googleapis\.com\/css2\?family=Inter/);
    assert.match(page, /two different Branch Admins/i);
    assert.match(page, /No date of birth/);
    assert.match(page, /guardian-consent/);
    assert.match(script, /BelieversMeetBranchContextReady/);
    assert.match(script, /getSelectedBranch/);
    assert.match(script, /request_my_discipleship_adult_verification/);
    assert.match(script, /review_my_discipleship_adult_verification/);
    assert.match(script, /revoke_my_discipleship_adult_verification/);
    assert.match(script, /textContent/);
    assert.doesNotMatch(script, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
    assert.doesNotThrow(() => new vm.Script(script, { filename: 'discipleship-safeguarding.js' }));
    assert.match(academy, /href="discipleship-safeguarding\.html"/);
    assert.match(admin, /href="discipleship-safeguarding\.html"/);
});
/g) || []).length, 2, 'assessment option-key validation patterns must remain complete');
    for (const name of [
        'public.list_my_discipleship_assessments',
        'public.get_my_discipleship_assessment',
        'public.start_my_discipleship_assessment',
        'public.submit_my_discipleship_assessment',
        'public.list_my_discipleship_assessment_attempts',
        'public.get_my_discipleship_assessment_attempt',
        'public.list_my_discipleship_certificate_eligibility'
    ]) {
        const section = functionSection(name);
        assert.match(section, /private\.discipleship_user_is_verified_adult_member/);
    }
    assert.match(functionSection('public.list_my_discipleship_mentor_candidates'), /private\.discipleship_user_is_verified_adult_member/);
    assert.match(functionSection('public.list_my_discipleship_mentor_learner_candidates'), /private\.discipleship_user_is_verified_adult_member/);
    const mentorRead = functionSection('private.discipleship_user_can_view_mentored_learner');
    assert.match(mentorRead, /assignment\.mentor_user_id/);
    assert.match(mentorRead, /assignment\.learner_user_id/);
    assert.match(mentorRead, /private\.discipleship_user_is_verified_adult_member/);
});

test('revoking verification closes active mentorships and revokes previous learner consent', () => {
    const revoke = functionSection('public.revoke_my_discipleship_adult_verification');
    assert.match(revoke, /INSERT INTO private\.discipleship_mentor_consent_events/);
    assert.match(revoke, /UPDATE private\.discipleship_mentor_assignments/);
    assert.match(revoke, /assignment_status = 'revoked'/);
    assert.match(revoke, /WITH closed_assignments AS/);
    assert.match(revoke, /mentor_assignment_ended/);
    assert.match(revoke, /discipleship_adult_verification_events/);
});

test('member and Branch Admin workspace uses shared BelieversMeet shell and safe DOM rendering', () => {
    assert.match(page, /data-bm-active-branch-workspace="true"/);
    assert.match(page, /css\/believersmeet-brand\.css/);
    assert.match(page, /css\/workspace-nav\.css/);
    assert.match(page, /fonts\.googleapis\.com\/css2\?family=Inter/);
    assert.match(page, /two different Branch Admins/i);
    assert.match(page, /No date of birth/);
    assert.match(page, /guardian-consent/);
    assert.match(script, /BelieversMeetBranchContextReady/);
    assert.match(script, /getSelectedBranch/);
    assert.match(script, /request_my_discipleship_adult_verification/);
    assert.match(script, /review_my_discipleship_adult_verification/);
    assert.match(script, /revoke_my_discipleship_adult_verification/);
    assert.match(script, /textContent/);
    assert.doesNotMatch(script, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
    assert.doesNotThrow(() => new vm.Script(script, { filename: 'discipleship-safeguarding.js' }));
    assert.match(academy, /href="discipleship-safeguarding\.html"/);
    assert.match(admin, /href="discipleship-safeguarding\.html"/);
});
