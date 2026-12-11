const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Leadership request history is append-only and unavailable for direct browser table access', () => {
    const migration = read('supabase/migrations/20261211150000_leadership_inbox_approval_archive.sql');
    assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.church_request_action_history/);
    assert.match(migration, /ENABLE ROW LEVEL SECURITY/);
    assert.match(migration, /REVOKE ALL ON TABLE public\.church_request_action_history[\s\S]*FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(migration, /assignment_id, occurred_at, id/);
    assert.match(migration, /Do not store prayer text, counseling details, requester contact data/);
    assert.doesNotMatch(migration, /GRANT (SELECT|INSERT|UPDATE|DELETE|ALL) ON TABLE public\.church_request_action_history/);
});

test('Assignment and source-status triggers retain routing, contact, archive and approval outcomes', () => {
    const migration = read('supabase/migrations/20261211150000_leadership_inbox_approval_archive.sql');
    for (const action of [
        'assigned', 'marked_contacted', 'assignment_archived', 'assignment_removed',
        'approved', 'declined', 'request_status_changed'
    ]) assert.ok(migration.includes("'" + action + "'"), 'missing action type: ' + action);
    assert.match(migration, /AFTER INSERT ON public\.church_request_assignments/);
    assert.match(migration, /AFTER UPDATE OF assignment_status ON public\.church_request_assignments/);
    assert.match(migration, /AFTER DELETE ON public\.church_request_assignments/);
    assert.match(migration, /AFTER UPDATE OF status ON public\.conversion_requests/);
    assert.match(migration, /AFTER UPDATE OF status ON public\.prayer_requests/);
    assert.match(migration, /AFTER UPDATE OF status ON public\.counseling_appointments/);
    assert.match(migration, /WHEN 'approved' THEN 'approved'/);
    assert.match(migration, /WHEN 'declined' THEN 'declined'/);
    assert.match(migration, /SET assignment_status = 'closed'/);
});

test('Existing completed assignments are backfilled without inventing historic decision dates', () => {
    const migration = read('supabase/migrations/20261211150000_leadership_inbox_approval_archive.sql');
    assert.match(migration, /legacy_state_imported/);
    assert.match(migration, /decision_timestamp_available', false/);
    assert.match(migration, /original_assigned_at/);
    assert.match(migration, /WHERE NOT EXISTS[\s\S]*church_request_action_history/);
});

test('Closed assignments remain readable by their original eligible leader but cannot be changed again', () => {
    const migration = read('supabase/migrations/20261211150000_leadership_inbox_approval_archive.sql');
    assert.match(migration, /assignment_status IN \('assigned', 'contacted', 'closed'\)/);
    assert.match(migration, /v_assignment\.assignment_status NOT IN \('assigned', 'contacted'\)/);
    assert.match(migration, /already archived or unavailable/);
});

test('Leadership Inbox RPC supports Open, Archived and All with stable pagination and activity history', () => {
    const migration = read('supabase/migrations/20261211150000_leadership_inbox_approval_archive.sql');
    assert.match(migration, /p_limit integer DEFAULT 50/);
    assert.match(migration, /p_offset integer DEFAULT 0/);
    assert.match(migration, /p_archive_filter text DEFAULT 'all'/);
    assert.match(migration, /v_filter NOT IN \('all', 'open', 'archived'\)/);
    assert.match(migration, /assignment_status = 'closed'/);
    assert.match(migration, /'action_history', h\.action_type/);
    assert.match(migration, /LIMIT v_limit\s+OFFSET v_offset/);
    assert.match(migration, /get_my_leadership_inbox_counts/);
    assert.match(migration, /open_count bigint,[\s\S]*archived_count bigint/);
    assert.match(migration, /DROP FUNCTION IF EXISTS public\.get_my_leadership_inbox\(integer\)/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_my_leadership_inbox_counts\(\)[\s\S]*FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_leadership_inbox_counts\(\)[\s\S]*TO authenticated/);
});

test('Archived counseling decisions are not filtered out merely because they are no longer Pending', () => {
    const migration = read('supabase/migrations/20261211150000_leadership_inbox_approval_archive.sql');
    const inboxStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.get_my_leadership_inbox(');
    const inboxEnd = migration.indexOf('ALTER FUNCTION public.get_my_leadership_inbox', inboxStart);
    const inboxFunction = migration.slice(inboxStart, inboxEnd);
    assert.match(inboxFunction, /a\.request_type = 'counseling'/);
    assert.doesNotMatch(inboxFunction, /ca\.status = 'Pending'/);
    assert.match(inboxFunction, /a\.assignment_status/);
    assert.match(inboxFunction, /public\.can_view_assigned_church_request/);
});

test('Leadership Inbox UI exposes Open, Archived and All records with counts and per-record timelines', () => {
    const page = read('leadership-inbox.html');
    const controller = read('js/leadership-inbox.js');
    for (const filter of ['open', 'archived', 'all']) assert.match(page, new RegExp('data-inbox-filter="' + filter + '"'));
    assert.match(page, /inbox-open-count/);
    assert.match(page, /inbox-archived-count/);
    assert.match(page, /inbox-total-count/);
    assert.match(page, /inbox-pagination/);
    assert.match(controller, /get_my_leadership_inbox_counts/);
    assert.match(controller, /p_archive_filter: state\.filter/);
    assert.match(controller, /p_offset: state\.offset/);
    assert.match(controller, /Approval &amp; activity history/);
    assert.match(controller, /legacy_state_imported/);
    assert.match(controller, /Archived record · retained for reference/);
});

test('Leadership Inbox controller preserves scoped access and does not query approval source tables directly', () => {
    const controller = read('js/leadership-inbox.js');
    assert.match(controller, /active, appointed Pastors and Deacons/);
    assert.match(controller, /get_my_leadership_inbox/);
    assert.match(controller, /update_my_leadership_request_status/);
    assert.match(controller, /update_counseling_appointment_status/);
    assert.doesNotMatch(controller, /\.from\(['"]conversion_requests['"]\)|\.from\(['"]prayer_requests['"]\)|\.from\(['"]counseling_appointments['"]\)/);
});

test('Archived cards have no decision controls while open counseling appointments retain approve/decline', () => {
    const controller = read('js/leadership-inbox.js');
    assert.match(controller, /if \(!isArchived && row\.request_type === 'counseling'/);
    assert.match(controller, /Approve appointment/);
    assert.match(controller, /Decline appointment/);
    assert.match(controller, /Archived record · retained for reference/);
});

test('Leadership Inbox external JavaScript parses without syntax errors', () => {
    assert.doesNotThrow(() => new vm.Script(read('js/leadership-inbox.js')));
});
