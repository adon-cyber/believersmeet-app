const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Group Leader and Group Admin are selected from the active church directory, not free text', () => {
    const page = read('groups.html');
    assert.match(page, /<select id="group-leader-input" required/);
    assert.match(page, /<select id="group-admin-input" required/);
    assert.match(page, /<select id="edit-group-leader" required/);
    assert.match(page, /<select id="edit-group-admin" required/);
    assert.doesNotMatch(page, /<input[^>]+id="group-leader-input"/);
    assert.doesNotMatch(page, /<input[^>]+id="edit-group-leader"/);
    assert.match(page, /get_church_group_members/);
    assert.match(page, /leader_user_id: leaderUserId/);
    assert.match(page, /group_admin_user_id: groupAdminUserId/);
});

test('Group Admin sees only the pending-request controls for groups assigned to that account', () => {
    const page = read('groups.html');
    assert.match(page, /group\.group_admin_user_id === currentUser\?\.id/);
    assert.match(page, /const adminRequestsPanel = isGroupAdmin && !isAdmin/);
    assert.match(page, /get_pending_group_requests/);
    assert.ok(page.includes("const approveAction = 'reviewGroupRequest(&quot;'"));
    assert.ok(page.includes("const rejectAction = 'reviewGroupRequest(&quot;'"));
    assert.ok(page.includes("onclick=\"' + approveAction + '\""));
    assert.match(page, /!canManageChurchGroups && !groupAdminGroupIds\.has\(groupId\)/);
    assert.match(page, /const canViewRoster = joinedGroupIds\.has\(group\.id\) \|\| canManageChurchGroups \|\| isGroupAdmin/);
});

test('Community group cards render before membership, roster and Group Admin detail requests finish', () => {
    const page = read('groups.html');
    const initStart = page.indexOf('async function initApp()');
    const initEnd = page.indexOf('async function loadGroupAssignableMembers()', initStart);
    const init = page.slice(initStart, initEnd);
    assert.ok(init.indexOf('void loadGroups()') < init.indexOf('fetchUserMemberships()'));
    assert.match(init, /loadGroupAssignableMembers\(\)\s*\.then/);
    assert.match(init, /loadChurchGroups\(currentUserProfile\.church_id \|\| null\)\s*\.catch/);

    const loadStart = page.indexOf('async function loadGroups()');
    const loadEnd = page.indexOf('async function refreshGroupMemberships()', loadStart);
    const loader = page.slice(loadStart, loadEnd);
    assert.match(loader, /withTimeout\(query, 'The community groups request'\)/);
    assert.match(loader, /container\.innerHTML = `/);
    assert.match(loader, /<table class="bm-member-group-list">/);
    assert.match(loader, /groups\.map\(group => \{/);
    assert.match(loader, /data-group-card="true"/);
    const tableRender = loader.indexOf('container.innerHTML = `');
    const secondaryLoads = loader.indexOf('groups.forEach(group =>', tableRender);
    assert.ok(tableRender >= 0 && secondaryLoads > tableRender, 'group table renders before secondary roster/request panels');
    assert.match(loader, /void loadGroupRoster\(group\.id\)/);
    assert.match(loader, /void loadGroupAdminRequestsPanel\(group\.id\)/);
    assert.doesNotMatch(loader, /await window\.sbClient\.rpc\('get_group_member_roster'/);
    assert.match(loader, /renderGroupsLoadError\(error\.message/);
    assert.match(page, /function withTimeout\(/);
});

test('Small Groups page inline controller parses successfully', () => {
    const page = read('groups.html');
    const match = page.match(/<script>\s*(let currentUserProfile[\s\S]*?)<\/script>/);
    assert.ok(match, 'Expected the Groups page controller script.');
    assert.doesNotThrow(() => new vm.Script(match[1]));
});

test('Database validates Group Leader and Group Admin as active members of the same church', () => {
    const migration = read('supabase/migrations/20261211130844_group_leader_and_admin_membership_approval.sql');
    const broadened = read('supabase/migrations/20261211131121_group_assignments_include_active_church_roles.sql');
    assert.match(migration, /leader_user_id uuid/);
    assert.match(migration, /group_admin_user_id uuid/);
    assert.match(migration, /p\.church_id = NEW\.church_id/);
    assert.match(migration, /p\.status = 'active'/);
    assert.match(migration, /COALESCE\(p\.is_blocked, false\) = false/);
    assert.match(broadened, /p\.role IS DISTINCT FROM 'super_admin'/);
});

test('Group Admin approval is enforced server-side and restricted to the assigned group', () => {
    const migration = read('supabase/migrations/20261211130844_group_leader_and_admin_membership_approval.sql');
    assert.match(migration, /private\.can_manage_group_membership\(p_group_id uuid\)/);
    assert.match(migration, /v_group_admin_id = v_actor_id/);
    assert.match(migration, /public\.can_manage_church_content\(v_church_id\)/);
    assert.match(migration, /IF NOT private\.can_manage_group_membership\(p_group_id\) THEN/);
    assert.match(migration, /AND gm\.status = 'pending'/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.review_group_membership\(uuid, uuid, text\)\s+TO authenticated/);
    assert.match(migration, /REVOKE ALL ON FUNCTION private\.can_manage_group_membership\(uuid\)\s+FROM PUBLIC, anon, authenticated, service_role/);
});

test('Member lookup RPC returns only safe name fields and is restricted to church managers', () => {
    const migration = read('supabase/migrations/20261211130844_group_leader_and_admin_membership_approval.sql');
    const broadened = read('supabase/migrations/20261211131121_group_assignments_include_active_church_roles.sql');
    assert.match(migration, /RETURNS TABLE\(user_id uuid, full_name text, display_name text\)/);
    assert.match(migration, /public\.can_manage_church_content\(p_church_id\)/);
    assert.match(broadened, /p\.church_id = p_church_id/);
    assert.match(broadened, /p\.role IS DISTINCT FROM 'super_admin'/);
});
