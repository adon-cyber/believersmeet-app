'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const migration = fs.readFileSync(
  path.join(__dirname, '../supabase/migrations/20270101190000_p42_discipleship_curriculum_cohorts.sql'),
  'utf8'
);

function functionSection(name) {
  const token = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(token);
  assert.notEqual(start, -1, 'Missing P4.2 function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing P4.2 function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.2 migration requires the P4.0/P4.1 foundation and the existing Small Groups module', () => {
  for (const required of [
    'private.discipleship_curricula',
    'private.discipleship_course_versions',
    'private.discipleship_branch_publications',
    'private.discipleship_enrolments',
    'private.discipleship_user_can_manage_curriculum(uuid,uuid)',
    'private.discipleship_user_can_manage_branch(uuid,uuid,uuid)',
    'private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)',
    'private.discipleship_course_content_is_valid(jsonb)',
    'public.groups'
  ]) {
    assert.ok(migration.includes(required), 'Missing prerequisite: ' + required);
  }
  assert.equal((migration.match(/COMMIT;/g) || []).length, 1, 'Migration must be one clean transaction');
  assert.ok(migration.trimEnd().endsWith('COMMIT;'), 'No SQL may be appended after COMMIT');
});

test('Cohorts, facilitator assignments and cohort enrolments are private, branch-linked tables', () => {
  for (const table of [
    'discipleship_cohorts',
    'discipleship_cohort_facilitators',
    'discipleship_cohort_enrolments'
  ]) {
    assert.ok(migration.includes('CREATE TABLE private.' + table + ' ('));
    assert.ok(migration.includes('ALTER TABLE private.' + table + ' ENABLE ROW LEVEL SECURITY;'));
  }
  assert.ok(migration.includes('FROM PUBLIC, anon, authenticated, service_role'));
  assert.ok(migration.includes('FOREIGN KEY (organization_id, church_id)'));
  assert.ok(migration.includes('FOREIGN KEY (cohort_id, organization_id, church_id)'));
  assert.ok(migration.includes('FOREIGN KEY (enrolment_id, organization_id, church_id)'));
  assert.ok(migration.includes('discipleship_cohort_facilitators_one_active_idx'));
  assert.ok(migration.includes('discipleship_cohort_enrolments_cohort_learner_key'));
});

test('Optional Small Group links are validated to the exact same branch, without duplicating group membership', () => {
  const groupGuard = functionSection('private.validate_discipleship_cohort_group_scope');
  assert.ok(migration.includes('group_id uuid REFERENCES public.groups(id) ON DELETE SET NULL'));
  assert.ok(groupGuard.includes('group_record.church_id'));
  assert.ok(groupGuard.includes('NEW.church_id'));
  assert.ok(groupGuard.includes('IS DISTINCT FROM'));
  assert.ok(migration.includes('discipleship_cohorts_group_scope_guard'));
  assert.ok(!migration.includes('CREATE TABLE private.discipleship_cohort_group_members'));
  assert.ok(!migration.includes('CREATE TABLE private.discipleship_cohort_attendance'));
});

test('Organization curriculum writes require Owner/Administrator while branch publishing requires explicit branch delegation', () => {
  for (const name of [
    'public.list_my_discipleship_curricula',
    'public.create_my_discipleship_curriculum',
    'public.create_my_discipleship_course_version',
    'public.set_my_discipleship_curriculum_status'
  ]) {
    const body = functionSection(name);
    assert.ok(body.includes('discipleship_user_can_manage_curriculum'), name);
    assert.ok(body.includes('auth.uid()'), name);
    assert.ok(body.includes('SET search_path ='), name);
    assert.ok(body.includes('SECURITY DEFINER'), name);
  }

  for (const name of [
    'public.list_my_branch_discipleship_courses',
    'public.create_my_discipleship_branch_publication',
    'public.publish_my_discipleship_branch_course',
    'public.archive_my_discipleship_branch_course',
    'public.create_my_discipleship_cohort',
    'public.set_my_discipleship_cohort_status'
  ]) {
    const body = functionSection(name);
    assert.ok(body.includes('discipleship_user_can_manage_branch'), name);
    assert.ok(body.includes('auth.uid()'), name);
    assert.ok(body.includes('SECURITY DEFINER'), name);
    assert.ok(body.includes("SET search_path = ''"), name);
  }

  assert.ok(functionSection('public.create_my_discipleship_course_version')
    .includes('discipleship_course_content_is_valid'));
  assert.ok(migration.includes('discipleship_branch_publications_one_published_version_idx'));
  assert.ok(migration.includes('This branch already has a published version'));
});

test('Facilitators can access only actively assigned cohorts and only current eligible branch learners', () => {
  const access = functionSection('private.discipleship_user_can_access_cohort');
  assert.ok(access.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(access.includes('discipleship_user_can_manage_branch'));
  assert.ok(access.includes('discipleship_cohort_facilitators'));
  assert.ok(access.includes('facilitator.facilitator_user_id = p_user_id'));
  assert.ok(access.includes("facilitator.assignment_status = 'active'"));
  assert.ok(access.includes('facilitator.revoked_at IS NULL'));

  const detail = functionSection('public.get_my_discipleship_cohort');
  assert.ok(detail.includes('discipleship_user_can_access_cohort'));
  assert.ok(detail.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(detail.includes('enrolment.learner_user_id'));
  assert.ok(!detail.includes('profile.email'));
  assert.ok(!detail.includes('profile.phone'));
  assert.ok(!detail.includes('pastoral_care'));

  const candidates = functionSection('public.list_my_branch_discipleship_enrolment_candidates');
  assert.ok(candidates.includes('discipleship_user_can_manage_branch'));
  assert.ok(candidates.includes('discipleship_user_is_eligible_branch_member'));
});

test('Cohort enrolment assignment is idempotent and all lifecycle changes append audit evidence', () => {
  const add = functionSection('public.add_my_discipleship_cohort_enrolment');
  assert.ok(add.includes('ON CONFLICT (cohort_id, enrolment_id)'));
  assert.ok(add.includes("membership_status = 'removed'"));
  assert.ok(add.includes("'already_added'"));

  const assign = functionSection('public.assign_my_discipleship_cohort_facilitator');
  const revoke = functionSection('public.revoke_my_discipleship_cohort_facilitator');
  assert.ok(assign.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(assign.includes("'cohort_facilitator_assigned'"));
  assert.ok(revoke.includes("'cohort_facilitator_revoked'"));

  for (const action of [
    'curriculum_status_changed',
    'branch_publication_created',
    'branch_course_published',
    'branch_course_archived',
    'cohort_created',
    'cohort_status_changed',
    'cohort_facilitator_assigned',
    'cohort_facilitator_revoked',
    'cohort_enrolment_added',
    'cohort_enrolment_removed'
  ]) {
    assert.ok(migration.includes("'" + action + "'"), 'Missing audit action: ' + action);
  }
  assert.ok(migration.includes('discipleship_audit_events_cohort_fkey'));
});

test('Every P4.2 public RPC is authenticated-only and private helpers stay ungranted', () => {
  const signatures = [
    'public.list_my_discipleship_admin_options()',
    'public.list_my_discipleship_curricula(uuid)',
    'public.create_my_discipleship_curriculum(uuid,text,text)',
    'public.create_my_discipleship_course_version(uuid,text,text,jsonb)',
    'public.set_my_discipleship_curriculum_status(uuid,text)',
    'public.list_my_branch_discipleship_courses(uuid)',
    'public.create_my_discipleship_branch_publication(uuid,uuid,uuid)',
    'public.publish_my_discipleship_branch_course(uuid)',
    'public.archive_my_discipleship_branch_course(uuid)',
    'public.create_my_discipleship_cohort(uuid,text,text,uuid,timestamptz,timestamptz)',
    'public.set_my_discipleship_cohort_status(uuid,text)',
    'public.assign_my_discipleship_cohort_facilitator(uuid,uuid)',
    'public.revoke_my_discipleship_cohort_facilitator(uuid,uuid)',
    'public.list_my_branch_discipleship_enrolment_candidates(uuid)',
    'public.add_my_discipleship_cohort_enrolment(uuid,uuid)',
    'public.remove_my_discipleship_cohort_enrolment(uuid,uuid)',
    'public.list_my_discipleship_cohorts(uuid)',
    'public.get_my_discipleship_cohort(uuid)'
  ];
  for (const signature of signatures) {
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + signature), 'Missing EXECUTE revoke: ' + signature);
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION ' + signature + ' TO authenticated;'), 'Missing authenticated grant: ' + signature);
  }
  assert.ok(migration.includes('REVOKE ALL ON FUNCTION private.discipleship_user_can_access_cohort(uuid,uuid)'));
  assert.ok(migration.includes('FROM PUBLIC, anon, authenticated, service_role'));
});
