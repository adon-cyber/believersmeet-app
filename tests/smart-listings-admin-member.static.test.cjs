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


test('Admin connection and prayer moderation queues are searchable tables using the existing authorized query paths', () => {
    const html = read('admin.html');
    assert.match(html, /id="join-request-search"/);
    assert.match(html, /data-join-request-row/);
    assert.match(html, /updateConversionRequestStatus/);
    assert.match(html, /id="prayer-request-search"/);
    assert.match(html, /data-prayer-request-row/);
    assert.match(html, /get_church_prayer_moderation/);
    assert.match(html, /query\.eq\('church_id', churchId\)/);
});

test('Admin counseling, document, inbox and bulletin registers support search without widening access', () => {
    const html = read('admin.html');
    assert.match(html, /id="counseling-search"/);
    assert.match(html, /data-counseling-row/);
    assert.match(html, /profile\?\.role !== 'church_admin'/);
    assert.match(html, /profile\?\.is_blocked === true/);
    assert.match(html, /id="admin-documents-search"/);
    assert.match(html, /data-document-row/);
    assert.match(html, /createSignedUrl\(doc\.file_path, 600\)/);
    assert.match(html, /id="leadership-inbox-search"/);
    assert.match(html, /data-inbox-row/);
    assert.match(html, /id="announcements-search"/);
    assert.match(html, /data-announcement-row/);
});

test('member resource library uses a searchable signed-download table', () => {
    const html = read('documents.html');
    assert.match(html, /id="documents-search"/);
    assert.match(html, /documents-result-count/);
    assert.match(html, /data-resource-row/);
    assert.match(html, /createSignedUrl\(doc\.file_path, 600\)/);
});

