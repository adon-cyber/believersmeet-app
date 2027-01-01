const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const migration = read('supabase/migrations/20270101120000_p31_organization_governance_read_model.sql');
const roleMigration = read('supabase/migrations/20270101130000_p31_organization_role_lifecycle.sql');
const branchRoleMigration = read('supabase/migrations/20270101140000_p31_branch_role_lifecycle.sql');
const auditMigration = read('supabase/migrations/20270101150000_p31_governance_audit_read_model.sql');
const invitationMigration = read('supabase/migrations/20270101160000_p31_organization_member_invitations.sql');
const runtime = read('tests/p3_1_organization_governance_read_model.postgres.sql');
const design = read('docs/architecture/p3-1-organization-governance-and-delegation.md');

test('P3.1-A governance RPCs use auth.uid, SECURITY DEFINER, and a locked-down search_path', () => {
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.get_my_organization_governance_directory\(\s*p_organization_id uuid\s*\)/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.list_my_organization_governance_options\(\)/);
  assert.match(migration, /SECURITY DEFINER/);
  assert.match(migration, /SET search_path = ''/);
  assert.match(migration, /v_actor_id uuid := auth\.uid\(\)/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_my_organization_governance_directory\(uuid\)\s+FROM PUBLIC, anon/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_organization_governance_directory\(uuid\)\s+TO authenticated/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.list_my_organization_governance_options\(\)\s+FROM PUBLIC, anon/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.list_my_organization_governance_options\(\)\s+TO authenticated/);
});

test('only active eligible Organization Owners and Administrators can read the directory', () => {
  assert.match(migration, /actor\.status = 'active'/);
  assert.match(migration, /COALESCE\(actor\.is_blocked, false\) IS FALSE/);
  assert.match(migration, /actor_membership\.membership_status = 'active'/);
  assert.match(migration, /actor_membership\.profile_status_snapshot = 'active'/);
  assert.match(migration, /actor_membership\.profile_is_blocked_snapshot IS FALSE/);
  assert.match(migration, /actor_role\.role_code IN \('owner', 'administrator'\)/);
  assert.match(migration, /actor_role\.assignment_status = 'active'/);
  assert.match(migration, /actor_role\.revoked_at IS NULL/);
});

test('the directory is scoped to one organization and its explicit branch memberships', () => {
  for (const field of [
    "'organization'", "'branches'", "'members'", "'organization_roles'",
    "'branch_memberships'", "'branch_status'", "'is_primary'", "'is_approved'"
  ]) assert.ok(migration.includes(field), 'missing read-model field ' + field);
  assert.match(migration, /branch\.organization_id = organization\.id/);
  assert.match(migration, /branch_membership\.organization_id = membership\.organization_id/);
  assert.match(migration, /branch_membership\.user_id = membership\.user_id/);
  assert.match(migration, /branch_role\.church_id = branch_membership\.church_id/);
  assert.doesNotMatch(migration, /organization_audit_log|pastoral_care|event_registrations|church_payments|church_invoices|donations/);
  assert.doesNotMatch(migration, /INSERT INTO|UPDATE public\.|DELETE FROM/i);
});

