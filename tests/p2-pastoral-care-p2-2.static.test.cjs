'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const migration = read('supabase/migrations/20261226073500_pastoral_care_p2_2_appointments_reminders_notes.sql');

function functionBody(functionName) {
    const match = migration.match(new RegExp(
        'CREATE OR REPLACE FUNCTION public\\.' + functionName +
        '[\\s\\S]*?\\$function\\$([\\s\\S]*?)\\$function\\$;',
        'i'
    ));
    assert.ok(match, 'missing P2.2 function: ' + functionName);
    return match[1];
}

test('P2.2 creates isolated appointment, follow-up note, reminder and metadata audit stores', () => {
    for (const table of [
        'pastoral_care_appointments',
        'pastoral_care_follow_up_notes',
        'pastoral_care_appointment_reminders',
        'pastoral_care_workflow_events'
    ]) {
        assert.ok(migration.includes('CREATE TABLE IF NOT EXISTS public.' + table));
        assert.ok(migration.includes('ALTER TABLE public.' + table + ' ENABLE ROW LEVEL SECURITY'));
    }
    assert.ok(migration.includes('REVOKE ALL ON TABLE'));
    assert.ok(migration.includes('FROM PUBLIC, anon, authenticated, service_role'));
    assert.ok(migration.includes('REFERENCES public.pastoral_care_requests(id) ON DELETE CASCADE'));
    assert.ok(migration.includes('REFERENCES public.pastoral_care_appointments(id) ON DELETE CASCADE'));
    assert.ok(migration.includes('CREATE UNIQUE INDEX IF NOT EXISTS pastoral_care_appointments_one_active_request_idx'));
});

test('only a currently assigned active Pastor may propose appointments and prevent overlapping bookings', () => {
    const schedule = functionBody('schedule_my_pastoral_care_appointment');
    assert.ok(schedule.includes('public.can_view_assigned_pastoral_care_request(p_request_id)'));
    assert.ok(schedule.includes('public.pastoral_care_assignments AS assignment'));
    assert.ok(schedule.includes('assignment.recipient_profile_id = v_actor_id'));
    assert.ok(schedule.includes("assignment.assignment_status IN ('assigned', 'contacted')"));
    assert.ok(schedule.includes("p.role = 'pastor'"));
    assert.ok(schedule.includes("p.status = 'active'"));
    assert.ok(schedule.includes('COALESCE(p.is_blocked, false) IS FALSE'));
    assert.ok(schedule.includes('pg_advisory_xact_lock'));
    assert.ok(schedule.includes('tstzrange'));
    assert.ok(schedule.includes("p_starts_at < v_now + interval '10 minutes'"));
    assert.ok(schedule.includes('pg_timezone_names'));
});

test('members can confirm or decline only their own proposed appointments', () => {
    const respond = functionBody('respond_to_my_pastoral_care_appointment');
    assert.ok(respond.includes('member.id = v_actor_id'));
    assert.ok(respond.includes('r.requester_profile_id = v_actor_id'));
    assert.ok(respond.includes("member.role = 'member'"));
    assert.ok(respond.includes("a.status = 'proposed'"));
    assert.ok(respond.includes("p_response NOT IN ('confirm', 'decline')"));
    assert.ok(respond.includes('v_starts_at <= pg_catalog.clock_timestamp()'));
    assert.ok(respond.includes('FOR UPDATE OF a, r'));
});

test('only the current assigned Pastor may complete, cancel or mark an appointment no-show', () => {
    const update = functionBody('update_my_pastoral_care_appointment_status');
    assert.match(update, /assignment\.recipient_profile_id = v_actor_id/);
    assert.match(update, /pastor\.role = 'pastor'/);
    assert.match(update, /assignment\.assignment_status IN \('assigned', 'contacted'\)/);
    assert.match(update, /p_new_status NOT IN \('completed', 'cancelled', 'no_show'\)/);
    assert.match(update, /v_status IS DISTINCT FROM 'confirmed'/);
    assert.match(update, /interval '15 minutes'/);
});

test('follow-up notes have an assigned-Pastor-only read/write boundary and no edit or delete RPC', () => {
    const add = functionBody('add_my_pastoral_care_follow_up_note');
    const get = functionBody('get_my_pastoral_care_follow_up_notes');
    for (const body of [add, get]) {
        assert.match(body, /public\.pastoral_care_assignments/);
        assert.match(body, /assignment\.recipient_profile_id = v_actor_id/);
        assert.match(body, /assignment\.assignment_status IN \('assigned', 'contacted'\)/);
        assert.match(body, /pastor\.role = 'pastor'/);
        assert.match(body, /pastor\.status = 'active'/);
        assert.match(body, /COALESCE\(pastor\.is_blocked, false\) IS FALSE/);
    }
    assert.match(add, /p_note_type NOT IN \('contact_attempt', 'visit_outcome', 'next_step'\)/);
    assert.match(add, /length\(pg_catalog\.btrim\(p_note_text\)\) NOT BETWEEN 10 AND 2000/);
    assert.doesNotMatch(migration, /CREATE OR REPLACE FUNCTION public\.(update|delete)_my_pastoral_care_follow_up_note/i);
    assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION public\.(add_my_pastoral_care_follow_up_note|get_my_pastoral_care_follow_up_notes)[^;]* TO (anon|service_role)/i);
});

