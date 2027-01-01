'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270101220000_p43b_discipleship_course_knowledge_assessments.sql');
const page = read('discipleship-assessments.html');
const script = read('js/discipleship-assessments.js');

function functionSection(name) {
  const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(startToken);
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.3-B requires the exact immutable P4.0–P4.2 course and enrolment foundations', () => {
  for (const token of [
    'private.discipleship_course_versions',
    'private.discipleship_branch_publications',
    'private.discipleship_enrolments',
    'private.discipleship_lesson_progress',
    'private.discipleship_audit_events',
    'private.discipleship_user_is_eligible_branch_member',
    'private.discipleship_user_can_manage_curriculum',
    'private.discipleship_user_can_manage_branch',
    'private.discipleship_user_is_eligible_cohort_participant',
    'private.discipleship_user_is_eligible_cohort_facilitator'
  ]) assert.ok(migration.includes(token), 'Missing prerequisite: ' + token);

  assert.match(migration, /FOREIGN KEY \(organization_id, curriculum_id, course_version_id\)/);
  assert.match(migration, /FOREIGN KEY \(organization_id, church_id, publication_id\)/);
  assert.match(migration, /FOREIGN KEY \(enrolment_id, organization_id, church_id\)/);
  assert.match(migration, /UNIQUE \(organization_id, curriculum_id, course_version_id\)/);
});

