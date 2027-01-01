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

test('P4.0 migration requires the explicit M2 membership and P3.1 role foundations', () => {
  assert.match(migration, /church_organizations/);
  assert.match(migration, /organization_memberships/);
  assert.match(migration, /branch_memberships/);
  assert.match(migration, /profile_status_snapshot/);
  assert.match(migration, /manage_my_branch_role_assignment\\(uuid,uuid,uuid,text,text,text\\)/);
  assert.ok(migration.includes('P4.0-A requires the M2 organization, membership and P3.1 audit/role foundations.'));
});

test('Discipleship coordinator is an explicit, auditable branch role', () => {
  assert.match(migration, /branch_role_assignments_role_code_check/);
  assert.match(migration, /'discipleship_coordinator'/);
  assert.match(migration, /p_role_code NOT IN \\([\\s\\S]*?'discipleship_coordinator'/);
  assert.match(migration, /branch_role_assignments[\\s\\S]*?assignment_status = 'active'[\\s\\S]*?revoked_at IS NULL/);
  assert.match(migration, /'coordinator_granted'/);
  assert.match(migration, /'coordinator_suspended'/);
  assert.match(migration, /'coordinator_reactivated'/);
  assert.match(migration, /'coordinator_revoked'/);
  assert.match(migration, /manage_my_branch_role_assignment\\([\\s\\S]*?REVOKE ALL[\\s\\S]*?FROM PUBLIC, anon/);
});

test('P4 authorization uses current explicit organization and exact branch memberships', () => {
  const memberHelper = migration.match(
    /CREATE OR REPLACE FUNCTION private\\.discipleship_user_is_eligible_branch_member\\([\\s\\S]*?\\$function\\$;/
  )?.[0] || '';
  const branchManager = migration.match(
    /CREATE OR REPLACE FUNCTION private\\.discipleship_user_can_manage_branch\\([\\s\\S]*?\\$function\\$;/
  )?.[0] || '';
  const curriculumManager = migration.match(
    /CREATE OR REPLACE FUNCTION private\\.discipleship_user_can_manage_curriculum\\([\\s\\S]*?\\$function\\$;/
  )?.[0] || '';

  assert.match(memberHelper, /profile\\.status = 'active'/);
  assert.match(memberHelper, /COALESCE\\(profile\\.is_blocked, false\\) IS FALSE/);
  assert.match(memberHelper, /organization_membership\\.membership_status = 'active'/);
  assert.match(memberHelper, /branch_membership\\.membership_status = 'active'/);
  assert.match(memberHelper, /branch_membership\\.is_approved IS TRUE/);
  assert.match(memberHelper, /branch_membership\\.profile_status_snapshot = 'active'/);
  assert.match(memberHelper, /organization_branch\\.branch_status = 'approved'/);
  assert.doesNotMatch(memberHelper, /profile\\.church_id\\s*=/);

  assert.match(branchManager, /discipleship_user_is_eligible_branch_member/);
  assert.match(branchManager, /'branch_admin', 'discipleship_coordinator'/);
  assert.match(curriculumManager, /'owner', 'administrator'/);
  assert.match(curriculumManager, /organization_role\\.assignment_status = 'active'/);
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
    assert.match(migration, new RegExp('CREATE TABLE private\\\\.' + table + '\\\\b'));
    assert.match(migration, new RegExp('ALTER TABLE private\\\\.' + table + ' ENABLE ROW LEVEL SECURITY'));
  }

  assert.match(migration, /FOREIGN KEY \\(organization_id, church_id\\)[\\s\\S]*?church_organization_branches/);
  assert.match(migration, /FOREIGN KEY \\(organization_id, curriculum_id, course_version_id\\)[\\s\\S]*?discipleship_course_versions/);
  assert.match(migration, /discipleship_branch_publications_one_published_version_idx/);
  assert.match(migration, /discipleship_enrolments_publication_learner_key/);
  assert.match(migration, /discipleship_lesson_progress_enrolment_lesson_key/);
  assert.match(migration, /reject_discipleship_course_version_mutation/);
  assert.match(migration, /Discipleship course versions are immutable/);
  assert.match(migration, /discipleship_audit_events_org_branch_time_idx/);
});

test('P4 tables and internal authorization helpers grant no direct browser/service access', () => {
  assert.match(
    migration,
    /REVOKE ALL ON TABLE[\\s\\S]*?discipleship_audit_events[\\s\\S]*?FROM PUBLIC, anon, authenticated, service_role/
  );
  for (const signature of [
    'REVOKE ALL ON FUNCTION private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)',
    'REVOKE ALL ON FUNCTION private.discipleship_user_can_manage_branch(uuid,uuid,uuid)',
    'REVOKE ALL ON FUNCTION private.discipleship_user_can_manage_curriculum(uuid,uuid)',
    'REVOKE ALL ON FUNCTION private.reject_discipleship_course_version_mutation()'
  ]) {
    assert.ok(migration.includes(signature), 'Missing protected function ACL: ' + signature);
  }
  assert.match(migration, /SET search_path = ''/);
  assert.match(migration, /Candidate only; do not apply to Staging or/);
});