test('member programme register preserves per-user RSVP privacy and existing RSVP actions', () => {
    const html = read('programmes.html');
    assert.match(html, /id="programme-search"/);
    assert.match(html, /id="programme-date-filter"/);
    assert.match(html, /data-programme-row/);
    assert.match(html, /eq\('user_id', loggedInUser\.id\)/);
    assert.match(html, /toggleRsvp\(/);
});

test('member volunteer board uses searchable availability rows and preserves signup/cancel actions', () => {
    const html = read('volunteer.html');
    assert.match(html, /id="volunteer-search"/);
    assert.match(html, /id="volunteer-availability-filter"/);
    assert.match(html, /data-volunteer-opportunity-row/);
    assert.match(html, /get_volunteer_slot_summaries/);
    assert.match(html, /handleVolunteerSignup\(/);
    assert.match(html, /cancelOrChangeShift\(/);
    assert.match(html, /getKampalaDateKey/);
});

test('member volunteer board queries only the safe public-view columns and rejects inactive or past slots', () => {
    const html = read('volunteer.html');
    assert.ok(html.includes(".from('church_volunteer_roster')"));
    assert.ok(html.includes(".select('id, title, description, event_date, church_id, max_capacity, is_active')"));
    assert.ok(html.includes(".select('id, title, max_capacity, is_active, event_date')"));
    assert.ok(!html.includes('is_archived') && !html.includes('archived_at'));
    assert.ok(html.includes('slot.is_active === true'));
    assert.ok(html.includes('targetSlot.is_active !== true'));
    assert.ok(html.includes('slot.event_date >= todayInKampala'));
    assert.ok(html.includes('targetSlot.event_date < getKampalaDateKey'));
    assert.ok(!html.includes('Past slots are archived automatically'));
});

test('Leadership Inbox is a paginated role-gated table with request history and approval controls', () => {
    const html = read('leadership-inbox.html');
    const js = read('js/leadership-inbox.js');
    assert.match(html, /id="leadership-inbox-search"/);
    assert.match(js, /get_my_leadership_inbox_counts/);
    assert.match(js, /get_my_leadership_inbox/);
    assert.match(js, /\['pastor', 'deacon'\]/);
    assert.match(js, /function renderHistory\(row\)/);
    assert.match(js, /data-counseling-id/);
    assert.match(js, /data-assignment-id/);
    assert.match(js, /p_limit: pageSize, p_offset: state\.offset/);
});

test('Pastoral Care member and Pastor record tables remain isolated to authorized RPCs', () => {
    const html = read('pastoral-care.html');
    const js = read('js/pastoral-care.js');
    assert.match(html, /id="member-care-search"/);
    assert.match(html, /id="pastor-care-search"/);
    assert.match(js, /get_my_pastoral_care_requests/);
    assert.match(js, /get_my_pastoral_care_inbox/);
    assert.match(js, /withdraw_my_pastoral_care_request/);
    assert.match(js, /update_my_pastoral_care_assignment_status/);
    assert.doesNotMatch(js, /from\(['"]pastoral_care_requests['"]\)/);
});

test('Visitor registers are searchable while assignment, linking and consent workflows remain RPC-backed', () => {
    const html = read('visitors.html');
    const js = read('js/visitors.js');
    assert.match(html, /id="visitor-register-search"/);
    assert.match(html, /id="visitor-register-filter"/);
    assert.match(html, /id="visitor-assigned-search"/);
    assert.match(js, /data-visitor-row/);
    assert.match(js, /get_church_visitors/);
    assert.match(js, /assign_church_visitor/);
    assert.match(js, /link_church_visitor_to_member/);
    assert.match(js, /withdraw_church_visitor_consent/);
    assert.match(js, /get_my_assigned_church_visitors/);
});

test('Pastoral Care administration uses a searchable eligible-Pastor table and existing configuration RPCs', () => {
    const html = read('pastoral-care-admin.html');
    const js = read('js/pastoral-care-admin.js');
    assert.match(html, /id="pastoral-care-pastor-search"/);
    assert.match(js, /data-pastor-roster-row/);
    assert.match(js, /get_pastoral_care_route_roster/);
    assert.match(js, /set_pastoral_care_routes/);
    assert.match(js, /profile\.role !== 'church_admin'/);
});

test('all expanded smart-listing JavaScript files parse', () => {
    for (const file of [
        'js/attendance.js',
        'js/visitors.js',
        'js/leadership-inbox.js',
        'js/pastoral-care.js',
        'js/pastoral-care-admin.js'
    ]) {
        assert.doesNotThrow(() => new vm.Script(read(file), { filename: file }));
    }
});


test('Super Admin platform registers have search/status controls and keep existing privileged RPC boundaries', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    assert.match(html, /id="super-admin-church-search"/);
    assert.match(html, /id="super-admin-church-status"/);
    assert.match(html, /id="super-admin-user-role-filter"/);
    assert.match(html, /id="super-admin-violation-search"/);
    assert.match(html, /id="super-admin-role-audit-search"/);
    assert.match(html, /id="super-admin-verification-audit-search"/);
    assert.match(html, /id="platform-announcement-audit-search"/);
    assert.match(html, /id="super-admin-moderation-audit-search"/);
    assert.match(js, /super_admin_list_platform_announcements/);
    assert.match(js, /list_church_applications_v2/);
    assert.match(js, /super_admin_list_violation_reports/);
    assert.match(js, /super_admin_list_role_audit_log/);
    assert.match(js, /super_admin_list_profile_verification_audit/);
    assert.match(js, /function applySuperAdminTableFilters\(\)/);
});

test('Super Admin billing subscription, invoice, payment and trial-history tables are filterable', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin-billing.js');
    for (const id of [
        'billing-subscription-search','billing-subscription-status','billing-trial-search',
        'billing-invoice-search','billing-invoice-status','billing-payment-search','billing-payment-status'
    ]) assert.ok(html.includes('id="' + id + '"'), id + ' must exist');
    assert.match(js, /super_admin_list_subscription_dashboard/);
    assert.match(js, /super_admin_list_billing_invoices/);
    assert.match(js, /super_admin_list_billing_payments/);
    assert.match(js, /data-billing-subscription-row/);
    assert.match(js, /data-billing-invoice-row/);
    assert.match(js, /data-billing-payment-row/);
    assert.match(js, /data-billing-trial-row/);
    assert.match(js, /function applySuperAdminBillingFilters\(\)/);
});

test('merchant verification conversation search narrows the existing status/church-scoped thread list only', () => {
    const html = read('super-admin.html');
    const js = read('js/merchant-verification-communications.js');
    assert.match(html, /id="merchant-verification-search"/);
    assert.match(html, /id="merchant-verification-status-filter"/);
    assert.match(js, /list_my_merchant_verification_threads/);
    assert.match(js, /p_status: filter, p_church_id: churchId/);
    assert.match(js, /function renderThreads\(\)/);
    assert.match(js, /visibleThreads/);
    assert.match(js, /merchant-verification-search/);
});

test('Accounting chart of accounts, funds, source reviews and journals have searchable registers', () => {
    const html = read('accounting.html');
    const app = read('js/accounting.js');
    const journals = read('js/accounting-journals.js');
    for (const id of ['journal-list-search','journal-list-status','account-list-search','account-list-type','fund-list-search','fund-list-type','review-list-search']) {
        assert.ok(html.includes('id="' + id + '"'), id + ' must exist');
    }
    assert.match(app, /data-account-summary-row/);
    assert.match(app, /data-fund-summary-row/);
    assert.match(app, /data-review-summary-row/);
    assert.match(app, /accounting\.accounts\.read/);
    assert.match(app, /accounting\.funds\.read/);
    assert.match(journals, /id="jm-search"/);
    assert.match(journals, /id="jm-status-filter"/);
    assert.match(journals, /actionsFor\(journal\)/);
    assert.match(journals, /\.limit\(50\)/);
});

test('reconciliation registers add filters without replacing statement/reconciliation approval actions', () => {
    const js = read('js/accounting-reconciliation-v2.js');
    assert.match(js, /rc-account-search/);
    assert.match(js, /rc-statement-search/);
    assert.match(js, /rc-reconciliation-search/);
    assert.match(js, /data-account-register-row/);
    assert.match(js, /data-statement-register-row/);
    assert.match(js, /data-reconciliation-register-row/);
    assert.match(js, /function applyReconciliationRegisterFilters\(\)/);
    assert.match(js, /approve/);
});

test('Finance Team assignment register uses the server-returned role code and remains permission-gated', () => {
    const html = read('accounting-team.html');
    assert.match(html, /id="finance-role-search"/);
    assert.match(html, /id="finance-role-filter"/);
    assert.match(html, /data-finance-team-row/);
    assert.match(html, /assignment\.financial_role_code/);
    assert.match(html, /can_manage_church_financial_roles/);
});

test('member Subscription history is searchable while invoice checkout and server RPC remain intact', () => {
    const html = read('subscriptions.html');
    const js = read('js/subscriptions.js');
    assert.match(html, /id="subscription-invoice-search"/);
    assert.match(html, /id="subscription-payment-search"/);
    assert.match(html, /id="subscription-invoice-status"/);
    assert.match(html, /id="subscription-payment-status"/);
    assert.match(js, /get_my_church_subscription_overview/);
    assert.match(js, /data-subscription-invoice-row/);
    assert.match(js, /data-subscription-payment-row/);
    assert.match(js, /startCheckout\(/);
});

test('member counselling history remains restricted to the signed-in user while becoming searchable', () => {
    const html = read('counseling.html');
    assert.match(html, /id="counseling-history-search"/);
    assert.match(html, /id="counseling-history-status"/);
    assert.match(html, /\.eq\('user_id', loggedInUser\.id\)/);
    assert.match(html, /userAppointmentRows/);
});

test('leadership board, pastoral queues and visitor manager registers support search with existing RPC contracts', () => {
    const leadership = read('leadership-routing.html');
    const pastoral = read('js/pastoral-care.js');
    const visitors = read('js/visitors.js');
    assert.match(leadership, /id="leadership-board-search"/);
    assert.match(leadership, /data-public-leader-row/);
    assert.match(leadership, /set_church_leadership_board_listing/);
    assert.match(pastoral, /get_my_pastoral_care_requests/);
    assert.match(pastoral, /get_my_pastoral_care_inbox/);
    assert.match(pastoral, /data-member-care-row/);
    assert.match(pastoral, /data-pastor-care-row/);
    assert.match(visitors, /get_church_visitors/);
    assert.match(visitors, /get_my_assigned_church_visitors/);
    assert.match(visitors, /data-visitor-row/);
});


test('Visitor register row markup remains one complete joined HTML row after adding search metadata', () => {
    const js = read('js/visitors.js');
    assert.match(js, /return '<tr data-visitor-row[\s\S]{0,400}<\/strong>' \+/);
    assert.match(js, /data-search="\' \+ esc\(searchText\)/);
});

test('merchant conversation search is available in both Super Admin and Church Dashboard workspaces', () => {
    const superAdmin = read('super-admin.html');
    const churchDashboard = read('church-dashboard.html');
    const js = read('js/merchant-verification-communications.js');
    assert.match(superAdmin, /id="merchant-verification-search"/);
    assert.match(churchDashboard, /id="merchant-verification-search"/);
    assert.match(js, /merchant-verification-search/);
    assert.match(js, /renderEmptyDetail\(\)/);
});


test('programme publishers can save a specific optional date without losing recurring day and time settings', () => {
    const admin = read('admin.html');
    const dashboard = read('church-dashboard.html');
    for (const html of [admin, dashboard]) {
        assert.match(html, /id="prog-date"/);
        assert.match(html, /Specific Programme Date \(optional\)/);
        assert.match(html, /function toProgrammeDateTimestamp\(dateValue\)/);
        assert.match(html, /day_of_week:/);
        assert.match(html, /start_time:/);
        assert.match(html, /end_time:/);
        assert.match(html, /document\.getElementById\('prog-date'\)\.value = ''/);
    }
    assert.match(admin, /programme_date: toProgrammeDateTimestamp/);
    assert.match(dashboard, /programme_date: programmeDate/);
});

test('church programme management registers display the selected programme date', () => {
    const admin = read('admin.html');
    const dashboard = read('church-dashboard.html');
    assert.match(admin, /const programmeDate = p\.programme_date/);
    assert.match(admin, /const programmeDetails = \[dateDisplay, scheduleDisplay\]/);
    assert.match(dashboard, /<th class="py-2 pr-3">Date<\/th>/);
    assert.match(dashboard, /const programmeDate = p\.programme_date/);
    assert.match(dashboard, /data-programme-list-row data-search=/);
});

test('member Events upcoming and archive registers are searchable tables rather than multi-column card grids', () => {
    const html = read('events.html');
    assert.match(html, /id="events-search"/);
    assert.match(html, /id="events-result-count"/);
    assert.match(html, /function renderFilteredEvents\(\)/);
    assert.match(html, /data-event-row/);
    assert.match(html, /function renderArchiveEvents\(pastList\)/);
    assert.match(html, /data-archived-event-row/);
    assert.match(html, /min-w-\[1080px\]/);
    assert.match(html, /min-w-\[940px\]/);
    assert.doesNotMatch(html, /id="events-container" class="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3/);
    assert.doesNotMatch(html, /id="events-archive-container" class="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3/);
});

test('member Events table preserves category filtering, capacity checks, registration, ticket checkout and church Finance contact', () => {
    const html = read('events.html');
    assert.match(html, /function filterCategory\(category, btn\)/);
    assert.match(html, /get_event_capacity_status/);
    assert.match(html, /get_event_registration_stats/);
    assert.match(html, /evt\.is_capacity_full/);
    assert.match(html, /openFreeEventRegistration\(/);
    assert.match(html, /toggleRsvp\(/);
    assert.match(html, /openEventTicketCheckout\(/);
    assert.match(html, /buildFinanceContactUrl\(/);
    assert.match(html, /getEventPricingLabel\(/);
});
