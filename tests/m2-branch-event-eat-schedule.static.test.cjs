'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const events = read('events.html');
const migration = read('supabase/migrations/20261231130000_m2_branch_event_eat_schedule.sql');

test('event host form captures a Kampala calendar date and separate start/end clock times', () => {
  assert.match(events, /type="date" id="event-date"/);
  assert.match(events, /type="time" id="event-start-time"/);
  assert.match(events, /type="time" id="event-end-time"/);
  assert.match(events, /Event Date \(EAT\)/);
  assert.match(events, /Start Time \(EAT\)/);
  assert.match(events, /End Time \(EAT\)/);
  assert.match(events, /Africa\/Kampala/);
});

test('event payload stores midnight EAT as a timestamp and stores clock times separately', () => {
  assert.match(events, /function toKampalaEventDateTimestamp\(value\)/);
  assert.match(events, /dateValue \+ 'T00:00:00\+03:00'/);
  assert.match(events, /event_date: toKampalaEventDateTimestamp\(eventDateInput\)/);
  assert.match(events, /event_start_time: document\.getElementById\('event-start-time'\)/);
  assert.match(events, /event_end_time: document\.getElementById\('event-end-time'\)/);
  assert.match(events, /startTime < endTime/);
  assert.doesNotMatch(events, /new Date\(eventDateInput\)/);
});

