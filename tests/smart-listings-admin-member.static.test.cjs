const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('member group directory provides search and membership-aware filters without removing group discovery cards', () => {
    const html = read('groups.html');
    assert.match(html, /id="group-directory-search"/);
    assert.match(html, /id="group-directory-membership-filter"/);
    assert.match(html, /value="available"/);
    assert.match(html, /value="joined"/);
    assert.match(html, /value="pending"/);
    assert.match(html, /value="leadership"/);
    assert.match(html, /data-group-search=/);
    assert.match(html, /data-member-state=/);
    assert.match(html, /bm-group-card/);
});

test('member-side group filtering only hides cards and preserves existing join/chat/leave actions', () => {
    const html = read('groups.html');
    assert.match(html, /function applyGroupDirectoryFilters\(\)/);
    assert.match(html, /card\.classList\.toggle\('hidden', !show\)/);
    assert.match(html, /joinGroup\('\$\{group\.id\}'\)/);
    assert.match(html, /leaveGroup\('\$\{group\.id\}'\)/);
    assert.match(html, /group-chat\.html\?groupId=/);
});

test('church group management listing is a searchable table with the existing edit and delete handlers', () => {
    const html = read('groups.html');
    assert.match(html, /id="church-groups-search"/);
    assert.match(html, /id="church-groups-policy-filter"/);
    assert.match(html, /bm-group-management-table/);
    assert.match(html, /data-church-group-row/);
    assert.match(html, /openEditGroupModal\('\$\{g\.id\}'\)/);
    assert.match(html, /deleteGroup\('\$\{g\.id\}'\)/);
});

test('group request approval remains scoped to existing group-admin and church-management RPC permissions', () => {
    const html = read('groups.html');
    assert.match(html, /rpc\('get_pending_group_requests'/);
    assert.match(html, /rpc\('review_group_membership_request'/);
    assert.match(html, /canManageChurchGroups/);
    assert.match(html, /isGroupAdmin/);
    assert.match(html, /reviewGroupRequest/);
});

test('Admin Panel profile listing adds search and role filters while preserving the platform-admin allowlist boundary', () => {
    const html = read('admin.html');
    assert.match(html, /id="admin-members-search"/);
    assert.match(html, /id="admin-members-role-filter"/);
    assert.match(html, /data-admin-member-row/);
    assert.match(html, /function applyAdminMemberListFilters\(\)/);
    assert.match(html, /const effectivePlatformAdmin = isSuperAdmin === true/);
    assert.match(html, /\.eq\('church_id', effectiveChurchId\)/);
    assert.match(html, /function updateUserRole\(userId\)/);
});

test('Admin Panel role filters do not enable otherwise-disabled role update controls', () => {
    const html = read('admin.html');
    assert.match(html, /roleChangeAllowed = canManageRoles/);
    assert.match(html, /\$\{roleChangeAllowed \? '' : 'disabled'\}/);
    assert.match(html, /selectEl\.disabled\) return/);
});

test('groups and Admin Panel inline JavaScript remains syntactically valid', () => {
    for (const file of ['groups.html', 'admin.html']) {
        const html = read(file);
        const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
            .filter(match => !/\bsrc\s*=/.test(match[1]) && !/\btype\s*=\s*["']application\//i.test(match[1]));
        assert.ok(scripts.length > 0, file + ' must contain executable inline scripts');
        for (const [index, script] of scripts.entries()) {
            assert.doesNotThrow(
                () => new vm.Script(script[2], { filename: file + '-inline-' + index + '.js' }),
                file + ' inline script ' + index + ' must parse'
            );
        }
    }
});
