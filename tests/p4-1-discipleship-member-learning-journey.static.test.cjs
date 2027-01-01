'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270101180000_p41_discipleship_member_learning_journey.sql');
const page = read('discipleship-academy.html');
const script = read('js/discipleship-academy.js');
const nav = read('js/workspace-nav.js');
const memberMenu = read('member-menu.html');

function functionSection(name) {
  const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(startToken);
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.1 migration requires P4.0 and preserves separate withdrawn learning attempts', () => {
  assert.ok(migration.includes('P4.1 requires the P4.0 Discipleship Academy foundation.'));
  assert.ok(migration.includes('discipleship_course_versions_immutable'));
  assert.ok(migration.includes('DROP CONSTRAINT discipleship_enrolments_publication_learner_key'));
  assert.ok(migration.includes('discipleship_enrolments_one_current_attempt_idx'));
  assert.ok(migration.includes("WHERE enrolment_status IN ('active', 'completed')"));
});

test('course lesson content is structured, bounded and validated before immutable insertion', () => {
  const validator = functionSection('private.validate_discipleship_course_content');
  for (const required of [
    'NEW.content',
    'jsonb_array_elements',
    'v_module_id = ANY(v_module_ids)',
    'v_lesson_id = ANY(v_lesson_ids)',
    'v_lesson_count > 500',
    '16000',
    'RETURN NEW'
  ]) assert.ok(validator.includes(required), 'Missing course content contract: ' + required);
  assert.ok(migration.includes('CREATE TRIGGER discipleship_course_versions_validate_content'));
  assert.ok(migration.includes('BEFORE INSERT ON private.discipleship_course_versions'));
});

test('member catalogue and enrolment reads are scoped to exact active branch and caller identity', () => {
  const catalogue = functionSection('public.list_my_discipleship_courses');
  const ownList = functionSection('public.get_my_discipleship_enrolments');
  const ownDetail = functionSection('public.get_my_discipleship_enrolment');

  assert.ok(catalogue.includes('private.discipleship_user_is_eligible_branch_member'));
  assert.ok(catalogue.includes("publication.publication_status = 'published'"));
  assert.ok(catalogue.includes("curriculum.curriculum_status = 'active'"));
  assert.ok(catalogue.includes('enrolment.learner_user_id = v_actor_id'));

  assert.ok(ownList.includes('private.discipleship_user_is_eligible_branch_member'));
  assert.ok(ownList.includes('enrolment.learner_user_id = v_actor_id'));
  assert.ok(ownList.includes('publication.publication_status'));

  assert.ok(ownDetail.includes('enrolment.learner_user_id = v_actor_id'));
  assert.ok(ownDetail.includes('private.discipleship_user_is_eligible_branch_member'));
  assert.ok(ownDetail.includes("WHEN v_enrolment.enrolment_status = 'withdrawn' THEN NULL"));
});

test('P4.1 fails closed when the church itself is suspended despite an approved branch mapping', () => {
  const helper = functionSection('private.discipleship_user_is_eligible_branch_member');
  assert.ok(helper.includes('JOIN public.churches AS branch_church'));
  assert.ok(helper.includes("branch_church.status = 'approved'"));
  const runtime = read('tests/p4-1-discipleship-member-learning-journey.postgres.sql');
  assert.ok(runtime.includes('underlying church was suspended but the branch mapping remained approved'));
});