test('all new event creation and draft operations use schedule-aware secure RPCs', () => {
  assert.match(events, /rpc\('create_event_with_schedule_for_branch_secure'/);
  assert.match(events, /rpc\('create_event_with_schedule_secure'/);
  assert.match(events, /rpc\('save_event_draft_with_schedule_for_branch_secure'/);
  assert.match(events, /rpc\('save_event_draft_with_schedule_secure'/);
  assert.match(events, /rpc\('publish_event_draft_with_schedule_for_branch_secure'/);
  assert.match(events, /rpc\('publish_event_draft_with_schedule_secure'/);
  assert.match(events, /toKampalaDateInput\(payload\.event_date\)/);
  assert.match(events, /event-start-time/);
  assert.match(events, /event-end-time/);
});

test('member event feed, paid-event Finance workspace and passes use EAT schedule fields', () => {
  assert.match(events, /rpc\('get_visible_events_with_schedule'/);
  assert.match(events, /get_event_ticket_payment_events_with_schedule/);
  assert.match(events, /function formatEventDateTime\(eventRecord\)/);
  assert.match(events, /formatEventTimeRange/);
  assert.match(events, /timeZone: 'Africa\/Kampala'/);
  assert.match(events, /formatEventDateTime\(evt\)/);
  assert.match(events, /formatEventDateTime\(event\)/);
  assert.match(events, /getKampalaEventExpiry\(evt\.event_date\)/);
});

test('M2 branch schedule creation delegates to existing branch authorization and capacity RPC', () => {
  const fn = migration.slice(
    migration.indexOf('CREATE OR REPLACE FUNCTION public.create_event_with_schedule_for_branch_secure'),
    migration.indexOf('ALTER FUNCTION public.create_event_with_schedule_for_branch_secure')
  );
  assert.ok(fn.includes('SECURITY DEFINER'));
  assert.ok(fn.includes("SET search_path TO ''"));
  assert.ok(fn.includes('public.create_event_with_capacity_for_branch_secure('));
  assert.ok(fn.includes('p_church_id'));
  assert.ok(fn.includes('p_event_start_time'));
  assert.ok(fn.includes('p_event_end_time'));
  assert.ok(fn.includes('event_row.church_id IS NOT DISTINCT FROM p_church_id'));
  assert.match(fn, /p_event_end_time <= p_event_start_time/);
});

test('M2 branch draft schedule wrapper preserves the existing allowlisted draft RPC and branch scope', () => {
  const fn = migration.slice(
    migration.indexOf('CREATE OR REPLACE FUNCTION public.save_event_draft_with_schedule_for_branch_secure'),
    migration.indexOf('ALTER FUNCTION public.save_event_draft_with_schedule_for_branch_secure')
  );
  assert.ok(fn.includes('public.save_event_draft_with_capacity_for_branch_secure('));
  assert.ok(fn.includes('private.event_drafts'));
  assert.ok(fn.includes('draft.church_id IS NOT DISTINCT FROM p_church_id'));
  assert.ok(fn.includes('draft.church_id IS NOT DISTINCT FROM p_church_id'));
  assert.doesNotMatch(fn, /draft\.created_by = auth\.uid\(\)/);
  assert.ok(fn.includes("'event_start_time', v_start_time"));
  assert.ok(fn.includes("'event_end_time', v_end_time"));
});

test('M2 branch draft publish wrapper rechecks the selected branch before publishing schedule', () => {
  const fn = migration.slice(
    migration.indexOf('CREATE OR REPLACE FUNCTION public.publish_event_draft_with_schedule_for_branch_secure'),
    migration.indexOf('ALTER FUNCTION public.publish_event_draft_with_schedule_for_branch_secure')
  );
  assert.ok(fn.includes('FOR UPDATE'));
  assert.ok(fn.includes('An active, unblocked profile is required.'));
  assert.ok(fn.includes('public.can_create_event(p_church_id, NULL, v_actor_id, v_profile_id)'));
  assert.ok(fn.includes('ELSIF NOT public.is_super_admin()'));
  assert.ok(fn.includes('v_draft_church_id IS DISTINCT FROM p_church_id'));
  assert.ok(fn.includes('v_existing_created_by IS DISTINCT FROM v_actor_id'));
  assert.ok(fn.includes('public.publish_event_draft_with_capacity_for_branch_secure('));
  assert.ok(fn.includes('UPDATE public.events'));
  assert.ok(fn.includes('SET event_start_time = v_start_time'));
  assert.ok(fn.includes('event_end_time = v_end_time'));
});

test('schedule wrappers grant execute only to authenticated and revoke public API roles', () => {
  for (const fn of [
    'create_event_with_schedule_for_branch_secure',
    'save_event_draft_with_schedule_for_branch_secure',
    'publish_event_draft_with_schedule_for_branch_secure'
  ]) {
    const start = migration.indexOf('ALTER FUNCTION public.' + fn);
    const end = migration.indexOf('COMMENT ON FUNCTION public.' + fn, start);
    const section = migration.slice(start, end > start ? end : start + 1200);
    assert.ok(section.includes('OWNER TO postgres'));
    assert.ok(section.includes('REVOKE ALL'));
    assert.ok(section.includes('FROM PUBLIC, anon, service_role'));
    assert.ok(section.includes('GRANT EXECUTE'));
    assert.ok(section.includes('TO authenticated'));
  }
});

test('registration closes at Kampala next midnight without removing the valid paid-ticket exception', () => {
  const fn = migration.slice(
    migration.indexOf('CREATE OR REPLACE FUNCTION public.check_event_active_before_registration'),
    migration.indexOf('ALTER FUNCTION public.check_event_active_before_registration')
  );
  assert.ok(fn.includes('private.event_ticket_admission_end_at(target_event_date, NULL)'));
  for (const contract of [
    "ticket_order.payment_status = 'COMPLETED'",
    "ticket_order.ticket_status = 'ISSUED'",
    "transaction_row.status = 'COMPLETED'",
    "transaction_row.payment_type = 'event_ticket'",
    "ticket_order.created_at < event_deadline",
    "transaction_row.merchant_reference = ticket_order.merchant_reference",
    "transaction_row.amount = ticket_order.amount"
  ]) assert.ok(fn.includes(contract), 'missing preserved paid-ticket exception: ' + contract);
  assert.ok(fn.includes('Registration closed: This event has ended.'));
});

test('Events inline scripts remain syntactically valid after the EAT scheduling changes', () => {
  const scriptPattern = new RegExp(String.raw`<script\b([^>]*)>([\s\S]*?)<\/script>`, 'gi');
  const scripts = [...events.matchAll(scriptPattern)]
    .filter(match => match[2].trim() && !/\bsrc\s*=/.test(match[1])
      && !/\btype\s*=\s*["']application\/(?:ld\+json|json)["']/i.test(match[1]));
  assert.ok(scripts.length > 0);
  for (let i = 0; i < scripts.length; i++) {
    assert.doesNotThrow(
      () => new vm.Script(scripts[i][2], { filename: 'events-eat-inline-' + i + '.js' }),
      'Events inline script ' + i + ' must parse'
    );
  }
});
