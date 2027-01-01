'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const migrationPath = path.join(
  __dirname,
  '../supabase/migrations/20270101170000_p40_discipleship_academy_foundation.sql'
);
const migration = fs.readFileSync(migrationPath, 'utf8');

function functionSection(name) {
  const startToken = 'CREATE OR REPLACE FUNCTION ' + name + '(';
  const start = migration.indexOf(startToken);
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'Missing function terminator: ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

test('P4.0 migration requires the explicit M2 membership and P3.1 role foundations', () => {
  for (const required of [
    'public.church_organizations',
    'public.organization_memberships',
    'public.branch_memberships',
    'profile_status_snapshot',
    'public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)',
    'P4.0-A requires the M2 organization, membership and P3.1 audit/role foundations.'
  ]) {
    assert.ok(migration.includes(required), 'Missing prerequisite contract: ' + required);
  }
});

test('Discipleship coordinator is an explicit, auditable branch role', () => {
  const roleManager = functionSection('public.manage_my_branch_role_assignment');
  assert.ok(migration.includes('branch_role_assignments_role_code_check'));
  assert.ok(migration.includes("'discipleship_coordinator'"));
  assert.ok(roleManager.includes('p_role_code NOT IN'));
  assert.ok(roleManager.includes("'discipleship_coordinator'"));
  assert.ok(roleManager.includes("p_role_code = 'branch_admin'"));
  for (const action of [
    'coordinator_granted',
    'coordinator_suspended',
    'coordinator_reactivated',
    'coordinator_revoked'
  ]) {
    assert.ok(migration.includes("'" + action + "'"), 'Missing audit event: ' + action);
  }
  assert.ok(migration.includes('REVOKE ALL ON FUNCTION public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)'));
  assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)'));
});

test('P4 authorization uses current explicit organization and exact branch memberships', () => {
  const memberHelper = functionSection('private.discipleship_user_is_eligible_branch_member');
  const branchManager = functionSection('private.discipleship_user_can_manage_branch');
  const curriculumManager = functionSection('private.discipleship_user_can_manage_curriculum');

  for (const required of [
    "profile.status = 'active'",
    'COALESCE(profile.is_blocked, false) IS FALSE',
    "organization_membership.membership_status = 'active'",
    "branch_membership.membership_status = 'active'",
    'branch_membership.is_approved IS TRUE',
    "branch_membership.profile_status_snapshot = 'active'",
    "organization_branch.branch_status = 'approved'"
  ]) {
    assert.ok(memberHelper.includes(required), 'Missing membership guard: ' + required);
  }
  assert.ok(!memberHelper.includes('profile.church_id ='));
  assert.ok(branchManager.includes('discipleship_user_is_eligible_branch_member'));
  assert.ok(branchManager.includes("'branch_admin', 'discipleship_coordinator'"));
  assert.ok(curriculumManager.includes("'owner', 'administrator'"));
  assert.ok(curriculumManager.includes("organization_role.assignment_status = 'active'"));
});

test('P4 data is branch-linked, versioned, append-only, and auditable', () => {
  for (const table of [
    'discipleship_curricula',
    'discipleship_course_versions',
    'discipleship_branch_publications',
    'discipleship_enrolments',
    'discipleship_lesson_progress',
    'discipleship_audit_events'
  ]) {
    assert.ok(migration.includes('CREATE TABLE private.' + table + ' ('));
    assert.ok(migration.includes('ALTER TABLE private.' + table + ' ENABLE ROW LEVEL SECURITY;'));
  }

  for (const required of [
    'FOREIGN KEY (organization_id, church_id)',
    'FOREIGN KEY (organization_id, curriculum_id, course_version_id)',
    'discipleship_branch_publications_one_published_version_idx',
    'discipleship_enrolments_publication_learner_key',
    'discipleship_lesson_progress_enrolment_lesson_key',
    'reject_discipleship_course_version_mutation',
    'Discipleship course versions are immutable',
    'discipleship_audit_events_immutable',
    'reject_discipleship_audit_event_mutation',
    'Discipleship audit events are immutable',
    'discipleship_audit_events_org_branch_time_idx'
  ]) {
    assert.ok(migration.includes(required), 'Missing data-model guard: ' + required);
  }
});

test('P4 tables and internal authorization helpers grant no direct browser/service access', () => {
  assert.ok(migration.includes('REVOKE ALL ON TABLE'));
  assert.ok(migration.includes('FROM PUBLIC, anon, authenticated, service_role'));
  for (const signature of [
    'REVOKE ALL ON FUNCTION private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)',
    'REVOKE ALL ON FUNCTION private.discipleship_user_can_manage_branch(uuid,uuid,uuid)',
    'REVOKE ALL ON FUNCTION private.discipleship_user_can_manage_curriculum(uuid,uuid)',
    'REVOKE ALL ON FUNCTION private.reject_discipleship_course_version_mutation()',
    'REVOKE ALL ON FUNCTION private.reject_discipleship_audit_event_mutation()'
  ]) {
    assert.ok(migration.includes(signature), 'Missing protected function ACL: ' + signature);
  }
  assert.ok(migration.includes("SET search_path = ''"));
  assert.ok(migration.includes('Candidate only; do not apply to Staging or'));
});
