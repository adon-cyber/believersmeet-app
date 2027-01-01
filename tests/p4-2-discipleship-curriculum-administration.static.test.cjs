'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270101190000_p42_discipleship_curriculum_administration.sql');
const page = read('discipleship-admin.html');
const script = read('js/discipleship-admin.js');
const academyPage = read('discipleship-academy.html');
const academyScript = read('js/discipleship-academy.js');

function functionSection(name) {
  const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(startToken);
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.2 requires the P4.0/P4.1 protected foundation and append-only version validator', () => {
  for (const required of [
    'private.discipleship_curricula',
    'private.discipleship_course_versions',
    'private.discipleship_branch_publications',
    'private.discipleship_user_can_manage_curriculum(uuid,uuid)',
    'private.discipleship_user_can_manage_branch(uuid,uuid,uuid)',
    'public.list_my_discipleship_courses(uuid)',
    'discipleship_course_versions_immutable',
    'discipleship_course_versions_validate_content'
  ]) assert.ok(migration.includes(required), 'Missing P4.2 prerequisite: ' + required);
});

test('organization curriculum creation and versioning require active owner/admin authority', () => {
  const createCurriculum = functionSection('public.create_my_discipleship_curriculum');
  const createVersion = functionSection('public.create_my_discipleship_course_version');
  const activate = functionSection('public.activate_my_discipleship_curriculum');
  const archive = functionSection('public.archive_my_discipleship_curriculum');

  for (const section of [createCurriculum, createVersion, activate, archive]) {
    assert.ok(section.includes('auth.uid()'), 'Every authoring RPC must derive identity from auth.uid().');
    assert.ok(section.includes('private.discipleship_user_can_manage_curriculum'));
  }
  assert.ok(createVersion.includes('FOR UPDATE'));
  assert.ok(createVersion.includes('max(course_version.version_number)'));
  assert.ok(createVersion.includes('private.discipleship_course_versions'));
  assert.ok(createVersion.includes('p_content'));
  assert.ok(activate.includes('v_version_count = 0'));
  assert.ok(archive.includes("'curriculum_archived'"));
});

test('branch publication is restricted to the exact approved branch and its delegated managers', () => {
  const createPublication = functionSection('public.create_my_discipleship_branch_publication');
  const publish = functionSection('public.publish_my_discipleship_branch_course');
  const archive = functionSection('public.archive_my_discipleship_branch_course');

  for (const section of [createPublication, publish, archive]) {
    assert.ok(section.includes('auth.uid()'));
    assert.ok(section.includes('private.discipleship_user_can_manage_branch'));
    assert.ok(section.includes('p_organization_id'));
    assert.ok(section.includes('p_church_id'));
  }
  assert.ok(createPublication.includes("v_curriculum_status IS DISTINCT FROM 'active'"));
  assert.ok(publish.includes("publication_status = 'published'"));
  assert.ok(publish.includes('unique_violation'));
  assert.ok(publish.includes('branch_course_published'));
  assert.ok(archive.includes("publication_status = 'archived'"));
  assert.ok(archive.includes('branch_course_archived'));
  assert.ok(migration.includes('discipleship_branch_publications_one_open_version_idx'));
});

test('branch administration read model returns aggregate learner counts and hides course content from coordinators', () => {
  const list = functionSection('public.list_my_discipleship_admin_workspace');
  const canManage = functionSection('public.can_manage_my_discipleship_workspace');
  for (const required of [
    'private.discipleship_user_can_manage_curriculum',
    'private.discipleship_user_can_manage_branch',
    'active_enrolments',
    'completed_enrolments',
    'withdrawn_enrolments',
    'unique_learners',
    'CASE',
    'WHEN v_can_manage_curriculum THEN course_version.content'
  ]) assert.ok(list.includes(required), 'Missing safe administration read model field: ' + required);
  assert.ok(canManage.includes('private.discipleship_user_can_manage_branch'));
  assert.ok(canManage.includes('private.discipleship_user_can_manage_curriculum'));
  assert.ok(!list.includes('learner_user_id,'));
});

test('all P4.2 RPCs grant only authenticated execute and preserve private table isolation', () => {
  const functions = [
    'public.can_manage_my_discipleship_workspace(uuid,uuid)',
    'public.list_my_discipleship_admin_workspace(uuid,uuid)',
    'public.create_my_discipleship_curriculum(uuid,text,text)',
    'public.create_my_discipleship_course_version(uuid,uuid,text,text,jsonb)',
    'public.activate_my_discipleship_curriculum(uuid,uuid)',
    'public.archive_my_discipleship_curriculum(uuid,uuid)',
    'public.create_my_discipleship_branch_publication(uuid,uuid,uuid,uuid)',
    'public.publish_my_discipleship_branch_course(uuid,uuid,uuid)',
    'public.archive_my_discipleship_branch_course(uuid,uuid,uuid)'
  ];
  for (const signature of functions) {
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION ' + signature));
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION ' + signature));
  }
  assert.ok(migration.includes('FROM PUBLIC, anon'));
  assert.ok(migration.includes("SET search_path = ''"));
});

test('P4.2 admin interface is branch-context aware and renders all database text safely', () => {
  assert.match(page, /data-bm-active-branch-workspace="true"/);
  assert.match(page, /discipleship-admin-status/);
  assert.match(page, /curriculum-create-form/);
  assert.match(page, /course-version-form/);
  assert.match(script, /BelieversMeetBranchContextReady/);
  assert.match(script, /getSelectedBranch/);
  for (const rpc of [
    'list_my_discipleship_admin_workspace',
    'create_my_discipleship_curriculum',
    'create_my_discipleship_course_version',
    'activate_my_discipleship_curriculum',
    'archive_my_discipleship_curriculum',
    'create_my_discipleship_branch_publication',
    'publish_my_discipleship_branch_course',
    'archive_my_discipleship_branch_course'
  ]) assert.ok(script.includes(rpc), 'Missing admin action RPC: ' + rpc);
  assert.ok(script.includes("state.client.rpc(rpc, args)"), 'Admin action buttons must call the shared authenticated RPC dispatcher.');
  assert.match(script, /textContent/);
  assert.doesNotMatch(script, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.doesNotMatch(academyScript, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.match(academyPage, /academy-admin-link/);
  assert.match(academyScript, /can_manage_my_discipleship_workspace/);
  assert.doesNotThrow(() => new vm.Script(script, { filename: 'discipleship-admin.js' }));
  assert.doesNotThrow(() => new vm.Script(academyScript, { filename: 'discipleship-academy.js' }));
});
