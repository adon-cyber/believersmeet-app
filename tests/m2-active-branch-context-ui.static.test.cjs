const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const workspaceNav = read('js/workspace-nav.js');
const workspaceCss = read('css/workspace-nav.css');
const accounting = read('js/accounting.js');
const accountingHtml = read('accounting.html');
const attendance = read('js/attendance.js');
const attendanceHtml = read('attendance.html');
const groups = read('groups.html');
const pastoral = read('js/pastoral-care-admin.js');
const pastoralHtml = read('pastoral-care-admin.html');
const migration = read('supabase/migrations/20261230080000_m2_active_branch_context_options.sql');
const pastoralBranchMigration = read('supabase/migrations/20261229240000_m2_pastoral_care_branch_scope.sql');
const runtime = read('tests/m2-organization-core-postgres17.runtime.sql');

test('shared workspace shell uses server-authorized branch options and revalidates switches', () => {
  assert.match(workspaceNav, /list_my_active_branch_context_options/);
  assert.match(workspaceNav, /async select\(branchId\)[\s\S]*?options = await fetchOptions\(\)/);
  assert.match(workspaceNav, /bmActiveBranchContext:v1:/);
  assert.match(workspaceNav, /bm:active-branch-changed/);
  assert.match(workspaceNav, /window\.location\.reload\(\)/);
  assert.match(workspaceNav, /navigationChurchId = branchContext \? branchContext\.getSelectedBranchId\(\) :/);
  assert.match(workspaceNav, /select\.addEventListener\('change', async \(\) => \{[\s\S]*?host\.removeAttribute\('aria-busy'\);[\s\S]*?\}\s*\);/);
});

test('selector is opt-in and remains hidden on unsupported or single-context pages', () => {
  assert.match(workspaceNav, /!document\.body\.hasAttribute\('data-bm-active-branch-workspace'\)/);
  assert.match(workspaceNav, /options\.length <= 1/);
  assert.match(workspaceCss, /\.bm-workspace-branch-context\.hidden \{ display: none !important; \}/);
  for (const html of [accountingHtml, attendanceHtml, groups, pastoralHtml]) {
    assert.match(html, /data-bm-active-branch-workspace="true"/);
  }
});

test('Accounting requests the selected branch and retains server permission checks', () => {
  assert.match(accounting, /getSelectedBranchId/);
  assert.match(accounting, /has_church_financial_permission/);
  assert.match(accounting, /p_church_id:\s*state\.churchId/);
  assert.match(accounting, /requestedChurchId && state\.isSuperAdmin/);
  assert.match(accounting, /branchContext \? selectedBranchId : \(profile\.church_id \|\| null\)/);
});

test('Attendance and Groups request the selected branch without changing profiles.church_id', () => {
  assert.match(attendance, /getSelectedBranchId/);
  assert.match(attendance, /p_church_id:\s*currentChurchId/);
  assert.match(attendance, /branchContext \? branchContext\.getSelectedBranchId\?\.\(\) : \(profile\.church_id \|\| null\)/);
  assert.match(groups, /getSelectedBranchId/);
  assert.match(groups, /p_church_id:\s*activeGroupChurchId/);
  assert.match(groups, /activeGroupChurchId = branchContext \? branchContext\.getSelectedBranchId\?\.\(\) : \(currentUserProfile\.church_id \|\| null\)/);
  assert.match(groups, /\.eq\('church_id',\s*activeGroupChurchId\)/);
  assert.equal((groups.match(/currentUserProfile\.church_id/g) || []).length, 1,
    'the legacy primary church ID may appear only as the one-branch fallback');
});

test('Pastoral Care uses selected-branch RPCs and keeps authorization server-side', () => {
  // The browser must not call the SECURITY DEFINER authorization helper directly.
  assert.doesNotMatch(pastoral, /can_manage_pastoral_care_configuration/);
  assert.match(pastoral, /permission helper is intentionally not executable by browser roles/);
  assert.match(pastoral, /state\.branchContext[\s\S]*?state\.churchId/);
  assert.match(pastoral, /get_pastoral_care_route_roster', \{\s*p_church_id:\s*state\.churchId/);
  assert.match(pastoral, /get_pastoral_care_admin_policy'[\s\S]*?p_church_id:\s*state\.churchId/);
  assert.match(pastoral, /get_pastoral_care_routes'[\s\S]*?p_church_id:\s*state\.churchId/);
  assert.match(pastoral, /rosterResult\.error && isUnavailableRpc\(rosterResult\.error\)/);
  assert.match(pastoral, /state\.branchScopeMode === 'branch'[\s\S]*?state\.profile\.role === 'church_admin'/);
  assert.match(pastoral, /state\.churchId === state\.profile\.church_id/);
  assert.match(pastoral, /primary-branch fallback is safe only when the selected/);
  assert.match(pastoral, /state\.branchScopeMode = 'legacy-primary'/);

  // The branch RPCs enforce the exact selected branch on the server.
  assert.ok(pastoralBranchMigration.includes(
    'CREATE OR REPLACE FUNCTION public.can_manage_pastoral_care_configuration(p_church_id uuid)'
  ));
  assert.ok(pastoralBranchMigration.includes(
    'CREATE OR REPLACE FUNCTION public.get_pastoral_care_route_roster(p_church_id uuid)'
  ));
  assert.ok(pastoralBranchMigration.includes(
    'IF p_church_id IS NULL OR NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN'
  ));
  assert.ok(pastoralBranchMigration.includes(
    'CREATE OR REPLACE FUNCTION public.get_pastoral_care_routes(p_church_id uuid)'
  ));
  assert.ok(pastoralBranchMigration.includes(
    'OR NOT public.can_manage_pastoral_care_configuration(p_church_id) THEN'
  ));
});

test('all shared branch-context consumer scripts compile without syntax errors', () => {
  for (const [name, source] of [
    ['workspace-nav.js', workspaceNav],
    ['accounting.js', accounting],
    ['attendance.js', attendance],
    ['pastoral-care-admin.js', pastoral]
  ]) {
    assert.doesNotThrow(() => new vm.Script(source, { filename: name }), name + ' must parse.');
  }
});

test('branch context options never create membership or update the legacy profile pointer', () => {
  assert.doesNotMatch(workspaceNav, /UPDATE\s+public\.profiles/i);
  assert.doesNotMatch(migration, /UPDATE\s+public\.profiles|INSERT\s+INTO\s+public\.branch_memberships/i);
  assert.match(migration, /branch_membership\.membership_status = 'active'/);
  assert.match(migration, /branch_membership\.is_approved IS TRUE/);
  assert.match(migration, /profile_is_blocked_snapshot IS FALSE/);
  assert.match(runtime, /Organization Owner received a branch option without explicit branch membership/);
  assert.match(runtime, /revoked branch membership remained selectable/);
  assert.match(runtime, /pending branch\/organization membership was exposed as an active context/);
});
