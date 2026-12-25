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
    assert.match(html, /bm-member-group-list/);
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
    assert.match(html, /rpc\('review_group_membership'/);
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


test('member Groups directory and approved group rosters use compact listing tables rather than repeated cards', () => {
    const html = read('groups.html');
    assert.match(html, /bm-member-group-list/);
    assert.match(html, /<th>Fellowship group<\/th>/);
    assert.match(html, /bm-member-group-roster/);
    assert.match(html, /aria-label="Approved group members"/);
    assert.doesNotMatch(html, /class="bm-group-card flex min-w-0 flex-col/);
});

test('attendance sessions render as searchable tables and retain select/open/close actions', () => {
    const page = read('attendance.html');
    const js = read('js/attendance.js');
    assert.match(page, /id="attendance-session-search"/);
    assert.match(js, /bm-attendance-session-table/);
    assert.match(js, /data-select-session=/);
    assert.match(js, /data-set-session-status=/);
    assert.match(js, /attendance-session-search/);
    assert.match(js, /attendance_list_sessions/);
});

test('donor giving history renders as a searchable and status-filtered transaction table', () => {
    const html = read('giving-history.html');
    assert.match(html, /id="history-search"/);
    assert.match(html, /id="history-status-filter"/);
    assert.match(html, /giving-history-table/);
    assert.match(html, /data-check-transaction=/);
    assert.match(html, /data-print-receipt=/);
    assert.match(html, /activeRange/);
});

test('church dashboard member and programme lists are searchable tables', () => {
    const html = read('church-dashboard.html');
    assert.match(html, /id="church-members-search"/);
    assert.match(html, /id="church-members-role-filter"/);
    assert.match(html, /id="church-programmes-search"/);
    assert.match(html, /data-member-list-row/);
    assert.match(html, /data-programme-list-row/);
    assert.match(html, /get_church_members_for_admin/);
});


test('Admin finance register has donor search and payment-status filtering without changing receipt actions', () => {
    const html = read('admin.html');
    assert.match(html, /id="finance-transactions-search"/);
    assert.match(html, /id="finance-transactions-status"/);
    assert.match(html, /data-finance-row/);
    assert.match(html, /populateAndShowReceipt\(window\._recentTransactions/);
    assert.match(html, /applyFinanceTransactionFilters/);
});

test('Admin volunteer serving register has search and open/filled filters while retaining slot actions', () => {
    const html = read('admin.html');
    assert.match(html, /id="admin-volunteer-slots-search"/);
    assert.match(html, /id="admin-volunteer-slots-status"/);
    assert.match(html, /data-volunteer-slot-row/);
    assert.match(html, /deleteRosterSlot\('\$\{slot\.id\}'\)/);
    assert.match(html, /viewSlotMembers\('\$\{slot\.id\}'/);
});
