const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261230150000_p33_network_intelligence_foundation.sql'),
  'utf8'
);
const activityMigration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261230160000_p33_event_programme_intelligence.sql'),
  'utf8'
);
const fixture = fs.readFileSync(
  path.join(root, 'tests/p3_3_network_intelligence.postgres.sql'),
  'utf8'
);
const uiPage = fs.readFileSync(path.join(root, 'organization-intelligence.html'), 'utf8');
const uiScript = fs.readFileSync(path.join(root, 'js/organization-intelligence.js'), 'utf8');
const navigation = fs.readFileSync(path.join(root, 'js/workspace-nav.js'), 'utf8');

function functionBody(name) {
  const start = migration.indexOf('CREATE OR REPLACE FUNCTION ' + name + '(');
  assert.notEqual(start, -1, 'expected function ' + name + ' to exist');
  const end = migration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'expected function body terminator for ' + name);
  return migration.slice(start, end + '$function$;'.length);
}

function activityFunctionBody(name) {
  const start = activityMigration.indexOf('CREATE OR REPLACE FUNCTION ' + name + '(');
  assert.notEqual(start, -1, 'expected activity function ' + name + ' to exist');
  const end = activityMigration.indexOf('$function$;', start);
  assert.notEqual(end, -1, 'expected activity function body terminator for ' + name);
  return activityMigration.slice(start, end + '$function$;'.length);
}

test('P3.3 preflight requires the existing M2, Groups and private Attendance objects', () => {
  assert.match(migration, /public\.church_organizations/);
  assert.match(migration, /public\.church_organization_branches/);
  assert.match(migration, /public\.organization_memberships/);
  assert.match(migration, /public\.branch_memberships/);
  assert.match(migration, /public\.organization_role_assignments/);
  assert.match(migration, /public\.groups/);
  assert.match(migration, /public\.group_members/);
  assert.match(migration, /private\.church_attendance_sessions/);
  assert.match(migration, /private\.church_attendance_records/);
  assert.match(migration, /M2\.4 account-eligibility snapshots/);
});

test('network intelligence is limited to active eligible Owner, Administrator and Auditor roles', () => {
  const body = functionBody('private.can_view_organization_intelligence');
  assert.match(body, /actor\.status = 'active'/);
  assert.match(body, /COALESCE\(actor\.is_blocked, false\) IS FALSE/);
  assert.match(body, /membership\.membership_status = 'active'/);
  assert.match(body, /membership\.profile_status_snapshot = 'active'/);
  assert.match(body, /membership\.profile_is_blocked_snapshot IS FALSE/);
  assert.match(body, /role_assignment\.role_code IN \('owner', 'administrator', 'auditor'\)/);
  assert.match(body, /role_assignment\.assignment_status = 'active'/);
  assert.doesNotMatch(body, /finance_viewer/);
});

test('eligible membership requires an approved branch and active, unblocked member snapshots', () => {
  const body = functionBody('private.organization_intelligence_eligible_branch_members');
  assert.match(body, /organization_branch\.branch_status = 'approved'/);
  assert.match(body, /church\.status = 'approved'/);
  assert.match(body, /branch_membership\.membership_status = 'active'/);
  assert.match(body, /branch_membership\.is_approved IS TRUE/);
  assert.match(body, /branch_membership\.profile_status_snapshot = 'active'/);
  assert.match(body, /organization_membership\.profile_status_snapshot = 'active'/);
  assert.match(body, /profile\.status = 'active'/);
  assert.match(body, /COALESCE\(profile\.is_blocked, false\) IS FALSE/);
  assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/);
});

test('private helper functions are not executable by browser or service roles', () => {
  assert.match(migration, /REVOKE ALL ON FUNCTION private\.can_view_organization_intelligence\(uuid\)[\s\S]*?FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(migration, /REVOKE ALL ON FUNCTION private\.organization_intelligence_eligible_branch_members\(uuid\)[\s\S]*?FROM PUBLIC, anon, authenticated, service_role/);
});

test('public analytics endpoints are SECURITY DEFINER and use an empty search path', () => {
  for (const name of [
    'public.list_my_organization_intelligence_options',
    'public.get_my_organization_intelligence'
  ]) {
    const body = functionBody(name);
    assert.match(body, /SECURITY DEFINER/);
    assert.match(body, /SET search_path = ''/);
    assert.match(body, /private\.can_view_organization_intelligence/);
  }
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.list_my_organization_intelligence_options\(\)[\s\S]*?TO authenticated/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_organization_intelligence\(uuid, integer\)[\s\S]*?TO authenticated/);
});

