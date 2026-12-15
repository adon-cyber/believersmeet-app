const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replace(/\r\n/g, '\n');

const migration = read('supabase/migrations/20261215114500_volunteer_atomic_signup_capacity_and_shift_timing.sql');
const legacySecurityMigration = read('supabase/migrations/20261106190000_secure_volunteer_roster_access.sql');
const volunteerPage = read('volunteer.html');
const eventsPage = read('events.html');
const adminPage = read('admin.html');
const capabilityApi = read('api/pesapal-event-ticket-capabilities.js');
const volunteerCapabilityApi = read('api/volunteer-capabilities.js');

test('volunteer metadata adds ministry role and timezone-aware serving start', () => {
  assert.match(migration, /ADD COLUMN IF NOT EXISTS role text NOT NULL DEFAULT 'General Volunteer'/i);
  assert.match(migration, /ADD COLUMN IF NOT EXISTS starts_at timestamptz/i);
  assert.match(migration, /UPDATE public\.volunteer_roster[\s\S]*SET role = 'General Volunteer'[\s\S]*WHERE role IS NULL/i);
  assert.match(migration, /ALTER COLUMN role SET DEFAULT 'General Volunteer'[\s\S]*ALTER COLUMN role SET NOT NULL/i);
  assert.match(migration, /security_barrier = true, security_invoker = true/i);
  assert.match(migration, /SELECT[\s\S]*role,[\s\S]*starts_at[\s\S]*FROM public\.volunteer_roster/i);
  assert.match(migration, /GRANT SELECT \(role, starts_at, event_id\)[\s\S]*TO anon, authenticated/i);
  assert.match(migration, /GRANT INSERT \(role, starts_at, event_id\)[\s\S]*TO authenticated/i);
});

test('volunteer signup serializes capacity checks by locking the selected slot', () => {
  const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.sign_up_for_volunteer_slot');
  const end = migration.indexOf('$function$;', start);
  assert.ok(start >= 0 && end > start);
  const fn = migration.slice(start, end);
  assert.match(fn, /auth\.uid\(\)/);
  assert.match(fn, /p\.status = 'active'/);
  assert.match(fn, /COALESCE\(p\.is_blocked, false\) = false/);
  assert.match(fn, /FOR UPDATE/);
  assert.match(fn, /COUNT\(\*\)/);
  assert.match(fn, /v_signup_count >= v_capacity/);
  assert.match(fn, /VOLUNTEER_SLOT_FULL/);
  assert.match(fn, /public\.is_approved_public_church\(v_slot\.church_id\)/);
  assert.match(fn, /INSERT INTO public\.volunteer_signups/);
});

test('browser clients cannot bypass capacity with direct volunteer signup writes', () => {
  assert.match(migration, /REVOKE INSERT ON TABLE public\.volunteer_signups[\s\S]*FROM PUBLIC, anon, authenticated/i);
  assert.match(migration, /REVOKE INSERT \(\s*slot_id, user_id, full_name, user_email, slot_title, slot_name\s*\)\s*ON TABLE public\.volunteer_signups[\s\S]*FROM PUBLIC, anon, authenticated/i);
  assert.match(migration, /REVOKE DELETE ON TABLE public\.volunteer_signups[\s\S]*FROM PUBLIC, anon, authenticated/i);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.sign_up_for_volunteer_slot\(uuid\)[\s\S]*GRANT EXECUTE ON FUNCTION public\.sign_up_for_volunteer_slot\(uuid\)[\s\S]*TO authenticated/i);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.cancel_my_volunteer_signup\(uuid\)[\s\S]*GRANT EXECUTE ON FUNCTION public\.cancel_my_volunteer_signup\(uuid\)[\s\S]*TO authenticated/i);
});

