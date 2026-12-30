const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const runtimePath = path.join(__dirname, 'm2-organization-core-postgres17.runtime.sql');
const workflowPath = path.join(__dirname, '..', '.github', 'workflows', 'm2-organization-core-postgres17.yml');
const runtime = fs.readFileSync(runtimePath, 'utf8');
const workflow = fs.readFileSync(workflowPath, 'utf8');

test('core M2 migrations are included in dependency order in one disposable PostgreSQL database', () => {
  const migrations = [
    '20261229170000_m2_organization_branch_foundation.sql',
    '20261229180000_m2_organization_provisioning_compatibility.sql',
    '20261229190000_m2_profile_membership_lifecycle.sql',
    '20261229200000_m2_profile_branch_role_mirror.sql',
    '20261229210000_m2_organization_billing_entitlement.sql',
    '20261229220000_m2_organization_billing_access.sql',
    '20261230080000_m2_active_branch_context_options.sql',
  ];
  let previous = -1;
  for (const migration of migrations) {
    const next = runtime.indexOf(migration);
    assert.notEqual(next, -1, 'missing migration ' + migration);
    assert.ok(next > previous, migration + ' is out of dependency order');
    previous = next;
  }
});

test('read-only acceptance checkpoints execute immediately after their prerequisite migration stage', () => {
  const stages = [
    ['20261229170000_m2_organization_branch_foundation.sql', 'm2_organization_branch_foundation.sql', '20261229180000_m2_organization_provisioning_compatibility.sql'],
    ['20261229180000_m2_organization_provisioning_compatibility.sql', 'm2_organization_provisioning_compatibility.sql', '20261229190000_m2_profile_membership_lifecycle.sql'],
    ['20261229190000_m2_profile_membership_lifecycle.sql', 'm2_profile_membership_lifecycle.sql', '20261229200000_m2_profile_branch_role_mirror.sql'],
    ['20261229200000_m2_profile_branch_role_mirror.sql', 'm2_profile_branch_role_mirror.sql', '20261229210000_m2_organization_billing_entitlement.sql'],
    ['20261229210000_m2_organization_billing_entitlement.sql', 'm2_organization_billing_entitlement.sql', '20261229220000_m2_organization_billing_access.sql'],
    ['20261229220000_m2_organization_billing_access.sql', 'm2_organization_billing_access.sql', '20261230080000_m2_active_branch_context_options.sql'],
    ['20261230080000_m2_active_branch_context_options.sql', 'm2_active_branch_context_options.sql', null],
  ];
  for (const [migration, check, nextMigration] of stages) {
    const migrationPosition = runtime.indexOf(migration);
    const checkPosition = runtime.indexOf(check, migrationPosition + migration.length);
    assert.notEqual(migrationPosition, -1, 'missing migration ' + migration);
    assert.notEqual(checkPosition, -1, 'missing acceptance script ' + check);
    assert.ok(checkPosition > migrationPosition, check + ' must run after its prerequisite migration');
    if (nextMigration) {
      const nextPosition = runtime.indexOf(nextMigration, migrationPosition + migration.length);
      assert.notEqual(nextPosition, -1, 'missing next migration ' + nextMigration);
      assert.ok(checkPosition < nextPosition, check + ' must run before the next migration stage');
    }
  }
});

test('fixture seeds protected legacy billing function ACLs before CREATE OR REPLACE migrations', () => {
  for (const marker of [
    'CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(',
    'CREATE OR REPLACE FUNCTION public.get_billable_member_count(',
    'CREATE OR REPLACE FUNCTION public.issue_due_church_subscription_invoices()',
    'REVOKE ALL ON FUNCTION private.church_has_subscription_entitlement(uuid, timestamptz)',
    'REVOKE ALL ON FUNCTION public.get_billable_member_count(uuid)',
    'REVOKE ALL ON FUNCTION public.issue_due_church_subscription_invoices()',
  ]) {
    assert.ok(runtime.includes(marker), 'missing Staging ACL fixture: ' + marker);
  }
});

test('fixture covers cross-branch deduplication, entitlement, immutable billing anchor and Owner-only billing contact', () => {
  for (const marker of [
    'get_billable_member_count',
    'church_has_subscription_entitlement',
    'set_my_organization_billing_contact',
    'organization_billing_contact_changed',
    'billing-account branch',
    'ordinary branch member could change organization billing contact',
  ]) {
    assert.ok(runtime.includes(marker), 'missing integration assertion: ' + marker);
  }
});

test('secondary branch approval requires an existing eligible Owner and never creates another Owner', () => {
  for (const marker of [
    'additional branch created an unexpected Organization Owner',
    'additional branch was approved without an active eligible Organization Owner',
    'rejected additional-branch approval changed its pending lifecycle state',
  ]) {
    assert.ok(runtime.includes(marker), 'missing secondary-branch ownership assertion: ' + marker);
  }
});

test('active branch context is an explicit-membership options RPC and is part of the integrated migration chain', () => {
  assert.ok(runtime.includes('20261230080000_m2_active_branch_context_options.sql'));
  for (const marker of [
    'list_my_active_branch_context_options',
    'member with two explicit active branch memberships',
    'Organization Owner received a branch option without explicit branch membership',
    'pending branch/organization membership was exposed as an active context',
    'revoked branch membership remained selectable',
    'unauthenticated caller received branch context options',
  ]) {
    assert.ok(runtime.includes(marker), 'missing branch context integration assertion: ' + marker);
  }
});

test('workflow uses PostgreSQL 17 and never connects to a live Supabase project', () => {
  assert.match(workflow, /postgres:17/);
  assert.match(workflow, /tests\/m2-organization-core-postgres17\.runtime\.sql/);
  assert.doesNotMatch(runtime, /namosoubpvwbspuczzqj|tgwbhvutozgcmnthxhzo|SUPABASE_URL|SERVICE_ROLE_KEY/i);
});
