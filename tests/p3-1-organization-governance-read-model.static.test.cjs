const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const migration = read('supabase/migrations/20261230090000_p31_organization_governance_read_model.sql');
const runtime = read('tests/p3_1_organization_governance_read_model.postgres.sql');
const design = read('docs/architecture/p3-1-organization-governance-and-delegation.md');

test('P3.1-A governance directory derives identity from auth.uid and uses a locked-down definer function', () => {
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.get_my_organization_governance_directory\(\s*p_organization_id uuid\s*\)/);
  assert.match(migration, /SECURITY DEFINER/);
  assert.match(migration, /SET search_path = ''/);
  assert.match(migration, /v_actor_id uuid := auth\.uid\(\)/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_my_organization_governance_directory\(uuid\)\s+FROM PUBLIC, anon/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_organization_governance_directory\(uuid\)\s+TO authenticated/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\\.list_my_organization_governance_options\\(\\)/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\\.list_my_organization_governance_options\\(\\)\\s+TO authenticated/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\\.list_my_organization_governance_options\\(\\)\\s+FROM PUBLIC, anon/);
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
  assert.doesNotMatch(migration, /role_code IN \([^)]*'auditor'[^)]*\)/);
  assert.doesNotMatch(migration, /role_code IN \([^)]*'finance_viewer'[^)]*\)/);
});

test('the directory returns only organization and explicit branch membership/role data', () => {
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

test('the PostgreSQL 17 contract fixture exercises cross-organization, role and eligibility boundaries', () => {
  for (const scenario of [
    '$cross_org_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
  for (const scenario of [
    '$owner_options});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$branch_admin_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$auditor_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$finance_viewer_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$member_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$stale_snapshot_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$blocked_profile_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    'P3.1-A: direct client table SELECT access must remain revoked.'
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$admin_options});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$branch_admin_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$auditor_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$finance_viewer_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$member_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$stale_snapshot_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$blocked_profile_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    'P3.1-A: direct client table SELECT access must remain revoked.'
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$auditor_options_denied});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$branch_admin_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$auditor_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$finance_viewer_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$member_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$stale_snapshot_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$blocked_profile_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    'P3.1-A: direct client table SELECT access must remain revoked.'
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$finance_viewer_options_denied});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$branch_admin_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$auditor_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$finance_viewer_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$member_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$stale_snapshot_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$blocked_profile_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    'P3.1-A: direct client table SELECT access must remain revoked.'
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$blocked_options_denied});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$branch_admin_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$auditor_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$finance_viewer_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$member_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$stale_snapshot_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$blocked_profile_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    'P3.1-A: direct client table SELECT access must remain revoked.'
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});

  ]) assert.ok(runtime.includes(scenario), 'missing options scenario: ' + scenario);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$branch_admin_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$auditor_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$finance_viewer_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$member_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$stale_snapshot_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    '$blocked_profile_denied
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});
,
    'P3.1-A: direct client table SELECT access must remain revoked.'
  ]) assert.ok(runtime.includes(scenario), 'missing runtime scenario: ' + scenario);
  assert.match(runtime, /\\ir \.\.\/supabase\/migrations\/20261230090000_p31_organization_governance_read_model\.sql/);
});

test('the P3.1 design keeps Finance, Pastoral Care and branch authority explicitly separate', () => {
  assert.match(design, /Organisation membership does not create branch membership/);
  assert.match(design, /Existing financial roles[\s\S]*must not be copied into organisation roles/);
  assert.match(design, /Pastoral Care notes remain visible only to the assigned, active caregiver/);
  assert.match(design, /Branch Admin authority never extends to another branch/);
});

test('the governance workspace uses only the secured directory RPCs and remains read-only', () => {
  const page = read('organization-governance.html');
  const navigation = read('js/workspace-nav.js');
  assert.match(page, /list_my_organization_governance_options/);
  assert.match(page, /get_my_organization_governance_directory/);
  assert.match(page, /escapeHtml\(value\)/);
  assert.match(page, /Organization Governance/);
  assert.match(page, /read-only/);
  assert.doesNotMatch(page, /\.from\(['"](?:church_organizations|church_organization_branches|organization_memberships|branch_memberships|organization_role_assignments|branch_role_assignments)['"]\)/);
  assert.doesNotMatch(page, /\.rpc\(['"][^'"]*(?:assign|revoke|transfer|suspend|reactivate)[^'"]*['"]/i);
  assert.match(navigation, /client\.rpc\('list_my_organization_governance_options'\)/);
  assert.match(navigation, /__bmCanManageOrganizationGovernance/);
  assert.match(navigation, /href: 'organization-governance\.html'/);
});