test('all small member cohorts are suppressed in summaries and monthly trends', () => {
  assert.match(migration, /v_minimum_cohort integer := 10/);
  assert.match(migration, /private\.organization_intelligence_cohort_band/);
  assert.match(migration, /REVOKE ALL ON FUNCTION private\.organization_intelligence_cohort_band\(bigint\)/);
  assert.match(migration, /\* 5;/);

  assert.match(migration, /v_active_member_count >= v_minimum_cohort/);
  assert.match(migration, /v_group_participant_count >= v_minimum_cohort/);
  assert.match(migration, /v_attendance_participant_count >= v_minimum_cohort/);
  assert.match(migration, /monthly_members\.member_count, 0\) >= v_minimum_cohort/);
  assert.match(migration, /monthly_attendance\.participant_count, 0\) >= v_minimum_cohort/);
  assert.match(migration, /v_group_count >= 3/);
  assert.match(migration, /'suppressed'/);
});

test('group participants count only people eligible in the same organization branch', () => {
  const body = functionBody('public.get_my_organization_intelligence');
  assert.match(body, /group_member\.status = 'approved'/);
  assert.match(body, /eligible_group_member\.church_id = ministry_group\.church_id/);
  assert.match(body, /eligible_group_member\.user_id = group_member\.user_id/);
  assert.match(body, /count\(DISTINCT eligible_group_member\.user_id\)/);
});

