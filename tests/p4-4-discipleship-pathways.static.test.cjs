'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = read('supabase/migrations/20270102000000_p44_discipleship_pathways_progression.sql');
const memberPage = read('discipleship-pathways.html');
const memberScript = read('js/discipleship-pathways.js');
const adminPage = read('discipleship-pathway-admin.html');
const adminScript = read('js/discipleship-pathway-admin.js');

function functionSection(name) {
  const token = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(token);
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.4 is chained after the full P4.3-C foundation and exact branch/course-version keys', () => {
  for (const token of [
    'private.discipleship_curricula',
    'private.discipleship_course_versions',
    'private.discipleship_branch_publications',
    'private.discipleship_enrolments',
    'private.discipleship_assessment_definitions',
    'private.discipleship_assessment_attempts',
    'private.discipleship_user_is_eligible_branch_member',
    'private.discipleship_user_can_manage_branch',
    'private.discipleship_user_can_manage_curriculum',
    'discipleship_branch_publications_certificate_scope_key'
  ]) assert.ok(migration.includes(token), 'Missing exact foundation prerequisite: ' + token);

  assert.match(migration, /FOREIGN KEY \(organization_id, curriculum_id, course_version_id\)/);
  assert.match(migration, /FOREIGN KEY \(organization_id, church_id, course_publication_id, curriculum_id, course_version_id\)/);
  assert.match(migration, /UNIQUE \(pathway_publication_id, step_number\)/);
  assert.match(migration, /UNIQUE \(pathway_publication_id, course_publication_id\)/);
});

test('organization-owned pathways and versions are immutable, ordered snapshots', () => {
  assert.match(migration, /CREATE TABLE private\.discipleship_pathways/);
  assert.match(migration, /CREATE TABLE private\.discipleship_pathway_versions/);
  assert.match(migration, /CREATE TABLE private\.discipleship_pathway_version_items/);
  assert.match(migration, /version_number integer NOT NULL CHECK \(version_number BETWEEN 1 AND 10000\)/);
  assert.match(migration, /step_number integer NOT NULL CHECK \(step_number BETWEEN 1 AND 20\)/);
  assert.match(migration, /UNIQUE \(pathway_version_id, step_number\)/);
  assert.match(migration, /UNIQUE \(pathway_version_id, course_version_id\)/);
  assert.match(migration, /CREATE TRIGGER discipleship_pathway_versions_immutable/);
  assert.match(migration, /CREATE TRIGGER discipleship_pathway_version_items_immutable/);

  const create = functionSection('public.create_my_discipleship_pathway_version');
  assert.match(create, /private\.discipleship_user_can_manage_curriculum/);
  assert.match(create, /jsonb_array_length/);
  assert.match(create, /NOT BETWEEN 2 AND 20/);
});

test('branch publication binds every milestone to a published exact branch course publication', () => {
  const publish = functionSection('public.publish_my_discipleship_pathway');
  assert.match(publish, /private\.discipleship_user_can_manage_branch/);
  assert.match(publish, /course_publication\.publication_status = 'published'/);
  assert.match(publish, /curriculum\.curriculum_status = 'active'/);
  assert.match(publish, /v_published_course_count <> v_step_count/);
  assert.match(publish, /discipleship_pathway_branch_publication_items/);
  assert.match(migration, /CREATE UNIQUE INDEX discipleship_pathway_branch_publications_one_current_idx/);
  assert.match(migration, /CREATE TRIGGER discipleship_pathway_branch_publications_guard/);
});

test('progression gates later milestones on course completion and latest required assessment', () => {
  const completion = functionSection('private.discipleship_pathway_course_completion_met');
  const start = functionSection('public.start_my_discipleship_pathway_step');
  assert.match(completion, /enrolment\.enrolment_status = 'completed'/);
  assert.match(completion, /assessment_definition/);
  assert.match(completion, /attempt\.attempt_status = 'submitted'/);
  assert.match(completion, /ORDER BY attempt\.attempt_number DESC, attempt\.submitted_at DESC/);
  assert.match(completion, /IS TRUE/);
  assert.match(start, /previous_item\.step_number < p_step_number/);
  assert.match(start, /Complete every earlier pathway milestone/);
  assert.match(migration, /CREATE TRIGGER discipleship_pathway_course_enrolment_completion_sync/);
  assert.match(migration, /CREATE TRIGGER discipleship_pathway_assessment_completion_sync/);
});

