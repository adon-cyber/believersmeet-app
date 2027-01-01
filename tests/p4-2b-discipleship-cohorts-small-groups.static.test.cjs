'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270101200000_p42b_discipleship_cohorts_small_groups.sql');
const page = read('discipleship-cohorts.html');
const script = read('js/discipleship-cohorts.js');
const academyPage = read('discipleship-academy.html');
const academyAdminPage = read('discipleship-admin.html');

function functionSection(name) {
  const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(startToken);
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.2-B requires the existing M2 Small Groups and P4 Academy foundations', () => {
  for (const token of [
    'public.groups',
    'public.group_members',
    'group_member.status = \'approved\'',
    'private.discipleship_user_is_eligible_branch_member',
    'private.discipleship_user_can_manage_branch',
    'private.discipleship_branch_publications',
    'private.discipleship_enrolments'
  ]) assert.ok(migration.includes(token), 'Missing canonical dependency: ' + token);
  assert.match(migration, /FOREIGN KEY \(group_id\)\s+REFERENCES public\.groups\(id\)/);
  assert.match(migration, /FOREIGN KEY \(organization_id, church_id, publication_id\)/);
  assert.doesNotMatch(migration, /CREATE TABLE\s+private\.discipleship_group_members/i);
  assert.doesNotMatch(migration, /INSERT INTO\s+public\.group_members/i);
  assert.match(migration, /group_id_snapshot/);
});

test('cohort creation enforces manager authority, published course and exact same-branch Small Group', () => {
  const create = functionSection('public.create_my_discipleship_cohort');
  assert.match(create, /auth\.uid\(\)/);
  assert.match(create, /private\.discipleship_user_can_manage_branch/);
  assert.match(create, /publication\.publication_status = 'published'/);
  assert.match(create, /curriculum\.curriculum_status = 'active'/);
  assert.match(create, /small_group\.church_id = p_church_id/);
  assert.match(create, /church\.status = 'approved'/);
  assert.match(create, /group_id_snapshot/);
});

test('cohort participation is voluntary, requires an existing P4.1 enrolment, and rechecks approved group membership', () => {
  const eligible = functionSection('private.discipleship_user_is_eligible_cohort_participant');
  const list = functionSection('public.list_my_discipleship_cohorts');
  const join = functionSection('public.join_my_discipleship_cohort');
  const leave = functionSection('public.leave_my_discipleship_cohort');

  for (const section of [eligible, list]) {
    assert.match(section, /private\.discipleship_user_is_eligible_branch_member/);
  }
  assert.match(join, /private\.discipleship_user_is_eligible_cohort_participant/);
  assert.match(eligible, /group_member\.status = 'approved'/);
  assert.match(list, /has_course_enrolment/);
  assert.match(join, /private\.discipleship_enrolments/);
  assert.match(join, /enrolment\.enrolment_status IN \('active', 'completed'\)/);
  assert.match(join, /ON CONFLICT \(cohort_id, participant_user_id\)/);
  assert.match(leave, /participant\.participant_user_id = v_actor_id/);
  assert.match(leave, /'cohort_left'/);
  assert.doesNotMatch(join, /INSERT INTO public\.group_members/);
});

test('facilitators require explicit cohort assignment; group leadership alone does not grant access', () => {
  const eligible = functionSection('private.discipleship_user_is_eligible_cohort_facilitator');
  const candidates = functionSection('public.list_my_discipleship_cohort_facilitator_candidates');
  const assign = functionSection('public.assign_my_discipleship_cohort_facilitator');
  const facilitated = functionSection('public.list_my_discipleship_facilitated_cohorts');

  assert.match(eligible, /assignment\.assignment_status = 'active'/);
  assert.match(eligible, /private\.discipleship_user_is_eligible_branch_member/);
  assert.match(candidates, /small_group\.leader_user_id/);
  assert.match(assign, /private\.discipleship_user_can_manage_branch/);
  assert.match(assign, /private\.discipleship_user_is_eligible_branch_member/);
  assert.match(facilitated, /private\.discipleship_user_is_eligible_cohort_facilitator/);
  assert.match(facilitated, /active_participants/);
  assert.doesNotMatch(facilitated, /'participant_user_id'\s*,|'lesson_progress'\s*,|'reflection'\s*,/i);
});