test('volunteer member board uses atomic signup and cancellation RPCs', () => {
  assert.match(volunteerPage, /rpc\('sign_up_for_volunteer_slot'/);
  assert.match(volunteerPage, /rpc\('cancel_my_volunteer_signup'/);
  assert.doesNotMatch(volunteerPage, /from\('volunteer_signups'\)\s*\.insert/i);
  assert.doesNotMatch(volunteerPage, /from\('volunteer_signups'\)\s*\.delete/i);
  assert.match(volunteerPage, /BelieversMeetVolunteerTime\?\.formatSchedule\(slot\)/);
});

test('events volunteer board uses atomic signup and cancellation RPCs', () => {
  assert.match(eventsPage, /rpc\('sign_up_for_volunteer_slot'/);
  assert.match(eventsPage, /rpc\('cancel_my_volunteer_signup'/);
  assert.doesNotMatch(eventsPage, /from\('volunteer_signups'\)\s*\.insert/i);
  assert.doesNotMatch(eventsPage, /from\('volunteer_signups'\)\s*\.delete/i);
  assert.match(eventsPage, /BelieversMeetVolunteerTime\?\.formatSchedule\(slot\)/);
});

test('church admin creates and reviews role/time/capacity-aware serving slots', () => {
  assert.match(adminPage, /id="roster-role-input"/);
  assert.match(adminPage, /get_admin_volunteer_roster_v2/);
  assert.match(adminPage, /starts_at: startsAt\.toISOString\(\)/);
  assert.match(adminPage, /Places: \$\{signupCount\} \/ \$\{capacity\}/);
});

test('paid ticket UI follows the Preview server capability, not a stale hostname', () => {
  assert.match(capabilityApi, /VERCEL_ENV[\s\S]*preview/i);
  assert.match(capabilityApi, /EVENT_TICKET_CHECKOUT_ENABLED === 'true'/);
  assert.match(capabilityApi, /EVENT_TICKET_ACCOUNTING_READY === 'true'/);
  assert.match(eventsPage, /fetch\('\/api\/pesapal-event-ticket-capabilities'/);
  assert.doesNotMatch(eventsPage, /believersmeet-app-git-staging-adoniakasango-3522s-projects\.vercel\.app/);
});

test('volunteer feature stays compatible and read-only until the Preview migration is enabled', () => {
  assert.match(volunteerCapabilityApi, /VERCEL_ENV[\s\S]*preview/i);
  assert.match(volunteerCapabilityApi, /VOLUNTEER_ATOMIC_SIGNUP_ENABLED === 'true'/);
  assert.match(volunteerPage, /fetch\('\/api\/volunteer-capabilities'/);
  assert.match(volunteerPage, /const rosterColumns = volunteerAtomicSignupEnabled/);
  assert.match(volunteerPage, /if \(!volunteerAtomicSignupEnabled\)/);
  assert.match(eventsPage, /fetch\('\/api\/volunteer-capabilities'/);
  assert.match(eventsPage, /const rosterColumns = VOLUNTEER_ATOMIC_SIGNUP_ENABLED/);
  assert.match(eventsPage, /if \(!VOLUNTEER_ATOMIC_SIGNUP_ENABLED\)/);
  assert.match(adminPage, /volunteerAtomicSignupEnabled\s*\?\s*'get_admin_volunteer_roster_v2'\s*:\s*'get_admin_volunteer_roster'/);
  assert.match(adminPage, /if \(!\(await loadVolunteerAtomicCapability\(\)\)\)/);
});



test('legacy permissive volunteer policies are removed and event shifts remain church-scoped', () => {
  for (const policy of [
    '"Allow everyone to read volunteer_roster"',
    '"Allow admins to insert volunteer_roster"',
    '"Allow admins to update volunteer_roster"',
    '"Allow admins to delete volunteer_roster"',
    '"Allow users to sign up for open slots"',
    '"Allow users to sign up and manage their volunteer slots"',
    '"Allow everyone to read volunteer_signups"',
    '"Allow authenticated users to insert their own signup"',
    '"Allow users to delete their own signup or admins to delete any"'
  ]) {
    assert.ok(migration.includes('DROP POLICY IF EXISTS ' + policy), 'Expected cleanup for ' + policy);
  }

  const insertStart = migration.indexOf('CREATE POLICY volunteer_roster_manager_insert');
  const insertEnd = migration.indexOf(';', insertStart);
  const insertPolicy = migration.slice(insertStart, insertEnd);
  assert.match(insertPolicy, /public\.can_manage_church_content\(church_id\)/);
  assert.match(insertPolicy, /event_id IS NULL/);
  assert.match(insertPolicy, /COALESCE\(e\.church_id, e\.host_church_id\) = volunteer_roster\.church_id/);
  assert.match(insertPolicy, /public\.can_manage_event\(e\.id\)/);
});


test('base volunteer roster SELECT policies and count-only summaries enforce event visibility', () => {
  const anonStart = migration.indexOf('CREATE POLICY volunteer_roster_anon_active_select');
  const anonEnd = migration.indexOf(';', anonStart);
  const anonPolicy = migration.slice(anonStart, anonEnd);
  assert.match(anonPolicy, /event_id IS NULL OR public\.can_view_event\(event_id\)/);
  assert.match(anonPolicy, /FOR SELECT TO anon/);

  const authStart = migration.indexOf('CREATE POLICY volunteer_roster_authenticated_select');
  const authEnd = migration.indexOf(';', authStart);
  const authPolicy = migration.slice(authStart, authEnd);
  assert.match(authPolicy, /FOR SELECT TO authenticated/);
  assert.match(authPolicy, /event_id IS NULL OR public\.can_view_event\(event_id\)/);
  assert.match(authPolicy, /OR public\.can_manage_church_content\(church_id\)/);

  const summaryStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.get_volunteer_slot_summaries');
  const summaryEnd = migration.indexOf('$function$;', summaryStart);
  assert.ok(summaryStart >= 0 && summaryEnd > summaryStart);
  const summaryFn = migration.slice(summaryStart, summaryEnd);
  assert.match(summaryFn, /r\.event_id IS NULL OR public\.can_view_event\(r\.event_id\)/);
});

test('event volunteer slots are visible only through an event the member can access', () => {
  assert.match(migration, /event_id\s+FROM public\.volunteer_roster\s+WHERE event_id IS NULL OR public\.can_view_event\(event_id\)/i);
  assert.match(migration, /GRANT SELECT \(role, starts_at, event_id\)[\s\S]*TO anon, authenticated/i);
  const signupStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.sign_up_for_volunteer_slot');
  const signupEnd = migration.indexOf('$function$;', signupStart);
  const signupFn = migration.slice(signupStart, signupEnd);
  assert.match(signupFn, /v_slot\.event_id IS NOT NULL[\s\S]*NOT public\.can_view_event\(v_slot\.event_id\)/i);
  assert.match(eventsPage, /from\('events'\)[\s\S]*select\('id'\)/);
  assert.match(eventsPage, /\.in\('event_id', visibleEventIds\)/);
  assert.match(eventsPage, /slotsById\.set\(slot\.id, slot\)/);
});

test('volunteer page has no public debug fetch helper or non-functional test button', () => {
  assert.doesNotMatch(volunteerPage, /window\.forceLoadVolunteerSlots/);
  assert.doesNotMatch(volunteerPage, /Test Button/);
});


test('serving time inputs use the church IANA timezone and optional event link', () => {
  assert.match(adminPage, /rpc\(\s*'get_church_timezone'/);
  assert.match(adminPage, /rpc\(\s*'set_church_timezone'/);
  assert.match(adminPage, /parseChurchLocalDateTime\(slotDateTime, activeChurchTimezone\)/);
  assert.match(adminPage, /candidates\.length === 0/);
  assert.match(adminPage, /candidates\.length > 1/);
  assert.match(adminPage, /id="slot-event-select"/);
  assert.match(adminPage, /payload\.event_id = selectedEventId/);
  assert.match(adminPage, /rpc\('get_managed_events'/);
});


test('active accounts with a nullable legacy block flag are treated consistently in volunteer summaries', () => {
  const summaryStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.get_volunteer_slot_summaries');
  const summaryEnd = migration.indexOf('$function$;', summaryStart);
  assert.ok(summaryStart >= 0 && summaryEnd > summaryStart);
  const summaryFn = migration.slice(summaryStart, summaryEnd);
  assert.match(summaryFn, /COALESCE\\(p\\.is_blocked, false\\) = false/);
  const signupStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.sign_up_for_volunteer_slot');
  const signupEnd = migration.indexOf('$function$;', signupStart);
  const signupFn = migration.slice(signupStart, signupEnd);
  assert.match(signupFn, /COALESCE\\(p\\.is_blocked, false\\) = false/);
});

test('Church Admins retain only the scoped volunteer-slot delete permission after policy cleanup', () => {
  assert.match(
    legacySecurityMigration,
    /CREATE POLICY volunteer_roster_manager_delete[\\s\\S]*FOR DELETE TO authenticated[\\s\\S]*USING[\\s\\S]*church_id IS NOT NULL[\\s\\S]*public\\.can_manage_church_content\\(church_id\\)/i
  );
  assert.doesNotMatch(migration, /DROP POLICY IF EXISTS volunteer_roster_manager_delete/i);
  assert.match(adminPage, /from\\('volunteer_roster'\\)[\\s\\S]*\\.delete\\(\\)/);
});
