'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const migrationPath = path.join(
  __dirname,
  '../supabase/migrations/20270101190000_p42_discipleship_curriculum_cohorts.sql'
);
const migration = fs.readFileSync(migrationPath, 'utf8');

function functionSection(name) {
  const token = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(token);
  assert.notEqual(start, -1, 'Missing P4.2 function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.2 requires the P4.0/P4.1 foundation and existing Small Groups', () => {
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
  assert.equal((migration.match(/COMMIT;/g) || []).length, 1, 'Migration must contain one COMMIT');
  assert.ok(migration.trimEnd().endsWith('COMMIT;'), 'No SQL may appear after COMMIT');
});

test('Cohorts, facilitator assignments and cohort enrolments are private and branch-linked', () => {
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

test('Optional Small Group links must reference a group in the exact same branch', () => {
  const guard = functionSection('private.validate_discipleship_cohort_group_scope');
  assert.ok(migration.includes('group_id uuid REFERENCES public.groups(id) ON DELETE SET NULL'));
  assert.ok(guard.includes('group_record.church_id'));
  assert.ok(guard.includes('NEW.church_id'));
  assert.ok(guard.includes('IS DISTINCT FROM'));
  assert.ok(migration.includes('discipleship_cohorts_group_scope_guard'));
  assert.ok(!migration.includes('CREATE TABLE private.discipleship_cohort_group_members'));
  assert.ok(!migration.includes('CREATE TABLE private.discipleship_cohort_attendance'));
});

test('Organization curriculum operations require Owner/Administrator authorization', () => {
  for (const name of [
    'public.list_my_discipleship_curricula',
    'public.create_my_discipleship_curriculum',
    'public.create_my_discipleship_course_version',
    'public.set_my_discipleship_curriculum_status'
  ]) {
    const body = functionSection(name);
    assert.ok(body.includes('discipleship_user_can_manage_curriculum'), name);
    assert.ok(body.includes('auth.uid()'), name);
    assert.ok(body.includes('SECURITY DEFINER'), name);
    assert.ok(body.includes("SET search_path = ''"), name);
  }
  assert.ok(functionSection('public.create_my_discipleship_course_version')
    .includes('discipleship_course_content_is_valid'));
  assert.ok(functionSection('public.set_my_discipleship_curriculum_status')
    .includes('Archived curriculum cannot be reactivated'));
});

test('Branch publication and cohort administration require explicit branch delegation', () => {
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
  const p40Foundation = fs.readFileSync(
    path.join(__dirname, '../supabase/migrations/20270101170000_p40_discipleship_academy_foundation.sql'),
    'utf8'
  );
  assert.ok(p40Foundation.includes('discipleship_branch_publications_one_published_version_idx'));
  assert.ok(functionSection('public.publish_my_discipleship_branch_course')
    .includes('WHEN unique_violation')); 
  assert.ok(migration.includes('This branch already has a published version'));
  assert.ok(functionSection('public.create_my_discipleship_cohort')
    .includes("v_publication.curriculum_status <> 'active'"));
  assert.ok(functionSection('public.set_my_discipleship_cohort_status')
    .includes("curriculum.curriculum_status = 'active'"));
});

test('Facilitator access is assignment-scoped and revoked/blocked users fail closed', () => {
  const options = functionSection('public.list_my_discipleship_admin_options');
  assert.ok(options.includes("'curricula'"));
  assert.ok(options.includes('private.discipleship_course_versions'));
  assert.ok(options.includes("curriculum.curriculum_status = 'active'"));

  const access = functionSection('private.discipleship_user_can_access_cohort');
  assert.ok(access.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(access.includes('discipleship_user_can_manage_branch'));
  assert.ok(access.includes('discipleship_cohort_facilitators'));
  assert.ok(access.includes('facilitator.facilitator_user_id = p_user_id'));
  assert.ok(access.includes("facilitator.assignment_status = 'active'"));
  assert.ok(access.includes('facilitator.revoked_at IS NULL'));

  const assign = functionSection('public.assign_my_discipleship_cohort_facilitator');
  const revoke = functionSection('public.revoke_my_discipleship_cohort_facilitator');
  assert.ok(assign.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(revoke.includes('cohort_facilitator_revoked'));

  const detail = functionSection('public.get_my_discipleship_cohort');
  assert.ok(detail.includes('discipleship_user_can_access_cohort'));
  assert.ok(detail.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(detail.includes('enrolment.learner_user_id'));
  assert.ok(!detail.includes('profile.email'));
  assert.ok(!detail.includes('profile.phone'));
  assert.ok(!detail.includes('pastoral_care'));
});

test('Cohort candidates and roster re-check current membership and open cohort state', () => {
  const candidates = functionSection('public.list_my_branch_discipleship_enrolment_candidates');
  assert.ok(candidates.includes("v_cohort.cohort_status NOT IN ('draft', 'open')"));
  assert.ok(candidates.includes('discipleship_user_can_manage_branch'));
  assert.ok(candidates.includes('discipleship_user_is_eligible_branch_member'));

  const add = functionSection('public.add_my_discipleship_cohort_enrolment');
  assert.ok(add.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(add.includes('ON CONFLICT (cohort_id, enrolment_id)'));
  assert.ok(add.includes("membership_status = 'removed'"));
  assert.ok(add.includes("'already_added'"));

  const list = functionSection('public.list_my_discipleship_cohorts');
  const detail = functionSection('public.get_my_discipleship_cohort');
  assert.ok(list.includes('active_learner_count'));
  assert.ok(list.includes('active_facilitator_count'));
  assert.ok(list.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(detail.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(detail.includes('learner_user_id'));
});

test('Cohort removal locks the learner context and appends an audit event', () => {
  const remove = functionSection('public.remove_my_discipleship_cohort_enrolment');
  assert.ok(remove.includes('FOR UPDATE OF link, enrolment'));
  assert.ok(remove.includes('v_learner_user_id'));
  assert.ok(remove.includes("SET membership_status = 'removed'"));
  assert.ok(remove.includes("'cohort_enrolment_removed'"));
  assert.ok(!remove.includes('RETURNING enrolment.learner_user_id'));
});


test('Academy Administration page exposes curriculum, branch publishing and cohort workflows without direct private-table access', () => {
  const html = fs.readFileSync(path.join(__dirname, '../discipleship-admin.html'), 'utf8');
  const client = fs.readFileSync(path.join(__dirname, '../js/discipleship-admin.js'), 'utf8');
  const nav = fs.readFileSync(path.join(__dirname, '../js/workspace-nav.js'), 'utf8');
  for (const required of [
    'Curriculum Library',
    'Branch Publishing',
    'Cohorts &amp; Facilitators',
    'admin-create-curriculum-form',
    'admin-create-version-form',
    'admin-create-publication-form',
    'admin-create-cohort-form',
    'admin-cohort-detail'
  ]) {
    assert.ok(html.includes(required), 'Missing Academy Administration UI element: ' + required);
  }
  for (const rpcName of [
    'list_my_discipleship_admin_options',
    'list_my_discipleship_curricula',
    'create_my_discipleship_curriculum',
    'create_my_discipleship_course_version',
    'set_my_discipleship_curriculum_status',
    'list_my_branch_discipleship_courses',
    'create_my_discipleship_branch_publication',
    'publish_my_discipleship_branch_course',
    'archive_my_discipleship_branch_course',
    'create_my_discipleship_cohort',
    'set_my_discipleship_cohort_status',
    'assign_my_discipleship_cohort_facilitator',
    'revoke_my_discipleship_cohort_facilitator',
    'list_my_branch_discipleship_enrolment_candidates',
    'add_my_discipleship_cohort_enrolment',
    'remove_my_discipleship_cohort_enrolment',
    'list_my_discipleship_cohorts',
    'get_my_discipleship_cohort'
  ]) {
    assert.ok(client.includes("'" + rpcName + "'"), 'Missing admin RPC call: ' + rpcName);
  }
  assert.ok(client.includes('function escapeHtml'));
  assert.ok(client.includes('escapeHtml(cohort.name)'));
  assert.ok(!client.includes(".from('discipleship_"), 'Browser must not read private Academy tables directly.');
  assert.ok(!client.includes(".from(\"discipleship_"), 'Browser must not read private Academy tables directly.');
  assert.ok(nav.includes('list_my_discipleship_admin_options'));
  assert.ok(nav.includes('list_my_discipleship_cohorts'));
  assert.ok(nav.includes('canAccessDiscipleshipAdmin'));
  assert.ok(nav.includes("href: 'discipleship-admin.html'"));
});

test('Academy Administration browser script parses without syntax errors', () => {
  const client = fs.readFileSync(path.join(__dirname, '../js/discipleship-admin.js'), 'utf8');
  const vm = require('node:vm');
  assert.doesNotThrow(() => new vm.Script(client, { filename: 'discipleship-admin.js' }));
});

test('All P4.2 public RPCs are authenticated-only and private helper execution is revoked', () => {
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
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + signature), 'Missing revoke: ' + signature);
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION ' + signature + ' TO authenticated;'), 'Missing authenticated grant: ' + signature);
  }
  assert.ok(migration.includes('REVOKE ALL ON FUNCTION private.discipleship_user_can_access_cohort(uuid,uuid)'));
});