test('appointment reminders send generic text only to active requester and currently assigned Pastor', () => {
    const worker = functionBody('run_pastoral_care_appointment_reminder_job');
    assert.match(worker, /appointment\.status = 'confirmed'/);
    assert.match(worker, /request_row\.status IN \('assigned', 'contacted'\)/);
    assert.match(worker, /recipient\.status = 'active'/);
    assert.match(worker, /recipient\.church_id = appointment\.church_id/);
    assert.match(worker, /assignment\.recipient_profile_id = appointment\.pastor_profile_id/);
    assert.match(worker, /assignment\.assignment_status IN \('assigned', 'contacted'\)/);
    assert.match(worker, /'You have a Pastoral Care appointment coming up\. Sign in to review the time and details\.'/);
    assert.doesNotMatch(worker, /category|note_text|requester_name|contact_detail|phone|email|medical|safeguard/i);
    assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.pastoral_care_appointment_reminders/);
    assert.match(migration, /UNIQUE \(appointment_id, recipient_profile_id, reminder_minutes\)/);
});

test('reminders skip short-notice 24-hour offsets, inactive recipients and stale assignments', () => {
    assert.match(migration, /reminders\.offset_minutes = 1440[\s\S]*p_starts_at <= v_now \+ interval '24 hours' THEN 'skipped'/);
    assert.match(migration, /reminders\.offset_minutes = 60[\s\S]*p_starts_at <= v_now \+ interval '60 minutes' THEN 'skipped'/);
    assert.match(migration, /appointment\.starts_at <= pg_catalog\.clock_timestamp\(\) \+ interval '2 hours'/);
    assert.match(migration, /NOT EXISTS \([\s\S]*recipient\.status = 'active'[\s\S]*recipient\.role = 'pastor'/);
    assert.match(migration, /status = 'skipped'/);
});

test('appointments are cancelled when a parent request or Pastor assignment closes', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.cancel_pastoral_care_appointments_on_assignment_close/);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.cancel_pastoral_care_appointments_on_request_close/);
    assert.match(migration, /appointment\.request_id = NEW\.request_id[\s\S]*appointment\.status IN \('proposed', 'confirmed'\)/);
    assert.match(migration, /appointment\.request_id = NEW\.id[\s\S]*appointment\.status IN \('proposed', 'confirmed'\)/);
});

test('P2.2 reminder worker is database-owner-only and scheduled every fifteen minutes', () => {
    assert.match(migration, /ALTER FUNCTION public\.run_pastoral_care_appointment_reminder_job\(\) OWNER TO postgres/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.run_pastoral_care_appointment_reminder_job\(\) FROM PUBLIC, anon, authenticated, service_role/);
    assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION public\.run_pastoral_care_appointment_reminder_job/);
    assert.match(migration, /cron\.schedule\([\s\S]*believersmeet-pastoral-care-appointment-reminders[\s\S]*'\*\/15 \* \* \* \*'/);
    assert.match(migration, /public\.run_pastoral_care_appointment_reminder_job\(\)/);
});

test('metadata audit stores event types and identifiers but never note bodies', () => {
    const noteAudit = functionBody('audit_pastoral_care_follow_up_note');
    assert.match(noteAudit, /event_type/);
    assert.match(noteAudit, /NEW\.request_id/);
    assert.match(noteAudit, /'note_added'/);
    assert.doesNotMatch(noteAudit, /note_text|NEW\.note_text/);
});


test('Pastor appointment entry uses a clear local-time minimum and server-compatible durations', () => {
    const page = read('pastoral-care.html');
    const ui = read('js/pastoral-care.js');
    const css = read('css/pastoral-care.css');

    assert.match(page, /css\/pastoral-care\.css\?v=20261227-p2-2-care-forms-v1/);
    assert.match(ui, /function getDeviceTimeZone\(\)/);
    assert.match(ui, /function toDateTimeLocalValue\(value\)/);
    assert.match(ui, /Date\.now\(\) \+ 11 \* 60 \* 1000/);
    assert.match(ui, /Choose an appointment time at least 10 minutes from now/);
    assert.match(ui, /p_starts_at: start\.toISOString\(\)/);
    assert.match(ui, /<option value="15">15 minutes<\/option>/);
    assert.match(ui, /<option value="180">3 hours<\/option>/);
    assert.match(ui, /p_duration_minutes: duration/);
    assert.match(ui, /Your device time zone \(' \+ escapeHtml\(getDeviceTimeZone\(\)\)/);
    assert.match(css, /\.bm-care-control:focus-visible/);
});

test('restricted follow-up note entry explains limits and keeps a live local character count', () => {
    const ui = read('js/pastoral-care.js');
    const css = read('css/pastoral-care.css');

    assert.match(ui, /aria-describedby="care-note-help-/);
    assert.match(ui, /maxlength="2000" minlength="10"/);
    assert.match(ui, /data-care-note-count aria-live="polite"/);
    assert.match(ui, /function updateNoteCharacterCount\(form\)/);
    assert.match(ui, /count\.toLocaleString\(\) \+ ' \/ 2,000 characters'/);
    assert.match(ui, /noteText\\.length > 2000/);
    assert.match(ui, /Do not record counselling narratives, diagnoses, medical information, child matters, safeguarding disclosures or emergency details/);
    assert.match(css, /\.bm-care-note-count--near-limit/);
});

test('Pastoral Care scoped styles provide responsive, reduced-motion and invalid-field states', () => {
    const css = read('css/pastoral-care.css');
    assert.match(css, /\.bm-care-form\s*\{/);
    assert.match(css, /\.bm-care-control\[aria-invalid="true"\]/);
    assert.match(css, /@media \(max-width: 640px\)/);
    assert.match(css, /@media \(prefers-reduced-motion: reduce\)/);
    assert.match(css, /\.dark \.bm-care-form/);
});