test('self-enrolment, lesson completion and withdrawal are server-authorized and idempotent', () => {
  const enrol = functionSection('public.enrol_myself_in_discipleship_course');
  const complete = functionSection('public.complete_my_discipleship_lesson');
  const withdraw = functionSection('public.withdraw_my_discipleship_enrolment');

  assert.ok(enrol.includes("v_publication.publication_status IS DISTINCT FROM 'published'"));
  assert.ok(enrol.includes('private.discipleship_user_is_eligible_branch_member'));
  assert.ok(enrol.includes('ON CONFLICT (publication_id, learner_user_id)'));
  assert.ok(enrol.includes('member_self_enrolment'));

  assert.ok(complete.includes('enrolment.learner_user_id = v_actor_id'));
  assert.ok(complete.includes('private.discipleship_course_has_lesson'));
  assert.ok(complete.includes('ON CONFLICT (enrolment_id, lesson_key)'));
  assert.ok(complete.includes("WHERE current_progress.progress_status <> 'completed'"));
  assert.ok(complete.includes('v_completed_count >= v_lesson_count'));
  assert.ok(complete.includes("'lesson_completed'"));

  assert.ok(withdraw.includes('enrolment.learner_user_id = v_actor_id'));
  assert.ok(withdraw.includes("v_enrolment.enrolment_status = 'completed'"));
  assert.ok(withdraw.includes("'enrolment_withdrawn'"));
});

test('all P4.1 public RPCs revoke public and anon execution and grant authenticated execution', () => {
  const functions = [
    ['public.list_my_discipleship_courses(uuid)', 'public.list_my_discipleship_courses(uuid)'],
    ['public.get_my_discipleship_enrolments(uuid)', 'public.get_my_discipleship_enrolments(uuid)'],
    ['public.get_my_discipleship_enrolment(uuid)', 'public.get_my_discipleship_enrolment(uuid)'],
    ['public.enrol_myself_in_discipleship_course(uuid)', 'public.enrol_myself_in_discipleship_course(uuid)'],
    ['public.complete_my_discipleship_lesson(uuid,text)', 'public.complete_my_discipleship_lesson(uuid,text)'],
    ['public.withdraw_my_discipleship_enrolment(uuid)', 'public.withdraw_my_discipleship_enrolment(uuid)']
  ];
  for (const [signature] of functions) {
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + signature));
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION ' + signature + '\n    TO authenticated'));
  }
  assert.ok(migration.includes('FROM PUBLIC, anon'));
  assert.ok(migration.includes("SET search_path = ''"));
});

test('Discipleship Academy page is branch-context aware and linked from member navigation', () => {
  assert.match(page, /data-bm-active-branch-workspace="true"/);
  assert.match(script, /BelieversMeetBranchContextReady/);
  assert.match(page, /academy-courses/);
  assert.match(page, /academy-enrolments/);
  assert.match(page, /academy-detail/);
  assert.match(nav, /discipleship-academy\.html/);
  assert.match(nav, /\.\.\.\(active \? \[\{ href: 'discipleship-academy\.html'/);
  assert.match(memberMenu, /href="discipleship-academy\.html"/);
});

test('member interface calls the approved RPCs and renders server content without HTML injection', () => {
  for (const rpc of [
    'list_my_discipleship_courses',
    'get_my_discipleship_enrolments',
    'get_my_discipleship_enrolment',
    'enrol_myself_in_discipleship_course',
    'complete_my_discipleship_lesson',
    'withdraw_my_discipleship_enrolment'
  ]) assert.ok(script.includes("rpc('" + rpc + "'"), 'Missing UI RPC: ' + rpc);

  assert.match(script, /getSelectedBranchId/);
  assert.match(script, /textContent/);
  assert.doesNotMatch(script, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.match(script, /window\.confirm/);
  assert.match(script, /bm:active-branch-changed/);
  assert.doesNotThrow(() => new vm.Script(script, { filename: 'discipleship-academy.js' }));
});

test('P4.1 runtime acceptance covers branch isolation, learner ownership, lifecycle and privacy', () => {
  const runtime = read('tests/p4-1-discipleship-member-learning-journey.postgres.sql');
  for (const required of [
    'P4.1 allowed a learner to open another account',
    'without current explicit membership',
    're-enrolment did not create a fresh learning attempt',
    'archived publications removed access from an existing learner',
    'not-a-real-lesson',
    'lesson completion was not idempotent',
    'completed course to be withdrawn',
    'duplicate lesson IDs'
  ]) assert.ok(runtime.includes(required), 'Missing PostgreSQL scenario: ' + required);
});
