const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('Event Capacity V1 adds a nullable, bounded capacity without rewriting existing events', () => {
    const sql = read('supabase/migrations/20261224160000_event_capacity_v1.sql');
    assert.match(sql, /ADD COLUMN capacity integer/);
    assert.match(sql, /capacity IS NULL OR capacity BETWEEN 1 AND 1000000/);
    assert.match(sql, /NULL means unlimited/);
    assert.match(sql, /depends on migration 20261217180000_add_event_guest_manual_payment_workflow\.sql/);
    assert.match(sql, /refusing to replace it/);
});

test('one event-scoped transaction advisory lock serializes all admission reservation paths', () => {
    const sql = read('supabase/migrations/20261224160000_event_capacity_v1.sql');
    assert.match(sql, /pg_advisory_xact_lock\s*\([\s\S]*hashtextextended\(p_event_id::text, 73194261\)/);
    assert.match(sql, /private\.lock_event_capacity\(NEW\.event_id\)/);
    assert.match(sql, /VOLATILE\s+SECURITY DEFINER[\s\S]*event_capacity_occupied_count/);
});

test('seat accounting counts free registrations and paid orders once, excluding their linked registration', () => {
    const sql = read('supabase/migrations/20261224160000_event_capacity_v1.sql');
    assert.match(sql, /registration\.event_ticket_order_id IS NULL/);
    assert.match(sql, /ticket_order\.id IS DISTINCT FROM p_exclude_order_id/);
    assert.match(sql, /ticket_order\.payment_status = 'COMPLETED'/);
    assert.match(sql, /ticket_order\.ticket_status IS DISTINCT FROM 'REVOKED'/);
    assert.match(sql, /private\.event_ticket_manual_payments/);
});

test('unsubmitted pending orders expire but transaction-backed and awaiting-manual-review orders reserve a seat', () => {
    const sql = read('supabase/migrations/20261224160000_event_capacity_v1.sql');
    assert.match(sql, /ticket_order\.expires_at > pg_catalog\.statement_timestamp\(\)/);
    assert.match(sql, /ticket_order\.transaction_id IS NOT NULL/);
    assert.match(sql, /manual_payment\.status = 'awaiting_approval'/);
});

test('capacity triggers protect free registration, paid ticket orders and capacity reductions', () => {
    const sql = read('supabase/migrations/20261224160000_event_capacity_v1.sql');
    assert.match(sql, /BEFORE INSERT OR UPDATE OF event_id, event_ticket_order_id\s+ON public\.event_registrations/);
    assert.match(sql, /BEFORE INSERT OR UPDATE OF event_id, payment_status, ticket_status, expires_at, transaction_id\s+ON public\.event_ticket_orders/);
    assert.match(sql, /BEFORE UPDATE OF capacity\s+ON public\.events/);
    assert.match(sql, /Capacity cannot be reduced below the number of active registrations and ticket reservations/);
});

test('direct event creation and private draft save/publish preserve capacity through secure RPC wrappers', () => {
    const sql = read('supabase/migrations/20261224160000_event_capacity_v1.sql');
    const html = read('events.html');
    const branchSql = read('supabase/migrations/20261229280000_m2_branch_selected_event_creation_and_drafts.sql');
    assert.match(sql, /public\.create_event_secure\([\s\S]*p_capacity/);
    assert.match(sql, /public\.save_event_draft_secure\(p_draft_id,p_payload\)/);
    assert.match(sql, /public\.publish_event_draft_secure\(p_draft_id\)/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.create_event_with_capacity_secure[\s\S]*TO authenticated/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.save_event_draft_with_capacity_secure[\s\S]*TO authenticated/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.publish_event_draft_with_capacity_secure[\s\S]*TO authenticated/);
    assert.match(html, /id="event-capacity"/);
    assert.match(html, /capacity:\s*document\.getElementById\('event-capacity'\)/);
    assert.match(html, /rpc\('create_event_with_schedule_for_branch_secure'/);
    assert.match(html, /rpc\('save_event_draft_with_schedule_for_branch_secure'/);
    assert.match(html, /rpc\('publish_event_draft_with_schedule_for_branch_secure'/);
});

test('capacity status returns only aggregate counts for events the authenticated user can view', () => {
    const sql = read('supabase/migrations/20261224160000_event_capacity_v1.sql');
    assert.match(sql, /public\.get_event_capacity_status\(p_event_ids uuid\[\]\)/);
    assert.match(sql, /AND public\.can_view_event\(event_row\.id\)/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.get_event_capacity_status\(uuid\[\]\)\s+TO authenticated/);
    assert.doesNotMatch(sql, /RETURNS TABLE\s*\([\s\S]{0,500}(attendee_name|attendee_email|buyer_user_id)/i);
});

test('Events cards show remaining places and block new registrations when sold out', () => {
    const html = read('events.html');
    assert.match(html, /rpc\('get_event_capacity_status'/);
    assert.match(html, /for \(let offset = 0; offset < events\.length; offset \+= 200\)/);
    assert.match(html, /events\.slice\(offset, offset \+ 200\)/);
    assert.match(html, /capacity_remaining_count/);
    assert.match(html, /Sold Out/);
    assert.match(html, /evt\.is_capacity_full/);
});

test('inline Events JavaScript remains syntactically valid after capacity integration', () => {
    const html = read('events.html');
    const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)];
    const executable = scripts.filter(match =>
        !/\bsrc\s*=/.test(match[1]) && !/\btype\s*=\s*["']application\//i.test(match[1])
    );
    assert.ok(executable.length > 0);
    for (const [index, script] of executable.entries()) {
        assert.doesNotThrow(
            () => new vm.Script(script[2], { filename: 'events-capacity-inline-' + index + '.js' }),
            'inline Events script ' + index + ' must parse'
        );
    }
});

test('PostgreSQL 17 capacity contract covers reservations, expiry, linked ticket, reduction and concurrency', () => {
    const sql = read('tests/event-capacity-v1-postgres-contract.sql');
    assert.match(sql, /A free registration was accepted after all places were reserved/);
    assert.match(sql, /Paid order and its linked attendee registration were double-counted/);
    assert.match(sql, /Expired unsubmitted order still occupies an event place/);
    assert.match(sql, /Capacity was reduced below the number of existing registrations/);
    assert.match(sql, /dblink_send_query/);
    assert.match(sql, /accepted<>1 OR v_count<>1/);
    assert.match(sql, /EVENT CAPACITY V1 POSTGRESQL 17 CONTRACT PASSED/);
});