test('attendance metrics use closed sessions and return aggregate participation only', () => {
  const body = functionBody('public.get_my_organization_intelligence');
  assert.match(body, /attendance_session\.status = 'closed'/);
  assert.match(body, /attendance_record\.attendance_status IN \('present', 'late'\)/);
  assert.match(body, /attendance_record\.church_id = attendance_session\.church_id/);
  assert.match(body, /eligible_attendee\.user_id = attendance_record\.profile_id/);
  assert.doesNotMatch(body, /display_name|email|group_name|roster|profile_id',/i);
  assert.match(body, /'attendance_mark_share_percent'/);
});

test('aggregate payload does not include branch or member-level rows', () => {
  const body = functionBody('public.get_my_organization_intelligence');
  assert.match(body, /'approved_branches'/);
  assert.match(body, /'active_members'/);
  assert.match(body, /'groups'/);
  assert.match(body, /'group_participants'/);
  assert.match(body, /'attendance_participants_90d'/);
  assert.doesNotMatch(body, /'church_id'|'branch_name'|'user_id'|'member_name'|'email'/i);
  assert.doesNotMatch(body, /donation|journal|payment|pastoral|case_note/i);
});

test('P3.3 dashboard JavaScript parses and calls only the read-only analytics RPCs', () => {
  assert.doesNotThrow(() => new vm.Script(uiScript, { filename: 'organization-intelligence.js' }));
  assert.match(uiScript, /list_my_organization_intelligence_options/);
  assert.match(uiScript, /get_my_organization_intelligence/);
  assert.doesNotMatch(uiScript, /state\.client\.from\s*\(/);
});

test('P3.3 workspace uses the shared shell and exposes aggregate privacy notes', () => {
  assert.match(uiPage, /js\/workspace-nav\.js/);
  assert.match(uiPage, /js\/organization-intelligence\.js/);
  assert.match(uiPage, /cohorts below 10/i);
  assert.match(uiPage, /member names, emails/i);
  assert.match(uiPage, /id="intelligence-overview"/);
  assert.match(uiPage, /id="intelligence-membership-trend"/);
  assert.match(uiPage, /id="intelligence-attendance-trend"/);
});

test('shared navigation is gated by the dedicated server-backed options RPC', () => {
  assert.match(navigation, /list_my_organization_intelligence_options/);
  assert.match(navigation, /canAccessNetworkIntelligence/);
  assert.match(navigation, /organization-intelligence\.html/);
  assert.match(navigation, /canAccessNetworkIntelligence = false/);
});


test('P3.3-B preflight verifies the existing Event and Programme source schemas', () => {
  assert.match(activityMigration, /private\.can_view_organization_intelligence/);
  assert.match(activityMigration, /private\.organization_intelligence_eligible_branch_members/);
  assert.match(activityMigration, /private\.organization_intelligence_cohort_band/);
  for (const table of [
    'public\.events',
    'public\.event_registrations',
    'public\.event_ticket_orders',
    'public\.programmes',
    'public\.rsvps'
  ]) {
    assert.match(activityMigration, new RegExp(table));
  }
  assert.match(activityMigration, /event_ticket_order_id/);
  assert.match(activityMigration, /programme_date/);
  assert.match(activityMigration, /status/);
});

test('P3.3-B activity RPC enforces the same Owner, Administrator and Auditor authorization', () => {
  const body = activityFunctionBody('public.get_my_organization_activity_intelligence');
  assert.match(body, /SECURITY DEFINER/);
  assert.match(body, /SET search_path = ''/);
  assert.match(body, /auth\.uid\(\)/);
  assert.match(body, /private\.can_view_organization_intelligence\(p_organization_id\)/);
  assert.match(body, /p_months NOT BETWEEN 3 AND 12/);
  assert.match(activityMigration, /REVOKE ALL ON FUNCTION public\.get_my_organization_activity_intelligence\(uuid, integer\)[\s\S]*?FROM PUBLIC, anon, authenticated/);
  assert.match(activityMigration, /GRANT EXECUTE ON FUNCTION public\.get_my_organization_activity_intelligence\(uuid, integer\)[\s\S]*?TO authenticated/);
});

test('event registrants require an eligible exact-branch member and a confirmed free or issued paid registration', () => {
  const body = activityFunctionBody('public.get_my_organization_activity_intelligence');
  assert.match(body, /eligible_member\.church_id = event_row\.church_id/);
  assert.match(body, /eligible_member\.user_id = registration\.profile_id/);
  assert.match(body, /registration\.is_free IS TRUE/);
  assert.match(body, /ticket_order\.payment_status = 'COMPLETED'/);
  assert.match(body, /ticket_order\.ticket_status = 'ISSUED'/);
  assert.match(body, /ticket_order\.ticket_issued_at IS NOT NULL/);
  assert.match(body, /event_date >= v_now - interval '90 days'/);
  assert.match(body, /event_date < v_now \+ interval '90 days'/);
});

test('programme participation uses only attending RSVPs from eligible exact-branch members', () => {
  const body = activityFunctionBody('public.get_my_organization_activity_intelligence');
  assert.match(body, /rsvp\.status = 'attending'/);
  assert.match(body, /eligible_member\.church_id = ministry_programme\.church_id/);
  assert.match(body, /eligible_member\.user_id = rsvp\.user_id/);
  assert.match(body, /programme_date IS NULL/);
  assert.match(body, /programme_date >= v_now/);
  assert.match(body, /count\(DISTINCT rsvp\.user_id\)/);
});

test('P3.3-B suppresses small people cohorts and small activity counts', () => {
  assert.match(activityMigration, /v_minimum_cohort integer := 10/);
  assert.match(activityMigration, /v_minimum_activity_count integer := 3/);
  assert.match(activityMigration, /organization_intelligence_cohort_band/);
  assert.match(activityMigration, /events_past_90d_suppressed/);
  assert.match(activityMigration, /events_upcoming_90d_suppressed/);
  assert.match(activityMigration, /member_registrants_past_90d_suppressed/);
  assert.match(activityMigration, /programme_rsvp_participants_suppressed/);
  assert.match(activityMigration, /events_suppressed/);
  assert.match(activityMigration, /registrants_suppressed/);
});

test('P3.3-B response contains only aggregate event and programme fields', () => {
  const body = activityFunctionBody('public.get_my_organization_activity_intelligence');
  assert.match(body, /'events'/);
  assert.match(body, /'programmes'/);
  assert.match(body, /'event_trend'/);
  assert.match(body, /'programme_trend'/);
  assert.doesNotMatch(body, /'branch_name'|'church_id'|'event_id'|'programme_id'|'user_id'|'email'|'title'/i);
  assert.doesNotMatch(body, /'amount'|'currency'|'merchant_reference'|'transaction_id'/i);
});

test('P3.3 UI parses and calls both read-only analytics RPCs without direct table reads', () => {
  assert.doesNotThrow(() => new vm.Script(uiScript, { filename: 'organization-intelligence.js' }));
  assert.match(uiScript, /get_my_organization_intelligence/);
  assert.match(uiScript, /get_my_organization_activity_intelligence/);
  assert.match(uiScript, /renderActivityOverview/);
  assert.match(uiScript, /intelligence-event-trend/);
  assert.match(uiScript, /intelligence-programme-trend/);
  assert.doesNotMatch(uiScript, /state\.client\.from\s*\(/);
});

test('P3.3 event and programme panels explain confirmation and RSVP semantics', () => {
  assert.match(uiPage, /Events & Ministry Programmes/);
  assert.match(uiPage, /paid tickets that have been completed and issued/i);
  assert.match(uiPage, /attending.*RSVP/i);
  assert.match(uiPage, /id="intelligence-activity-overview"/);
  assert.match(uiPage, /id="intelligence-event-trend"/);
  assert.match(uiPage, /id="intelligence-event-registrant-trend"/);
  assert.match(uiPage, /id="intelligence-programme-trend"/);
});

test('P3.3-B runtime fixture covers confirmed ticket lifecycle, RSVP and small-network suppression', () => {
  assert.match(fixture, /P3\.3-B/);
  assert.match(fixture, /confirmed eligible registrants/);
  assert.match(fixture, /distinct attending RSVPs/);
  assert.match(fixture, /monthly event trend/);
  assert.match(fixture, /monthly programme trend/);
  assert.match(fixture, /small organization programme counts and RSVP cohorts are suppressed/);
  assert.match(fixture, /P3\.3-A\/B PostgreSQL 17/);
});

test('PostgreSQL fixture covers privacy, roles, aggregate metrics and small-network suppression', () => {
  assert.match(fixture, /Organization Auditor can read aggregates/);
  assert.match(fixture, /Finance Viewer does not receive organization network intelligence access/);
  assert.match(fixture, /branch_admin/);
  assert.match(fixture, /blocked owner receives no analytics options/);
  assert.match(fixture, /small organization metrics are suppressed/);
  assert.match(fixture, /aggregate output contains no person, group or branch identities/);
  assert.match(fixture, /monthly joiner trend returns cohorts of 10 or more/);
});


test('P3.3 leadership report centre supports only approved 3, 6, 9 and 12 month periods', () => {
  assert.match(uiPage, /id="intelligence-report-months"/);
  for (const period of [3, 6, 9, 12]) {
    assert.match(uiPage, new RegExp('<option value="' + period + '"'));
  }
  assert.match(uiScript, /reportMonths:\s*6/);
  assert.match(uiScript, /\[3,\s*6,\s*9,\s*12\]\.includes\(nextPeriod\)/);
  assert.equal((uiScript.match(/p_months:\s*state\.reportMonths/g) || []).length, 2);
});

test('P3.3 leadership report print action uses the loaded aggregate report only', () => {
  assert.match(uiPage, /id="intelligence-print"/);
  assert.match(uiPage, /id="intelligence-print-header"/);
  assert.match(uiPage, /id="intelligence-print-organization"/);
  assert.match(uiPage, /id="intelligence-print-period"/);
  assert.match(uiPage, /id="intelligence-print-generated"/);
  assert.match(uiScript, /!state\.report \|\| !state\.activity/);
  assert.match(uiScript, /window\.print\(\)/);
  assert.match(uiScript, /intelligence-print'\)\.disabled = false/);
  assert.match(uiScript, /intelligence-print'\)\.disabled = true/);
  assert.doesNotMatch(uiScript, /state\.client\.from\s*\(/);
});

test('P3.3 print stylesheet hides navigation and controls while retaining report cards', () => {
  assert.match(uiPage, /@media print/);
  assert.match(uiPage, /@page\s*\{\s*size:A4 portrait/);
  assert.match(uiPage, /#navbar,.no-print\{display:none!important\}/);
  assert.match(uiPage, /#intelligence-print-header\{display:block!important/);
  assert.match(uiPage, /break-inside:avoid/);
  assert.match(uiPage, /class="no-print mb-7/);
  assert.match(uiPage, /class="no-print mb-6/);
  assert.match(uiPage, /class="no-print">\\s*<label class="bm-intel-label" for="intelligence-organization"/);
});
