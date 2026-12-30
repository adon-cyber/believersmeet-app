const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = name => fs.readFileSync(path.join(root, name), 'utf8');
const migration = read('supabase/migrations/20261230130000_m2_visitor_branch_scope.sql');
const visitorJs = read('js/visitors.js');
const visitorHtml = read('visitors.html');
const runtime = read('tests/m2-visitor-branch-scope.runtime.sql');
const reportingMigration = read('supabase/migrations/20261230140000_m2_visitor_branch_reporting.sql');
const reportingUi = read('js/p1-reporting.js');
const reportingUi = read('js/p1-reporting.js');

test('Visitor Branch Admin authorization is exact-branch and excludes platform admins', () => {
  assert.match(migration, /private\.m2_finance_user_has_branch_role\(\s*auth\.uid\(\),\s*p_church_id,\s*'branch_admin'\s*\)/);
  assert.match(migration, /private\.church_has_subscription_entitlement/);
  assert.match(migration, /NOT public\.is_platform_admin\(auth\.uid\(\)\)/);
  const manager = migration.slice(
    migration.indexOf('CREATE OR REPLACE FUNCTION private.can_manage_church_visitors'),
    migration.indexOf('CREATE OR REPLACE FUNCTION private.can_access_assigned_church_visitor')
  );
  assert.doesNotMatch(manager, /profile\.church_id|p\.church_id\s*=/);
});

test('assigned workers require their own active assignment and explicit active branch membership', () => {
  const helper = migration.slice(
    migration.indexOf('CREATE OR REPLACE FUNCTION private.can_access_assigned_church_visitor'),
    migration.indexOf('CREATE OR REPLACE FUNCTION public.get_my_visitor_admin_branch_options')
  );
  assert.match(helper, /assignment\.assigned_profile_id = auth\.uid\(\)/);
  assert.match(helper, /assignment\.status = 'active'/);
  assert.match(helper, /private\.m2_finance_branch_member_is_active/);
  assert.match(helper, /visitor\.consent_withdrawn_at IS NULL/);
  assert.match(helper, /visitor\.retention_anonymized_at IS NULL/);
});

test('visitor options only expose branches where the caller has the branch_admin role', () => {
  const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.get_my_visitor_admin_branch_options');
  const end = migration.indexOf('CREATE OR REPLACE FUNCTION public.get_church_visitor_intake_settings', start);
  const body = migration.slice(start, end);
  assert.match(body, /private\.can_manage_church_visitors\(church\.id\)/);
  assert.match(body, /membership\.membership_status = 'active'/);
  assert.match(body, /membership\.is_approved IS TRUE/);
  assert.match(body, /branch_status = 'approved'/);
  assert.match(body, /organization\.status = 'active'/);
});

test('visitor admin RPC overloads take an explicit branch and repeat authorization', () => {
  for (const signature of [
    'get_church_visitor_intake_settings(p_church_id uuid)',
    'configure_church_visitor_intake(\n    p_church_id uuid',
    'get_church_visitor_followup_workers(p_church_id uuid)',
    'get_church_visitor_linkable_members(p_church_id uuid)',
    'get_church_visitors(\n    p_church_id uuid',
    'create_church_visitor(\n    p_church_id uuid'
  ]) assert.ok(migration.includes(signature), 'missing branch-scoped Visitor RPC: ' + signature);

  for (const marker of [
    'Only a Visitor Branch Admin may view intake settings',
    'Only a Visitor Branch Admin may configure intake',
    'Only a Visitor Branch Admin may view eligible follow-up workers',
    'Only a Visitor Branch Admin may search for linkable members',
    'Only a Visitor Branch Admin may view this branch visitor register',
    'Only a Visitor Branch Admin may create a visitor record'
  ]) assert.ok(migration.includes(marker), 'missing Visitor Branch Admin guard: ' + marker);
});

test('worker assignment and member-link targets must be active members of the owning branch', () => {
  assert.equal((migration.match(/private\.m2_finance_branch_member_is_active\(profile\.id,\s*v_church_id\)/g) || []).length, 2);
  assert.match(migration, /explicit member of this branch/);
});