test('the PostgreSQL fixture covers directory access and denial cases', () => {
  for (const scenario of [
    '$owner_test$', '$admin_test$', '$branch_admin_denied$',
    '$auditor_denied$', '$finance_viewer_denied$', '$member_denied$',
    '$cross_org_denied$', '$stale_snapshot_denied$', '$blocked_profile_denied$',
    'P3.1-A: direct client table SELECT access must remain revoked.'
  ]) assert.ok(runtime.includes(scenario), 'missing directory scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20270101120000_p31_organization_governance_read_model\.sql/);
});

test('the organization selector exposes only eligible Owner and Administrator options', () => {
  for (const scenario of [
    '$owner_options$', '$admin_options$', '$auditor_options_denied$',
    '$finance_viewer_options_denied$', '$blocked_options_denied$'
  ]) assert.ok(runtime.includes(scenario), 'missing organization-selector scenario: ' + scenario);
  assert.match(migration, /role_assignment\.role_code IN \('owner', 'administrator'\)/);
  assert.match(migration, /membership\.profile_status_snapshot = 'active'/);
  assert.match(migration, /membership\.profile_is_blocked_snapshot IS FALSE/);
});

test('approved parent organizations receive governance at their first branch while independent single-branch churches stay on the legacy workspace', () => {
  for (const source of [migration, auditMigration]) {
    assert.match(source, /approved_branch\.organization_id = organization\.id/);
    assert.match(source, /approved_branch\.branch_status = 'approved'/);
    assert.match(source, /\) >= 2/);
    assert.match(source, /FROM private\.organization_registration_applications AS parent_application/);
    assert.match(source, /parent_application\.application_status = 'approved'/);
  }
  assert.match(runtime, /registered parent organization Owner received governance navigation from its first branch/);
  assert.match(runtime, /registered parent organization Owner received governance audit navigation from its first branch/);
  assert.match(runtime, /independent single-branch church Owner received new organization governance navigation/);
  assert.match(runtime, /independent single-branch church Owner received new organization audit navigation/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});

test('the governance workspace uses secured directory and role RPCs without direct table access', () => {
  const page = read('organization-governance.html');
  const navigation = read('js/workspace-nav.js');
  assert.match(page, /list_my_organization_governance_options/);
  assert.match(page, /get_my_organization_governance_directory/);
  assert.match(page, /manage_my_organization_role_assignment/);
  assert.match(page, /manage_my_branch_role_assignment/);
  assert.match(page, /transfer_my_organization_ownership/);
  assert.match(page, /data-gov-role-scope/);
  assert.match(page, /data-church-id/);
  assert.match(page, /actorCanManageBranch/);
  assert.match(page, /branchRoleActions/);
  assert.match(page, /escapeHtml\(value\)/);
  assert.match(page, /Governance &amp; Delegation/);
  assert.match(page, /gov-role-reason/);
  assert.match(page, /minlength="10" maxlength="500"/);
  assert.match(page, /window\.confirm\(/);
  assert.match(page, /data-gov-role-open/);
  assert.match(page, /gov-owner-transfer-open/);
  assert.match(page, /gov-owner-target/);
  assert.match(page, /transferSucceeded/);
  assert.match(page, /member\.account_eligible === true/);
  assert.doesNotMatch(page, /\.from\(['"](?:church_organizations|church_organization_branches|organization_memberships|branch_memberships|organization_role_assignments|branch_role_assignments)['"]\)/);
  assert.match(navigation, /client\.rpc\('list_my_organization_governance_options'\)/);
  assert.match(navigation, /__bmCanManageOrganizationGovernance/);
  assert.match(navigation, /href: 'organization-governance\.html'/);
  const inlineScripts = [...page.matchAll(/<script>([\s\S]*?)<\/script>/g)];
  assert.equal(inlineScripts.length, 1, 'expected one inline governance script');
  assert.doesNotThrow(() => new vm.Script(inlineScripts[0][1]), 'governance workspace script must parse');
});


test('P3.1-B role lifecycle RPCs are server-derived, scoped and audited', () => {
  assert.match(roleMigration, /CREATE OR REPLACE FUNCTION public\.manage_my_organization_role_assignment\(/);
  assert.match(roleMigration, /CREATE OR REPLACE FUNCTION public\.transfer_my_organization_ownership\(/);
  assert.match(roleMigration, /v_actor_id uuid := auth\.uid\(\)/);
  assert.match(roleMigration, /SECURITY DEFINER/);
  assert.match(roleMigration, /SET search_path = ''/);
  assert.match(roleMigration, /p_role_code NOT IN \('administrator', 'auditor', 'finance_viewer'\)/);
  assert.match(roleMigration, /p_action NOT IN \('grant', 'suspend', 'reactivate', 'revoke'\)/);
  assert.match(roleMigration, /IF p_role_code = 'administrator' AND NOT v_actor_is_owner/);
  assert.match(roleMigration, /IF p_target_user_id = v_actor_id/);
  assert.match(roleMigration, /INSERT INTO private\.organization_audit_log/);
  assert.match(roleMigration, /UPDATE public\.organization_role_assignments/);
  assert.match(roleMigration, /GRANT EXECUTE ON FUNCTION public\.manage_my_organization_role_assignment/);
  assert.match(roleMigration, /GRANT EXECUTE ON FUNCTION public\.transfer_my_organization_ownership/);
});

test('Owner handover activates the incoming eligible Owner before retiring the outgoing Owner', () => {
  const insertIndex = roleMigration.indexOf('INSERT INTO public.organization_role_assignments');
  const revokeIndex = roleMigration.indexOf('UPDATE public.organization_role_assignments', insertIndex);
  const continuityIndex = roleMigration.indexOf('The handover would leave the organization without an eligible Owner');
  const auditIndex = roleMigration.indexOf("'organization_owner_transferred'");
  assert.ok(insertIndex >= 0 && revokeIndex > insertIndex && continuityIndex > revokeIndex && auditIndex > continuityIndex);
  assert.match(roleMigration, /owner_membership\.profile_status_snapshot = 'active'/);
  assert.match(roleMigration, /owner_membership\.profile_is_blocked_snapshot IS FALSE/);
  assert.match(roleMigration, /FOR UPDATE/);
});

test('P3.1-B runtime fixtures cover role actions, escalation denial, owner continuity and atomic audit evidence', () => {
  for (const scenario of [
    '$admin_cannot_grant_admin$',
    '$branch_admin_cannot_manage_org_roles$',
    '$auditor_cannot_manage_org_roles$',
    '$owner_role_lifecycle$',
    '$admin_role_lifecycle$',
    '$owner_transfer$',
    '$blocked_owner_transfer_denied$',
    '$owner_transfer_visibility$'
  ]) assert.ok(runtime.includes(scenario), 'missing P3.1-B runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20270101130000_p31_organization_role_lifecycle\.sql/);
});


test('P3.1-D branch role lifecycle is exact-branch scoped and uses explicit Branch Admin delegation', () => {
  assert.match(branchRoleMigration, /CREATE OR REPLACE FUNCTION public\.manage_my_branch_role_assignment\(/);
  assert.match(branchRoleMigration, /v_actor_id uuid := auth\.uid\(\)/);
  assert.match(branchRoleMigration, /SECURITY DEFINER/);
  assert.match(branchRoleMigration, /SET search_path = ''/);
  assert.match(branchRoleMigration, /branch\.organization_id = p_organization_id/);
  assert.match(branchRoleMigration, /branch\.church_id = p_church_id/);
  assert.match(branchRoleMigration, /branch_role\.church_id = p_church_id/);
  assert.match(branchRoleMigration, /branch_role\.role_code = 'branch_admin'/);
  assert.match(branchRoleMigration, /IF p_role_code = 'branch_admin'/);
  assert.match(branchRoleMigration, /branch_membership\.is_approved IS TRUE/);
  assert.match(branchRoleMigration, /branch_membership\.profile_status_snapshot = 'active'/);
  assert.match(branchRoleMigration, /INSERT INTO private\.organization_audit_log/);
  assert.match(branchRoleMigration, /branch_church_id,\s+actor_user_id/);
  assert.match(branchRoleMigration, /GRANT EXECUTE ON FUNCTION public\.manage_my_branch_role_assignment/);
  assert.doesNotMatch(branchRoleMigration, /UPDATE public\.profiles|UPDATE public\.church_financial_user_roles/);
});

test('P3.1-D PostgreSQL fixture proves Owner scope, Administrator branch delegation and branch isolation', () => {
  for (const scenario of [
    '$admin_wrong_branch_denied$',
    '$admin_cannot_grant_branch_admin$',
    '$admin_delegated_branch_lifecycle$',
    '$branch_admin_without_org_role_denied$',
    '$ordinary_member_branch_denied$',
    '$owner_branch_role_lifecycle$'
  ]) assert.ok(runtime.includes(scenario), 'missing P3.1-D runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20270101140000_p31_branch_role_lifecycle\.sql/);
  assert.match(runtime, /v_branch_audit_count <> 7/);
});


test('P3.1-E audit history permissions separate audit visibility from reason visibility', () => {
  assert.match(auditMigration, /CREATE OR REPLACE FUNCTION public\.list_my_organization_audit_options\(\)/);
  assert.match(auditMigration, /CREATE OR REPLACE FUNCTION public\.get_my_organization_governance_audit\(/);
  assert.match(auditMigration, /v_actor_id uuid := auth\.uid\(\)/);
  assert.match(auditMigration, /SECURITY DEFINER/);
  assert.match(auditMigration, /SET search_path = ''/);
  assert.match(auditMigration, /role_assignment\.role_code IN \('owner', 'administrator', 'auditor'\)/);
  assert.match(auditMigration, /role_assignment\.role_code IN \('owner', 'administrator'\)/);
  assert.match(auditMigration, /WHEN v_can_read_reason/);
  assert.match(auditMigration, /audit\.action LIKE 'organization_role_%'/);
  assert.match(auditMigration, /audit\.action = 'organization_owner_transferred'/);
  assert.match(auditMigration, /audit\.action LIKE 'branch_role_%'/);
  assert.match(auditMigration, /audit\.action LIKE 'organization_invitation_%'/);
  assert.match(auditMigration, /audit\.action LIKE 'branch_invitation_%'/);
  assert.match(auditMigration, /p_limit > 100/);
  assert.match(auditMigration, /p_before_id/);
  assert.match(auditMigration, /REVOKE ALL ON FUNCTION public\.get_my_organization_governance_audit/);
  assert.match(auditMigration, /GRANT EXECUTE ON FUNCTION public\.get_my_organization_governance_audit/);
  assert.doesNotMatch(auditMigration, /'email'|pastoral_care|donations|church_payments|church_invoices/);
});

test('P3.1-E Auditor history page uses only audit RPCs and never renders private reasons', () => {
  const page = read('governance-audit.html');
  const navigation = read('js/workspace-nav.js');
  assert.match(page, /list_my_organization_audit_options/);
  assert.match(page, /get_my_organization_governance_audit/);
  assert.match(page, /state\.canViewReasons && item\.reason/);
  assert.match(page, /Load more activity/);
  assert.match(page, /Africa\/Kampala/);
  assert.doesNotMatch(page, /\.from\(['"]/);
  assert.doesNotMatch(page, /INSERT INTO|UPDATE public\.|DELETE FROM/i);
  assert.match(navigation, /client\.rpc\('list_my_organization_audit_options'\)/);
  assert.match(navigation, /canAccessOrganizationGovernanceAudit/);
  assert.match(navigation, /const canAccessOrganizationGovernanceAudit = profile\?\.__bmCanAccessOrganizationGovernanceAudit === true/);
  assert.match(navigation, /profile\.__bmCanAccessOrganizationGovernanceAudit = canAccessOrganizationGovernanceAudit/);
  assert.match(navigation, /href: 'governance-audit\.html'/);
  const inlineScripts = [...page.matchAll(/<script>([\s\S]*?)<\/script>/g)];
  assert.equal(inlineScripts.length, 1, 'expected one inline audit-history script');
  assert.doesNotThrow(() => new vm.Script(inlineScripts[0][1]), 'audit-history script must parse');
});

test('P3.1-E runtime fixtures cover role redaction, cursor pagination and access denial', () => {
  for (const scenario of [
    '$owner_audit_history$',
    '$auditor_audit_history$',
    '$finance_viewer_audit_denied$',
    '$ordinary_member_audit_denied$',
    '$blocked_audit_denied$',
    '$stale_audit_denied$',
    '$other_organization_audit_denied$',
    '$branch_admin_audit_denied$'
  ]) assert.ok(runtime.includes(scenario), 'missing P3.1-E runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20270101150000_p31_governance_audit_read_model\.sql/);
  assert.match(runtime, /jsonb_array_length\(v_second->'items'\) <> 3/);
});


test('P3.1-F invitation RPCs are private-token, verified-email and least-privilege scoped', () => {
  assert.match(invitationMigration, /CREATE TABLE private\.organization_member_invitations/);
  assert.match(invitationMigration, /invitation_token uuid NOT NULL DEFAULT gen_random_uuid\(\)/);
  assert.match(invitationMigration, /CREATE UNIQUE INDEX organization_member_invitations_one_pending_per_target_scope/);
  assert.match(invitationMigration, /ALTER TABLE private\.organization_member_invitations FORCE ROW LEVEL SECURITY/);
  assert.match(invitationMigration, /REVOKE ALL ON TABLE private\.organization_member_invitations/);
  assert.match(invitationMigration, /CREATE OR REPLACE FUNCTION public\.create_my_organization_member_invitation\(/);
  assert.match(invitationMigration, /CREATE OR REPLACE FUNCTION public\.list_my_organization_member_invitations\(/);
  assert.match(invitationMigration, /CREATE OR REPLACE FUNCTION public\.revoke_my_organization_member_invitation\(/);
  assert.match(invitationMigration, /CREATE OR REPLACE FUNCTION public\.accept_my_organization_member_invitation\(/);
  assert.match(invitationMigration, /CREATE OR REPLACE FUNCTION public\.check_organization_member_invitation_signup\(/);
  assert.match(invitationMigration, /auth_user\.email_confirmed_at/);
  assert.match(invitationMigration, /v_auth_email IS DISTINCT FROM v_invitation_email/);
  assert.match(invitationMigration, /'organization_invitation'/);
  assert.match(invitationMigration, /'branch_invitation'/);
  assert.match(invitationMigration, /is_billable_member,[\s\S]*\(v_profile_role = 'member'\)/);
  assert.match(invitationMigration, /role_assignment\.role_code = 'owner'/);
  assert.match(invitationMigration, /branch_role\.role_code = 'branch_admin'/);
  assert.match(invitationMigration, /GRANT EXECUTE ON FUNCTION public\.check_organization_member_invitation_signup\(uuid, text\)\s+TO service_role/);
  assert.doesNotMatch(invitationMigration, /INSERT INTO public\.organization_role_assignments|INSERT INTO public\.branch_role_assignments|UPDATE public\.profiles\s+SET church_id/i);
});

test('P3.1-F runtime fixture covers invite scopes, email verification, one-use tokens and audit redaction', () => {
  for (const scenario of [
    '$p31f_owner_create$',
    '$p31f_admin_scope$',
    '$p31f_branch_admin_only_denied$',
    '$p31f_signup_preflight$',
    '$p31f_unverified_email_denied$',
    '$p31f_accept_org_and_branch$',
    '$p31f_rejected_invites$',
    '$p31f_owner_revoke$',
    '$p31f_auditor_redaction$',
    '$p31f_privileged_final_assertions$'
  ]) assert.ok(runtime.includes(scenario), 'missing P3.1-F runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20270101160000_p31_organization_member_invitations\.sql/);
  assert.match(runtime, /CREATE TABLE auth\.users/);
  assert.match(runtime, /CREATE ROLE service_role NOLOGIN/);
  assert.match(runtime, /branch_membership_created' <> 'false'/);
  assert.match(runtime, /branch_membership_created' <> 'true'/);
});
