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
const client = read('js/discipleship-academy.js');
const navigation = read('js/workspace-nav.js');
const memberMenu = read('member-menu.html');

function functionSection(name) {
  const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(startToken);
  assert.notEqual(start, -1, 'Missing P4.1 RPC/function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.1 requires P4.0 private tables and entitlement-backed M2 branch membership', () => {
  for (const required of [
    'private.discipleship_curricula',
    'private.discipleship_course_versions',
    'private.discipleship_branch_publications',
    'private.discipleship_enrolments',
    'private.discipleship_lesson_progress',
    'private.discipleship_audit_events',
    'private.church_has_subscription_entitlement(uuid,timestamp with time zone)',
    "AND private.church_has_subscription_entitlement("
  ]) {
    assert.ok(migration.includes(required), 'Missing P4.1 prerequisite/security contract: ' + required);
  }
  const eligibility = functionSection('private.discipleship_user_is_eligible_branch_member');
  for (const required of [
    "profile.status = 'active'",
    'COALESCE(profile.is_blocked, false) IS FALSE',
    "organization_membership.membership_status = 'active'",
    "branch_membership.membership_status = 'active'",
    'branch_membership.is_approved IS TRUE',
    "branch_membership.profile_status_snapshot = 'active'",
    "organization_branch.branch_status = 'approved'",
    'church_has_subscription_entitlement'
  ]) {
    assert.ok(eligibility.includes(required), 'Missing exact-branch eligibility check: ' + required);
  }
  assert.ok(!eligibility.includes('profile.church_id'));
});

test('P4.1 validates nested course content and keeps it non-executable plain data', () => {
  const validator = functionSection('private.discipleship_course_content_is_valid');
  assert.ok(validator.includes("'modules'"));
  assert.ok(validator.includes("'lessons'"));
  assert.ok(validator.includes('v_module_id = ANY(v_module_ids)'));
  assert.ok(validator.includes('v_lesson_id = ANY(v_lesson_ids)'));
  assert.ok(validator.includes("'scripture_references'"));
  assert.ok(migration.includes('discipleship_course_versions_content_shape_chk'));
  assert.ok(migration.includes('REVOKE ALL ON FUNCTION private.discipleship_course_content_is_valid(jsonb)'));
  assert.ok(!validator.includes('EXECUTE'));
});

test('P4.1 member RPCs derive the actor from auth.uid and re-check own branch access', () => {
  const listing = functionSection('public.list_my_available_discipleship_courses');
  const detail = functionSection('public.get_my_discipleship_course');
  const learning = functionSection('public.get_my_discipleship_learning');
  const enrol = functionSection('public.enrol_myself_in_discipleship_course');
  const progress = functionSection('public.record_my_discipleship_lesson_progress');
  const withdraw = functionSection('public.withdraw_my_discipleship_enrolment');

  for (const [name, body] of [
    ['catalogue', listing],
    ['course detail', detail],
    ['my learning', learning],
    ['enrolment', enrol],
    ['lesson progress', progress],
    ['withdrawal', withdraw]
  ]) {
    assert.ok(body.includes('auth.uid()'), name + ' must derive the caller from auth.uid().');
    assert.ok(body.includes('discipleship_user_is_eligible_branch_member'), name + ' must recheck exact branch eligibility.');
    assert.ok(body.includes('SECURITY DEFINER'), name + ' must use the private-schema RPC boundary.');
    assert.ok(body.includes("SET search_path = ''"), name + ' must pin the search path.');
  }

  assert.ok(listing.includes('publication.publication_status = \'published\''));
  assert.ok(listing.includes('LIMIT 100'));
  assert.ok(detail.includes('enrolment.learner_user_id = v_actor_id'));
  assert.ok(learning.includes('enrolment.learner_user_id = v_actor_id'));
  assert.ok(enrol.includes('ON CONFLICT (publication_id, learner_user_id) DO NOTHING'));
  assert.ok(progress.includes('enrolment.learner_user_id = v_actor_id'));
  assert.ok(progress.includes('lesson.value->>\'id\' = p_lesson_key') || progress.includes("lesson.value->>'id' = p_lesson_key"));
  assert.ok(progress.includes("v_enrolment.enrolment_status = 'withdrawn'"));
  assert.ok(progress.includes("v_course_completed"));
  assert.ok(withdraw.includes('enrolment.learner_user_id = v_actor_id'));
  assert.ok(withdraw.includes("enrolment_status = 'withdrawn'"));
});

test('P4.1 exposes only authenticated RPC execution and no direct private-table grants', () => {
  for (const signature of [
    'public.list_my_available_discipleship_courses(uuid,text)',
    'public.get_my_discipleship_course(uuid)',
    'public.get_my_discipleship_learning(uuid)',
    'public.enrol_myself_in_discipleship_course(uuid)',
    'public.record_my_discipleship_lesson_progress(uuid,text,text)',
    'public.withdraw_my_discipleship_enrolment(uuid)'
  ]) {
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + signature), 'Missing EXECUTE revoke: ' + signature);
    assert.ok(migration.includes('TO authenticated;'), 'Missing authenticated grant.');
  }
  assert.ok(migration.includes('FROM PUBLIC, anon, service_role'));
  assert.ok(migration.includes('Candidate only; do not apply to Staging or'));
});

test('Member Academy page uses selected branch context, RPCs and escaped plain-text rendering', () => {
  assert.match(page, /data-bm-active-branch-workspace="true"/);
  assert.match(page, /js\/workspace-nav\.js\?v=20270101-p41-member-journey-v1/);
  assert.match(page, /js\/discipleship-academy\.js\?v=20270101-p41-member-journey-v1/);

  for (const rpc of [
    'list_my_available_discipleship_courses',
    'get_my_discipleship_course',
    'get_my_discipleship_learning',
    'enrol_myself_in_discipleship_course',
    'record_my_discipleship_lesson_progress',
    'withdraw_my_discipleship_enrolment'
  ]) {
    assert.ok(client.includes("'" + rpc + "'"), 'Missing Academy RPC call: ' + rpc);
  }

  assert.ok(client.includes('BelieversMeetBranchContextReady'));
  assert.ok(client.includes('getSelectedBranchId'));
  assert.ok(client.includes('profile.church_id'));
  assert.ok(client.includes('function escapeHtml'));
  assert.ok(client.includes('escapeHtml(lesson.body)'));
  assert.ok(!client.includes(".from('discipleship_"), 'Browser code must not access private Academy tables.');
  assert.ok(!client.includes('.from("discipleship_'), 'Browser code must not access private Academy tables.');
  assert.ok(client.includes('window.confirm('), 'Withdrawal must require an intentional confirmation.');
});

test('Academy is linked from the shared member navigation and Central Member Menu', () => {
  assert.ok(navigation.includes("href: 'discipleship-academy.html'"));
  assert.ok(navigation.includes("label: 'Discipleship Academy'"));
  assert.ok(memberMenu.includes('href="discipleship-academy.html"'));
  assert.ok(memberMenu.includes('Discipleship Academy'));
});

test('P4.1 browser script parses without syntax errors', () => {
  assert.doesNotThrow(() => new vm.Script(client, { filename: 'discipleship-academy.js' }));
});