test('assessment definitions accept only bounded single-choice and true/false questions', () => {
  const validate = functionSection('private.validate_discipleship_assessment_definition');
  assert.match(validate, /v_question_count NOT BETWEEN 1 AND 30/);
  assert.match(validate, /v_question_type NOT IN \('single_choice', 'true_false'\)/);
  assert.match(validate, /v_option_count NOT BETWEEN 2 AND 5/);
  assert.match(validate, /true_false' AND v_option_count <> 2/);
  assert.match(validate, /v_correct_key = ANY\(v_option_keys\)/);
  assert.match(validate, /v_question_key = ANY\(v_question_keys\)/);
  assert.match(migration, /CREATE TRIGGER discipleship_assessment_definitions_immutable/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.discipleship_assessment_definitions/);
  assert.match(functionSection('private.prevent_discipleship_assessment_definition_mutation'), /ERRCODE = '55000'/);
});

test('only eligible curriculum owners/admins can author one immutable assessment per exact version', () => {
  const create = functionSection('public.create_my_discipleship_assessment_definition');
  const options = functionSection('public.list_my_discipleship_assessment_course_versions');
  const definitions = functionSection('public.list_my_discipleship_assessment_definitions');
  assert.match(create, /auth\.uid\(\)/);
  assert.match(create, /private\.discipleship_user_can_manage_curriculum/);
  assert.match(create, /version\.id = p_course_version_id/);
  assert.match(create, /version\.organization_id = p_organization_id/);
  assert.match(options, /private\.discipleship_user_can_manage_curriculum/);
  assert.match(definitions, /'question_count'/);
  assert.doesNotMatch(definitions, /'questions'|'correct_option_key'|'option_key'/);
});

test('learner question delivery is self-only and removes every server-side correct answer key', () => {
  const catalogue = functionSection('public.list_my_discipleship_assessments');
  const questions = functionSection('public.get_my_discipleship_assessment');
  assert.match(catalogue, /enrolment\.learner_user_id = v_actor_id/);
  assert.match(catalogue, /enrolment\.enrolment_status IN \('active', 'completed'\)/);
  assert.match(questions, /enrolment\.learner_user_id = v_actor_id/);
  assert.match(questions, /private\.discipleship_user_is_eligible_branch_member/);
  assert.match(questions, /question\.value - 'correct_option_key'/);
  assert.doesNotMatch(questions, /'correct_option_key'\s*,|'answer_key'\s*,/);
});

test('attempt start serializes on the learner enrolment and enforces idempotency and attempt limits', () => {
  const start = functionSection('public.start_my_discipleship_assessment');
  assert.match(start, /FOR UPDATE OF enrolment/);
  assert.match(start, /attempt\.attempt_status = 'in_progress'/);
  assert.match(start, /v_attempts_used >= v_definition\.max_attempts/);
  assert.match(migration, /CREATE UNIQUE INDEX discipleship_assessment_attempts_one_in_progress_idx/);
  assert.match(migration, /UNIQUE \(assessment_definition_id, enrolment_id, attempt_number\)/);
  assert.match(start, /'already_in_progress'/);
});

test('submission validates every question and option, scores server-side, and makes replay immutable', () => {
  const submit = functionSection('public.submit_my_discipleship_assessment');
  assert.match(submit, /FOR UPDATE/);
  assert.match(submit, /'already_submitted'/);
  assert.match(submit, /v_distinct_answer_count <> v_question_count/);
  assert.match(submit, /unknown question or option/);
  assert.match(submit, /v_correct_count/);
  assert.match(submit, /v_score := pg_catalog\.floor/);
  assert.match(submit, /v_passed := v_score >= v_pass_percentage/);
  assert.match(migration, /CREATE TRIGGER discipleship_assessment_attempts_guard_update/);
  assert.match(migration, /CREATE TRIGGER discipleship_assessment_answers_guard_mutation/);
  assert.match(functionSection('private.guard_discipleship_assessment_attempt_update'), /OLD\.attempt_status <> 'in_progress'/);
  assert.match(functionSection('private.guard_discipleship_assessment_answer_mutation'), /TG_OP IN \('UPDATE', 'DELETE'\)/);
});

test('attempt answers and history are self-only; mentorship has no inherited assessment scope', () => {
  const history = functionSection('public.list_my_discipleship_assessment_attempts');
  const review = functionSection('public.get_my_discipleship_assessment_attempt');
  const mentorRead = read('supabase/migrations/20270101210000_p43a_discipleship_mentorship_consent.sql');
  assert.match(history, /enrolment\.learner_user_id = v_actor_id/);
  assert.match(review, /attempt\.learner_user_id = v_actor_id/);
  assert.match(review, /'selected_option_label'/);
  assert.doesNotMatch(review, /correct_option_key/);
  assert.doesNotMatch(mentorRead, /assessment_attempts|assessment_attempt_answers|score_percentage|selected_option_key/);
});

test('cohort summaries require explicit branch/facilitator authority and suppress groups below ten', () => {
  const summary = functionSection('public.list_my_discipleship_cohort_assessment_summaries');
  assert.match(summary, /private\.discipleship_user_can_manage_branch/);
  assert.match(summary, /private\.discipleship_user_is_eligible_cohort_facilitator/);
  assert.match(summary, /JOIN private\.discipleship_assessment_definitions/);
  assert.match(summary, /eligible_count < 10/);
  assert.match(summary, /'suppressed', true/);
  assert.match(summary, /'eligible_learners', metric\.eligible_count/);
  assert.doesNotMatch(summary, /'participant_user_id'\s*,|'learner_user_id'\s*,|'user_id'\s*,/);
});

test('all public assessment RPCs use auth, empty search_path and authenticated-only execution', () => {
  const functions = [
    ['public.list_my_discipleship_assessment_course_versions', 'uuid'],
    ['public.list_my_discipleship_assessment_definitions', 'uuid'],
    ['public.create_my_discipleship_assessment_definition', 'uuid,uuid,text,text,jsonb,integer,integer'],
    ['public.list_my_discipleship_assessments', 'uuid'],
    ['public.get_my_discipleship_assessment', 'uuid'],
    ['public.start_my_discipleship_assessment', 'uuid'],
    ['public.submit_my_discipleship_assessment', 'uuid,jsonb'],
    ['public.list_my_discipleship_assessment_attempts', 'uuid'],
    ['public.get_my_discipleship_assessment_attempt', 'uuid'],
    ['public.list_my_discipleship_cohort_assessment_summaries', 'uuid']
  ];
  for (const [name, args] of functions) {
    const section = functionSection(name);
    assert.match(section, /SECURITY DEFINER/);
    assert.match(section, /SET search_path = ''/);
    const signature = name + '(' + args + ')';
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + signature + ' FROM PUBLIC, anon'));
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION ' + signature + ' TO authenticated'));
  }
  for (const table of [
    'private.discipleship_assessment_definitions',
    'private.discipleship_assessment_attempts',
    'private.discipleship_assessment_attempt_answers'
  ]) {
    assert.ok(migration.includes('ALTER TABLE ' + table + ' ENABLE ROW LEVEL SECURITY'));
  }
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
});

test('assessment workspace uses shared branch context and safe text rendering', () => {
  const academy = read('discipleship-academy.html');
  const admin = read('discipleship-admin.html');
  assert.match(academy, /discipleship-assessments\.html/);
  assert.match(admin, /discipleship-assessments\.html/);
  assert.match(page, /data-bm-active-branch-workspace="true"/);
  assert.match(script, /BelieversMeetBranchContextReady/);
  assert.match(script, /getSelectedBranch/);
  for (const rpc of [
    'list_my_discipleship_assessments',
    'get_my_discipleship_assessment',
    'start_my_discipleship_assessment',
    'submit_my_discipleship_assessment',
    'list_my_discipleship_assessment_attempts',
    'get_my_discipleship_assessment_attempt',
    'list_my_discipleship_assessment_course_versions',
    'create_my_discipleship_assessment_definition',
    'list_my_discipleship_assessment_definitions',
    'list_my_discipleship_cohort_assessment_summaries'
  ]) assert.ok(script.includes(rpc), 'Missing assessment UI RPC: ' + rpc);
  assert.match(script, /textContent/);
  assert.doesNotMatch(script, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.doesNotMatch(page, /spiritual maturity score|faith ranking|leaderboard/i);
  assert.doesNotThrow(() => new vm.Script(script, { filename: 'discipleship-assessments.js' }));
});
