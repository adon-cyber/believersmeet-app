'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const migration = read('supabase/migrations/20261213190000_church_service_and_group_attendance.sql');
const page = read('attendance.html');
const client = read('js/attendance.js');
const nav = read('js/workspace-nav.js');

test('attendance data is private and never reuses event admission tables', () => {
    for (const table of [
        'private.church_attendance_schedules',
        'private.church_attendance_sessions',
        'private.church_attendance_records',
        'private.church_attendance_audit_log'
    ]) {
        assert.ok(migration.includes('CREATE TABLE IF NOT EXISTS ' + table), 'missing ' + table);
    }
    assert.equal((migration.match(/ENABLE ROW LEVEL SECURITY/g) || []).length, 4);
    assert.ok(migration.includes('REVOKE ALL ON TABLE private.church_attendance_records FROM PUBLIC,anon,authenticated,service_role'));
    assert.ok(!migration.includes('event_ticket_orders'));
    assert.ok(!migration.includes('event_attendees'));
    assert.ok(!migration.includes('event_ticket_check_in'));
});

test('recurring schedule generation respects weekday, interval, timezone and church/group scope', () => {
    assert.ok(migration.includes('time_zone text NOT NULL'));
    assert.ok(migration.includes('day_of_week smallint NOT NULL'));
    assert.ok(migration.includes('recurrence_interval_weeks smallint NOT NULL'));
    assert.ok(migration.includes('pg_catalog.pg_timezone_names'));
    assert.ok(migration.includes('private.generate_attendance_sessions'));
    assert.ok(migration.includes('ON CONFLICT (schedule_id,starts_at) WHERE schedule_id IS NOT NULL DO NOTHING'));
    assert.ok(migration.includes('session_type IN (\'church_service\',\'small_group\')'));
    assert.ok(migration.includes('churches(id) ON DELETE CASCADE'));
    assert.ok(migration.includes('groups(id) ON DELETE CASCADE'));
});

test('manager access is enforced on the server for church admins, pastors and assigned group leaders', () => {
    assert.ok(migration.includes('private.can_manage_attendance'));
    assert.ok(migration.includes('public.can_manage_church_content(p_church_id)'));
    assert.ok(migration.includes("v_actor_role='pastor'"));
    assert.ok(migration.includes('g.leader_user_id=v_actor_id'));
    assert.ok(migration.includes('g.group_admin_user_id=v_actor_id'));
    assert.ok(migration.includes('g.created_by=v_actor_id'));
    assert.ok(migration.includes("p.status='active'"));
    assert.ok(migration.includes('COALESCE(p.is_blocked,false)=false'));
    assert.ok(migration.includes('private.church_has_subscription_entitlement'));
});

test('attendance roster is church/group scoped and manual corrections are audited', () => {
    assert.ok(migration.includes('public.attendance_get_session_roster'));
    assert.ok(migration.includes('public.attendance_mark_member'));
    assert.ok(migration.includes('private.attendance_profile_in_session'));
    assert.ok(migration.includes('CONSTRAINT church_attendance_records_session_profile_uidx UNIQUE(session_id,profile_id)'));
    assert.ok(migration.includes("CASE WHEN v_previous IS NULL THEN 'attendance_marked' ELSE 'attendance_corrected' END"));
    assert.ok(migration.includes('Provide an 8 to 500 character reason when correcting a saved attendance record.'));
    assert.ok(migration.includes('attendance_audit_log'));
});

test('visitor attendance is an anonymous aggregate and requires a recorded reason', () => {
    assert.ok(migration.includes('visitor_count integer NOT NULL DEFAULT 0'));
    assert.ok(migration.includes('public.attendance_set_visitor_count'));
    assert.ok(migration.includes('visitor_count_changed'));
    assert.ok(migration.includes('Enter a visitor count from 0 to 10,000 and an 8 to 500 character reason.'));
    assert.ok(!migration.includes('visitor_name'));
    assert.ok(!migration.includes('visitor_phone'));
    assert.ok(!migration.includes('visitor_email'));
});

test('QR self-check-in uses a hashed short-lived token and prevents duplicate member attendance', () => {
    assert.ok(migration.includes('public.attendance_issue_checkin_code'));
    assert.ok(migration.includes('public.attendance_self_checkin'));
    assert.ok(migration.includes('extensions.gen_random_bytes(12)'));
    assert.ok(migration.includes('extensions.digest(v_code,\'sha256\')'));
    assert.ok(migration.includes('checkin_code_expires_at<=pg_catalog.clock_timestamp()'));
    assert.ok(migration.includes('ON CONFLICT(session_id,profile_id) DO NOTHING'));
    assert.ok(migration.includes("'already_checked_in'"));
});

test('only authenticated callers can execute the attendance RPCs', () => {
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION public.attendance_self_checkin(uuid,text) FROM PUBLIC,anon,authenticated,service_role'));
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION public.attendance_self_checkin(uuid,text) TO authenticated'));
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION public.attendance_mark_member(uuid,uuid,text,text) TO authenticated'));
});

test('attendance UI uses the protected RPCs and provides member history', () => {
    assert.ok(page.includes('js/attendance.js'));
    assert.ok(page.includes('attendance-self-checkin-form'));
    assert.ok(page.includes('attendance-schedule-form'));
    assert.ok(page.includes('attendance-roster-body'));
    assert.ok(page.includes('attendance-qr-output'));
    assert.ok(page.includes('qrcode.min.js'));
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
    ]) assert.ok(client.includes("'" + rpc + "'"), 'client must call ' + rpc);
    assert.ok(client.includes('history.replaceState'));
});

test('attendance is discoverable from authenticated ministry navigation', () => {
    assert.ok(nav.includes("href: 'attendance.html'"));
    assert.ok(nav.includes("label: 'Attendance & Check-In'"));
    assert.ok(nav.includes("icon: 'fa-clipboard-check'"));
});


test('How It Works describes the current recurring attendance and member check-in flow', () => {
    const how = read('system-flow.html');
    assert.ok(how.includes('Service and small-group attendance'));
    assert.ok(how.includes('recurring services and small-group meetings'));
    assert.ok(how.includes('session QR link during the check-in window'));
    assert.ok(how.includes('Visitor totals are recorded anonymously'));
    assert.ok(how.includes('event ticket admission remains separate'));
    assert.ok(how.includes('href="attendance.html"'));
});