test('Visitors UI uses its dedicated Branch Admin-only selector and explicit branch RPC arguments', () => {
  assert.match(visitorJs, /get_my_visitor_admin_branch_options/);
  assert.match(visitorJs, /visitorAdminBranchOptions/);
  assert.match(visitorJs, /visitor-branch-select/);
  assert.match(visitorJs, /p_church_id:\s*churchId/);
  assert.match(visitorJs, /get_church_visitor_intake_settings/);
  assert.match(visitorJs, /get_church_visitors/);
  assert.doesNotMatch(visitorHtml, /data-bm-active-branch-workspace="true"/);
  assert.doesNotMatch(visitorJs, /list_my_active_branch_context_options/);
  assert.doesNotThrow(() => new vm.Script(visitorJs, { filename: 'visitors.js' }));
});

test('runtime fixture exercises secondary-branch CRM, unrelated admins, worker assignment and revocation', () => {
  for (const marker of [
    'tests/church-visitor-management.runtime.sql',
    '20261230130000_m2_visitor_branch_scope.sql',
    'get_my_visitor_admin_branch_options',
    'Branch Admin could not read the secondary branch register',
    'unrelated Church Admin',
    'ordinary branch member',
    'explicitly assigned secondary-branch worker',
    'revoked branch member retained access to an assigned visitor'
  ]) assert.ok(runtime.includes(marker), 'missing Visitor runtime scenario: ' + marker);

  assert.match(runtime, /SELECT church_id FROM public\.profiles/);
  assert.match(runtime, /profiles\.church_id/);
  assert.doesNotMatch(runtime, /UPDATE public\.profiles/i);
});

test('Visitor aggregate reports and export audit use the selected branch without widening worker scope', () => {
  assert.match(reportingMigration, /get_church_visitor_report\(\s*p_church_id uuid/);
  assert.match(reportingMigration, /get_my_visitor_followup_report\(\s*p_church_id uuid/);
  assert.match(reportingMigration, /get_my_visitor_followup_branch_options/);
  assert.match(reportingMigration, /record_visitor_report_export\(\s*p_church_id uuid/);
  assert.match(reportingMigration, /private\.m2_finance_branch_member_is_active/);
  assert.match(reportingUi, /get_my_visitor_admin_branch_options/);
  assert.match(reportingUi, /get_my_visitor_followup_branch_options/);
  assert.match(reportingUi, /p_church_id:\s*reportChurchId/);
  assert.match(reportingUi, /p_church_id:\s*reportChurchId/);
  assert.match(runtime, /M2\.4-G2 reports failed: worker report included the wrong branch or another worker/);
  assert.match(runtime, /aggregate visitor export audit did not record the explicitly selected branch/);
});

test('Visitor aggregate reports use the selected branch and server-authorized Branch Admin or worker options', () => {
  assert.match(reportingUi, /BelieversMeetBranchContextReady/);
  assert.match(reportingUi, /get_my_visitor_admin_branch_options/);
  assert.match(reportingUi, /get_my_visitor_followup_branch_options/);
  assert.match(reportingUi, /p_church_id:\\s*reportChurchId/);
  assert.match(reportingUi, /record_visitor_report_export/);
  assert.match(reportingUi, /branchAwareReporting/);
  assert.doesNotThrow(() => new vm.Script(reportingUi, { filename: 'p1-reporting.js' }));
});

test('Attendance aggregate reporting follows the shared active branch', () => {
  assert.match(reportingUi, /const sharedBranchContext = await/);
  assert.match(reportingUi, /if \\(attendanceSurface && churchId\\)/);
  assert.match(reportingUi, /p_church_id:\\s*churchId/);
});

test('Visitor migration never grants direct access to private PII tables or browser execution to helpers', () => {
  assert.match(migration, /REVOKE ALL ON FUNCTION private\.can_manage_church_visitors\(uuid\)[\s\S]*?FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(migration, /REVOKE ALL ON FUNCTION private\.can_access_assigned_church_visitor\(uuid\)[\s\S]*?FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_visitor_admin_branch_options\(\)[\s\S]*?TO authenticated/);
});