test('pathway completion creates a separate immutable achievement and no duplicate course certificate', () => {
  assert.match(migration, /CREATE TABLE private\.discipleship_pathway_achievements/);
  assert.match(migration, /UNIQUE \(pathway_enrolment_id\)/);
  assert.match(migration, /CREATE TRIGGER discipleship_pathway_achievements_immutable/);
  assert.match(migration, /INSERT INTO private\.discipleship_pathway_achievements/);
  assert.match(migration, /ON CONFLICT \(pathway_enrolment_id\) DO NOTHING/);
  assert.match(migration, /CREATE TABLE private\.discipleship_pathway_events/);
  assert.match(migration, /CREATE TRIGGER discipleship_pathway_events_immutable/);
});

test('private records are RLS protected and only authenticated exact-scope RPCs are callable', () => {
  for (const table of [
    'discipleship_pathways',
    'discipleship_pathway_versions',
    'discipleship_pathway_version_items',
    'discipleship_pathway_branch_publications',
    'discipleship_pathway_branch_publication_items',
    'discipleship_pathway_enrolments',
    'discipleship_pathway_achievements',
    'discipleship_pathway_events'
  ]) {
    assert.match(migration, new RegExp('ALTER TABLE private\\.' + table + ' ENABLE ROW LEVEL SECURITY'));
  }
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
  for (const [name, signature] of [
    ['list_my_discipleship_pathway_course_options', 'uuid'],
    ['create_my_discipleship_pathway_version', 'uuid,uuid,text,text,jsonb'],
    ['publish_my_discipleship_pathway', 'uuid,uuid'],
    ['list_my_discipleship_pathway_admin_workspace', 'uuid,uuid'],
    ['list_my_discipleship_pathways', 'uuid'],
    ['enrol_myself_in_discipleship_pathway', 'uuid'],
    ['start_my_discipleship_pathway_step', 'uuid,integer']
  ]) {
    const section = functionSection('public.' + name);
    assert.match(section, /SECURITY DEFINER/);
    assert.match(section, /SET search_path = ''/);
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION public.' + name + '(' + signature + ') TO authenticated'));
  }
});

test('learner pathway page follows selected branch and safely renders self-only progress', () => {
  assert.match(memberPage, /data-bm-active-branch-workspace="true"/);
  assert.match(memberPage, /Your journeys/);
  assert.match(memberPage, /Pathway achievements/);
  assert.match(memberScript, /BelieversMeetBranchContextReady/);
  assert.match(memberScript, /getSelectedBranch/);
  assert.match(memberScript, /list_my_discipleship_pathways/);
  assert.match(memberScript, /enrol_myself_in_discipleship_pathway/);
  assert.match(memberScript, /start_my_discipleship_pathway_step/);
  assert.match(memberScript, /textContent/);
  assert.doesNotMatch(memberScript, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.doesNotThrow(() => new vm.Script(memberScript, { filename: 'discipleship-pathways.js' }));
});

test('pathway administration calls permission-checked organization and branch RPCs', () => {
  assert.match(adminPage, /Pathway Administration/);
  assert.match(adminPage, /2–20/);
  assert.match(adminScript, /list_my_discipleship_pathway_course_options/);
  assert.match(adminScript, /create_my_discipleship_pathway_version/);
  assert.match(adminScript, /list_my_discipleship_pathway_admin_workspace/);
  assert.match(adminScript, /publish_my_discipleship_pathway/);
  assert.match(adminScript, /getSelectedBranch/);
  assert.match(adminScript, /textContent/);
  assert.doesNotMatch(adminScript, /\.innerHTML\s*=|insertAdjacentHTML|eval\s*\(/);
  assert.doesNotThrow(() => new vm.Script(adminScript, { filename: 'discipleship-pathway-admin.js' }));
});

test('P4.4 migration version is a valid 14-digit UTC timestamp', () => {
  const version = path.basename('20270102000000_p44_discipleship_pathways_progression.sql').slice(0, 14);
  assert.match(version, /^[0-9]{14}$/);
  const hour = Number(version.slice(8, 10));
  assert.ok(hour >= 0 && hour <= 23, 'Supabase migration timestamp hour must be between 00 and 23');
  const date = new Date(version.slice(0, 4) + '-' + version.slice(4, 6) + '-' + version.slice(6, 8) + 'T' +
    version.slice(8, 10) + ':' + version.slice(10, 12) + ':' + version.slice(12, 14) + 'Z');
  assert.ok(!Number.isNaN(date.getTime()), 'Supabase migration timestamp must be a valid UTC date/time');
});
