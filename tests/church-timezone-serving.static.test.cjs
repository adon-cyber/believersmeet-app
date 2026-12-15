const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replace(/\r\n/g, '\n');

const migration = read('supabase/migrations/20261215153000_church_timezone_for_serving_schedule.sql');
const adminPage = read('admin.html');
const volunteerPage = read('volunteer.html');
const eventsPage = read('events.html');
const timezoneHelper = read('js/volunteer-timezone.js');

test('church timezone migration adds an IANA timezone and backfills Accounting timezone choices', () => {
    assert.match(migration, /ADD COLUMN IF NOT EXISTS timezone_name text/i);
    assert.match(migration, /UPDATE public\.churches AS c[\s\S]*FROM public\.accounting_settings AS s/i);
    assert.match(migration, /pg_catalog\.pg_timezone_names/);
    assert.match(migration, /WHERE s\.church_id = c\.id/);
});

test('church timezone writes are authorized, IANA-validated and audited', () => {
    assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.church_timezone_audit/);
    assert.match(migration, /ALTER TABLE public\.church_timezone_audit ENABLE ROW LEVEL SECURITY/);
    assert.match(migration, /REVOKE ALL ON TABLE public\.church_timezone_audit[\s\S]*FROM PUBLIC, anon, authenticated, service_role/i);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.get_church_timezone/);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.set_church_timezone/);
    assert.match(migration, /public\.can_manage_church_content\(p_church_id\)/);
    assert.match(migration, /INSERT INTO public\.church_timezone_audit/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.set_church_timezone\(uuid, text\)[\s\S]*TO authenticated/);
    assert.match(migration, /SECURITY DEFINER/);
    assert.match(migration, /SET search_path TO ''/);
});

test('volunteer schedule UI saves and reads the selected church timezone', () => {
    assert.match(adminPage, /id="church-timezone-name"/);
    assert.match(adminPage, /rpc\(\s*'get_church_timezone'/);
    assert.match(adminPage, /rpc\(\s*'set_church_timezone'/);
    assert.match(adminPage, /activeChurchTimezone/);
    assert.match(adminPage, /pg_timezone_names/);
    assert.match(adminPage, /role="status"/);
});

test('datetime-local conversion uses the church timezone and rejects DST gaps/overlaps', () => {
    assert.match(adminPage, /function parseChurchLocalDateTime\(value, timeZone\)/);
    assert.match(adminPage, /timeZone,[\s\S]*hourCycle: 'h23'/);
    assert.match(adminPage, /if \(candidates\.length === 0\)/);
    assert.match(adminPage, /if \(candidates\.length > 1\)/);
    assert.match(adminPage, /does not exist in /);
    assert.match(adminPage, /occurs twice in /);
    assert.match(adminPage, /parseChurchLocalDateTime\(slotDateTime, activeChurchTimezone\)/);
});

test('serving slot can be a general church slot or attached to a managed event', () => {
    assert.match(adminPage, /id="slot-event-select"/);
    assert.match(adminPage, /rpc\('get_managed_events'/);
    assert.match(adminPage, /payload\.event_id = selectedEventId/);
    assert.match(adminPage, /Save the church IANA timezone before creating a timed serving slot/);
});


test('member volunteer boards receive church timezone only through approved security-invoker views', () => {
    assert.ok(migration.includes('CREATE OR REPLACE VIEW public.church_directory'));
    assert.ok(migration.includes('WITH (security_barrier = true, security_invoker = true)'));
    assert.ok(migration.includes('GRANT SELECT (timezone_name)'));
    assert.ok(migration.includes("FROM public.churches\nWHERE status = 'approved';"));
    assert.ok(migration.includes('CREATE OR REPLACE VIEW public.church_volunteer_roster'));
    assert.ok(migration.includes('LEFT JOIN public.church_directory AS cd\n    ON cd.id = r.church_id'));
    assert.ok(migration.includes('cd.timezone_name'));
    assert.ok(volunteerPage.includes('BelieversMeetVolunteerTime?.formatSchedule(slot)'));
    assert.ok(eventsPage.includes('BelieversMeetVolunteerTime?.formatSchedule(slot)'));
    assert.ok(volunteerPage.includes('starts_at, church_id, max_capacity, is_active, timezone_name'));
    assert.ok(eventsPage.includes('starts_at, role, church_id, event_id, timezone_name'));
    assert.ok(adminPage.includes('timezone_name: activeChurchTimezone'));
    assert.ok(volunteerPage.includes('js/volunteer-timezone.js'));
    assert.ok(eventsPage.includes('js/volunteer-timezone.js'));
    assert.ok(adminPage.includes('js/volunteer-timezone.js'));
});

test('volunteer shift time is formatted in the church timezone, not the viewer timezone', () => {
    const sandbox = { window: {}, Intl, Date };
    vm.runInNewContext(timezoneHelper, sandbox, { filename: 'js/volunteer-timezone.js' });
    const formatter = sandbox.window.BelieversMeetVolunteerTime;
    assert.ok(formatter && typeof formatter.formatSchedule === 'function');

    const startsAt = '2026-12-22T13:00:00.000Z';
    const kampala = formatter.formatSchedule({
        starts_at: startsAt,
        event_date: '2026-12-22',
        timezone_name: 'Africa/Kampala'
    });
    const expectedKampalaTime = new Intl.DateTimeFormat(undefined, {
        hour: '2-digit',
        minute: '2-digit',
        timeZone: 'Africa/Kampala'
    }).format(new Date(startsAt));
    assert.equal(kampala.timeLabel, expectedKampalaTime);
    assert.ok(kampala.timezoneLabel.includes('Africa/Kampala'));

    const london = formatter.formatSchedule({
        starts_at: startsAt,
        event_date: '2026-12-22',
        timezone_name: 'Europe/London'
    });
    const expectedLondonTime = new Intl.DateTimeFormat(undefined, {
        hour: '2-digit',
        minute: '2-digit',
        timeZone: 'Europe/London'
    }).format(new Date(startsAt));
    assert.equal(london.timeLabel, expectedLondonTime);
    assert.notEqual(kampala.timeLabel, london.timeLabel);

    const missingTimezone = formatter.formatSchedule({
        starts_at: startsAt,
        event_date: '2026-12-22'
    });
    assert.equal(missingTimezone.timeLabel, 'Church timezone not configured');
});