test('facilitator and branch manager read models expose aggregates, not participant identities', () => {
  const admin = functionSection('public.list_my_discipleship_cohort_admin_workspace');
  assert.match(admin, /access_current/);
  const facilitator = functionSection('public.list_my_discipleship_facilitated_cohorts');
  for (const section of [admin, facilitator]) {
    assert.match(section, /active_participants/);
    assert.match(section, /completed_course_learners/);
    assert.doesNotMatch(section, /'participant_user_id'\s*,/);
  }
});

test('group deletion, branch changes and publication/curriculum archiving close dependent cohorts', () => {
  assert.match(migration, /CREATE TRIGGER discipleship_cohorts_unlink_before_group_delete/);
  assert.match(migration, /CREATE TRIGGER discipleship_cohorts_unlink_before_group_branch_change/);
  assert.match(migration, /'cohort_group_unlinked'/);
  assert.match(migration, /CREATE TRIGGER discipleship_cohorts_close_on_publication_archive/);
  assert.match(migration, /CREATE TRIGGER discipleship_cohorts_close_on_curriculum_archive/);
  assert.match(migration, /publication_archived/);
  assert.match(migration, /curriculum_archived/);
});

test('P4.2-B public RPCs are SECURITY DEFINER with empty search path and authenticated-only execute', () => {
  const functions = [
    ['public.list_my_discipleship_cohort_groups', 'uuid'],
    ['public.create_my_discipleship_cohort', 'uuid,uuid,uuid,uuid,text,text,timestamptz,timestamptz'],
    ['public.list_my_discipleship_cohort_facilitator_candidates', 'uuid'],
    ['public.assign_my_discipleship_cohort_facilitator', 'uuid,uuid,text'],
    ['public.revoke_my_discipleship_cohort_facilitator', 'uuid,text'],
    ['public.close_my_discipleship_cohort', 'uuid,text'],
    ['public.list_my_discipleship_cohort_admin_workspace', 'uuid,uuid'],
    ['public.list_my_discipleship_cohorts', 'uuid'],
    ['public.get_my_discipleship_cohort_participations', 'uuid'],
    ['public.join_my_discipleship_cohort', 'uuid'],
    ['public.leave_my_discipleship_cohort', 'uuid'],
    ['public.list_my_discipleship_facilitated_cohorts', 'uuid']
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
    'private.discipleship_cohorts',
    'private.discipleship_cohort_participants',
    'private.discipleship_cohort_facilitator_assignments'
  ]) {
    assert.ok(migration.includes('ALTER TABLE ' + table + ' ENABLE ROW LEVEL SECURITY'));
    assert.ok(migration.includes(table));
  }
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
});

test('cohort page uses the shared active branch context and safe DOM text rendering', () => {
  assert.match(page, /data-bm-active-branch-workspace="true"/);
  assert.match(page, /cohort-admin-section/);
  assert.match(page, /cohort-member-section/);
  assert.match(page, /cohort-facilitator-section/);
  for (const rpc of [
    'list_my_discipleship_courses',
    'list_my_discipleship_cohort_groups',
    'list_my_discipleship_cohorts',
    'list_my_discipleship_cohort_admin_workspace',
    'list_my_discipleship_cohort_facilitator_candidates',
    'create_my_discipleship_cohort',
    'assign_my_discipleship_cohort_facilitator',
    'revoke_my_discipleship_cohort_facilitator',
    'close_my_discipleship_cohort',
    'get_my_discipleship_cohort_participations',
    'join_my_discipleship_cohort',
    'leave_my_discipleship_cohort',
    'list_my_discipleship_facilitated_cohorts'
  ]) assert.ok(script.includes(rpc), 'Missing cohort UI RPC: ' + rpc);
  assert.match(script, /BelieversMeetBranchContextReady/);
  assert.match(script, /getSelectedBranch/);
  assert.match(script, /textContent/);
  assert.doesNotMatch(script, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.doesNotThrow(() => new vm.Script(script, { filename: 'discipleship-cohorts.js' }));
  assert.match(academyPage, /discipleship-cohorts\.html/);
  assert.match(academyAdminPage, /discipleship-cohorts\.html/);
});
