'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const page = read('attendance.html');
const client = read('js/attendance.js');
const nav = read('js/workspace-nav.js');
const how = read('system-flow.html');
const implementation = read('docs/P1_VISITOR_ATTENDANCE_IMPLEMENTATION.md');

test('recovered attendance workspace is wired to the current shared app shell', () => {
    assert.ok(page.includes('js/workspace-nav.js'));
    assert.ok(page.includes('js/attendance.js'));
    assert.ok(nav.includes("href: 'attendance.html'"));
    assert.ok(nav.includes("label: 'Attendance & Check-In'"));
    assert.ok(nav.includes("...(active ? [{ href: 'attendance.html'"));
    assert.ok(how.includes('href="attendance.html"'));
    assert.ok(how.includes('service and small-group attendance'));
    assert.equal((page.match(/js\/church-branding\.js/g) || []).length, 1);
});

test('attendance browser flow calls the protected RPC contract and not private attendance tables directly', () => {
    for (const rpc of [
        'attendance_list_manageable_groups',
        'attendance_create_schedule',
        'attendance_expand_schedule',
        'attendance_list_sessions',
        'attendance_get_session_roster',
        'attendance_mark_member',
        'attendance_set_visitor_count',
        'attendance_set_session_status',
        'attendance_issue_checkin_code',
        'attendance_self_checkin',
        'attendance_my_history'
    ]) {
        assert.ok(client.includes("'" + rpc + "'"), 'missing protected RPC call: ' + rpc);
    }
    assert.ok(client.includes("client.rpc(name, args)"));
    assert.ok(!/\.from\(\s*['"]church_attendance_(schedules|sessions|records|audit_log)['"]/.test(client));
    assert.ok(!/\.from\(\s*['"]private\.church_attendance_/.test(client));
    assert.ok(!/service[_-]?role|SUPABASE_SERVICE_ROLE_KEY/i.test(client));
});

test('member self check-in uses the short-lived session link and clears QR credentials from the address bar', () => {
    assert.ok(page.includes('attendance-self-checkin-form'));
    assert.ok(page.includes('attendance-self-session'));
    assert.ok(page.includes('attendance-self-code'));
    assert.ok(client.includes("params.get('session')"));
    assert.ok(client.includes("params.get('code')"));
    assert.ok(client.includes('window.history.replaceState'));
    assert.ok(client.includes("callRpc('attendance_self_checkin'"));
    assert.ok(client.includes("'already_checked_in'"));
});

test('service and group management surfaces roster, corrections, QR and personal history', () => {
    for (const id of [
        'attendance-schedule-form',
        'attendance-sessions-list',
        'attendance-session-detail',
        'attendance-roster-body',
        'attendance-issue-code-button',
        'attendance-qr-output',
        'attendance-history-heading',
        'attendance-my-history'
    ]) assert.ok(page.includes('id="' + id + '"'), 'missing UI element ' + id);
    assert.ok(page.includes('Corrections require a reason.'));
    assert.ok(page.includes('Church-scoped & private'));
    assert.ok(client.includes('attendance_mark_member'));
    assert.ok(page.includes('attendance-time-zone-confirmed'));
    assert.ok(page.includes('church-local date'));
    assert.ok(client.includes("new Intl.DateTimeFormat('en-US', { timeZone: churchTimeZone })"));
    assert.ok(client.includes("Confirm that the selected time zone, weekday, date and start time are the church’s local schedule"));
    assert.ok(client.includes("byId('attendance-time-zone-confirmed').checked = false"));
});

test('the existing visitor counter remains anonymous and does not pretend to be a visitor register', () => {
    assert.ok(page.includes('Visitors (anonymous count)'));
    assert.ok(page.includes('Record an anonymous total only.'));
    assert.ok(page.includes('Names and contact details'));
    assert.ok(client.includes("callRpc('attendance_set_visitor_count'"));
    for (const field of ['visitor_name', 'visitor_phone', 'visitor_email', 'visitor_address']) {
        assert.ok(!page.includes('id="' + field + '"'));
        assert.ok(!client.includes(field));
    }
    assert.ok(implementation.includes('does not provide individual visitor identities'));
    assert.ok(implementation.includes('consent-aware, church-scoped visitor register'));
});

test('event ticket admission remains separate from service and group attendance', () => {
    assert.ok(page.includes('Event ticket admission check-in remains a separate feature.'));
    assert.ok(page.includes('does not reuse event-ticket admission records.'));
    assert.ok(how.includes('Member QR check-in is separate from event ticket admission.'));
});

const visitorModel = read('docs/P1_VISITOR_DATA_MODEL.md');

test('visitor CRM model is consent-based, private and separate from existing pastoral/attendance data', () => {
    assert.ok(visitorModel.includes('private.church_visitors'));
    assert.ok(visitorModel.includes('private.church_visitor_visits'));
    assert.ok(visitorModel.includes('private.church_visitor_assignments'));
    assert.ok(visitorModel.includes('private.church_visitor_followup_log'));
    assert.ok(visitorModel.includes('private.church_visitor_audit_log'));
    assert.ok(visitorModel.includes('Only create an identifiable visitor profile after affirmative follow-up consent.'));
    assert.ok(visitorModel.includes('No public read access and no direct'));
    assert.ok(visitorModel.includes('Assigned-worker access remains a separate visitor-specific check.'));
    assert.ok(visitorModel.includes('must **not** be called alone to authorise access to visitor contact details'));
    assert.ok(visitorModel.includes("`profiles.role = 'church_admin'` (no `is_super_admin()` alternative)"));
    assert.ok(visitorModel.includes('This intentionally keeps platform governance separate from church visitor-contact administration.'));
    assert.ok(visitorModel.includes('Do not use the financial role/permission catalogue for non-financial visitor access.'));
    assert.ok(visitorModel.includes('The church must explicitly approve a retention period between 30 and 3,650 days before public intake can be enabled.'));
    assert.ok(visitorModel.includes('daily at **23:15 GMT / 02:15 Africa/Kampala**'));
    assert.ok(visitorModel.includes('36 hours'));
    assert.ok(visitorModel.includes('Do not create a visitor profile with a false/default consent value'));
    assert.ok(visitorModel.includes('They have **not** been applied or deployed to BelieversMeet-Staging'));
    assert.ok(visitorModel.includes('Production remains excluded.'));
});
