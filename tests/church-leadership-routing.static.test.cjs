const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('church registration has no role or position selector and identifies automatic Church Admin assignment', () => {
  const page = read('register-church.html');
  assert.doesNotMatch(page, /id="admin-position"/);
  assert.doesNotMatch(page, /adminPosition/);
  assert.match(page, /will become the church's first/);
  assert.match(page, /only after a Super Admin approves the church/);
  assert.match(page, /p_admin_position: 'Church Administrator'/);
});

test('first Church Admin remains provisioned through the Super Admin approval path', () => {
  const migration = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
  assert.match(migration, /Only the Super Admin may appoint or change Church Admins/);
  assert.match(migration, /'church_admin', 'finance', 'pastor', 'deacon', 'member'/);
  // Church registration leaves the applicant as member until the protected
  // Super Admin approval RPC promotes that applicant to Church Admin.
  assert.match(migration, /public\.assign_profile_role/);
  assert.match(migration, /Church Admin access requires an approved assigned church/);
});

test('Church Admin role tools can appoint both Pastors and Deacons', () => {
  const admin = read('admin.html');
  const superAdmin = read('js/super-admin.js');
  const migration = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
  assert.match(admin, /const allowedRoles = \['member', 'finance', 'pastor', 'deacon'\]/);
  assert.match(admin, /'pastor', 'deacon', 'church_admin'/);
  assert.match(superAdmin, /value="deacon"/);
  assert.match(migration, /v_target_church_id IS DISTINCT FROM v_actor_church_id/);
  assert.match(migration, /Only an active, unblocked church member may receive this role/);
  assert.match(migration, /p_new_role = 'church_admin'/);
});

test('only active Pastors and Deacons receive requests assigned to their own approved church', () => {
  const migration = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
  assert.match(migration, /v_profile_church_id IS DISTINCT FROM p_church_id/);
  assert.match(migration, /v_profile_status IS DISTINCT FROM 'active'/);
  assert.match(migration, /v_is_blocked IS TRUE/);
  assert.match(migration, /recipient_profile_id = auth\.uid\(\)/);
  assert.match(migration, /assignment_status IN \('assigned', 'contacted'\)/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.can_view_assigned_church_request\(uuid, text, uuid\)[\s\S]*TO authenticated/);
  assert.match(migration, /An active Pastor or Deacon account is required/);
});

test('counseling is Pastor-only and private prayer requests are not visible to Deacons', () => {
  const migration = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
  assert.match(migration, /p_request_type = 'counseling' AND v_role IS DISTINCT FROM 'pastor'/);
  assert.match(migration, /v_is_private IS TRUE AND v_role IS DISTINCT FROM 'pastor'/);
  assert.match(migration, /recipient\.role = 'pastor'/);
  assert.match(migration, /recipient\.role = 'deacon'[\s\S]{0,250}COALESCE\(NEW\.is_private, false\) IS FALSE/);
});

test('Church Admin alone configures routing and empty routes preserve Admin fallback', () => {
  const migration = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
  const page = read('leadership-routing.html');
  assert.match(migration, /public\.can_manage_church_content\(p_church_id\)/);
  assert.match(migration, /An empty recipient array means Admin fallback/);
  assert.match(page, /No eligible \$\{category\.roles\.join\(' or '\)\} account/);
  assert.match(page, /set_church_request_routes/);
  assert.match(page, /get_church_request_route_roster/);
  assert.match(page, /get_church_request_routes/);
  assert.match(page, /Church Admin/);
});

test('the public leadership board can list only verified appointed Pastors and Deacons', () => {
  const migration = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
  const routing = read('leadership-routing.html');
  const publicChurch = read('js/public-church.js');
  const publicGrantMigration = read('supabase/migrations/20261209081535_restrict_public_church_leader_table_select.sql');
  assert.match(migration, /ADD COLUMN IF NOT EXISTS profile_id uuid/);
  assert.match(migration, /FOREIGN KEY \(profile_id\) REFERENCES public\.profiles\(id\)/);
  assert.match(migration, /p\.role IN \('pastor', 'deacon'\)/);
  assert.match(migration, /ON DELETE CASCADE/);
  assert.match(migration, /sync_church_leadership_profile_eligibility/);
  assert.match(migration, /set_church_leadership_board_listing/);
  assert.match(migration, /get_church_leadership_board_roster/);
  assert.match(routing, /Leadership Board/);
  assert.match(routing, /set_church_leadership_board_listing/);
  assert.match(publicChurch, /leader\.role \|\| leader\.title/);
  assert.match(publicChurch, /select\('id, church_id, name, role, bio, image_url, created_at'\)/);
  assert.match(publicGrantMigration, /REVOKE SELECT ON TABLE public\.church_leaders FROM anon/);
  assert.match(publicGrantMigration, /GRANT SELECT \([\s\S]*created_at[\s\S]*TO anon/);
  assert.match(publicGrantMigration, /REVOKE SELECT \(profile_id\)[\s\S]*FROM anon/);
});

test('Pastor and Deacon inbox uses the scoped RPC, not broad request-table reads', () => {
  const page = read('leadership-inbox.html');
  const controller = read('js/leadership-inbox.js');
  const migration = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
  assert.match(page, /js\/leadership-inbox\.js/);
  assert.match(controller, /get_my_leadership_inbox/);
  assert.match(controller, /get_my_leadership_inbox_counts/);
  assert.match(controller, /update_my_leadership_request_status/);
  assert.match(page, /only records assigned to your account within your own church/i);
  assert.match(migration, /RETURNS TABLE \([\s\S]*assignment_id uuid[\s\S]*is_private boolean/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_my_leadership_inbox/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_leadership_inbox/);
  assert.doesNotMatch(controller, /\.from\('conversion_requests'\)|\.from\('prayer_requests'\)|\.from\('counseling_appointments'\)/);
});

test('assigned Pastors can approve or decline their own counseling appointments', () => {
  const migration = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
  const controller = read('js/leadership-inbox.js');
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.update_counseling_appointment_status/);
  assert.match(migration, /v_is_assigned_pastor := public\.can_view_assigned_church_request/);
  assert.match(migration, /Only this church''s Church Admin or the Pastor assigned to this appointment may respond/);
  assert.match(migration, /AND ca\.status = 'Pending'/);
  assert.match(controller, /Approve appointment/);
  assert.match(controller, /Decline appointment/);
  assert.match(controller, /update_counseling_appointment_status/);
});

test('counseling submission confirmation describes the pastoral and Admin recipients', () => {
  const page = read('counseling.html');
  assert.match(page, /appointment request has been sent to the pastoral care team\. Your Church Admin can also see it/i);
});

test('routing changes are audited and newly assigned users receive a minimal notification', () => {
  const migration = read('supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql');
  assert.match(migration, /church_request_route_audit/);
  assert.match(migration, /action, actor_id/);
  assert.match(migration, /'leadership_request'/);
  assert.match(migration, /Notification text intentionally\s+-- omits counseling\/prayer content/);
});

test('leadership routing inline and Leadership Inbox external controllers parse', () => {
  const vm = require('node:vm');
  const routing = read('leadership-routing.html');
  const scripts = [...routing.matchAll(/<script>([\s\S]*?)<\/script>/gi)];
  assert.ok(scripts.length > 0, 'leadership-routing.html should contain its inline controller');
  for (const match of scripts) assert.doesNotThrow(() => new vm.Script(match[1]), 'leadership-routing inline script should parse');
  assert.match(read('leadership-inbox.html'), /js\/leadership-inbox\.js/);
  assert.doesNotThrow(() => new vm.Script(read('js/leadership-inbox.js')), 'Leadership Inbox controller should parse');
});

test('workspace navigation exposes leadership tools only to the relevant roles', () => {
  const nav = read('js/workspace-nav.js');
  assert.match(nav, /active && \['pastor', 'deacon'\]\.includes\(role\)/);
  assert.match(nav, /active &&[\s\S]{0,100}role === 'church_admin'/);
  assert.match(nav, /canManageChurchContent === true/);
  assert.match(nav, /leadership-inbox\.html/);
  assert.match(nav, /leadership-routing\.html/);
});
