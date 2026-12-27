const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const events = read('events.html');
const migration = read('supabase/migrations/20261227190000_event_guest_ticket_pass_lookup.sql');

test('guest ticket pass lookup is a separate, narrowly scoped database RPC', () => {
    assert.ok(migration.includes('CREATE OR REPLACE FUNCTION public.search_event_guest_ticket_passes('));
    assert.ok(migration.includes('RETURNS TABLE ('));
    for (const field of ['ticket_status text', 'ticket_issued_at timestamptz', 'ticket_revoked_at timestamptz', 'church_logo_url text', 'checked_in_at timestamptz']) {
        assert.ok(migration.includes(field), 'guest pass lookup should return ' + field);
    }
    assert.ok(migration.includes('FROM private.event_ticket_guest_attendees'));
    assert.ok(migration.includes('JOIN public.event_ticket_orders'));
    assert.ok(migration.includes('o.buyer_user_id IS NULL'));
    assert.ok(migration.includes('g.event_id = p_event_id'));
});

test('guest pass RPC authenticates the caller and preserves event or finance permission checks', () => {
    assert.ok(migration.includes('SECURITY DEFINER'));
    assert.ok(migration.includes("SET search_path TO ''"));
    assert.ok(migration.includes('IF auth.uid() IS NULL OR p_event_id IS NULL'));
    assert.ok(migration.includes('public.can_manage_event(p_event_id)'));
    assert.ok(migration.includes("public.has_church_financial_permission(v_church_id, 'events.payments.read')"));
    assert.ok(migration.includes("public.has_church_financial_permission(v_church_id, 'events.payments.approve')"));
    assert.ok(migration.includes('REVOKE ALL ON FUNCTION public.search_event_guest_ticket_passes(uuid, text)'));
    assert.ok(migration.includes('FROM PUBLIC, anon, authenticated'));
    assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION public.search_event_guest_ticket_passes(uuid, text)'));
    assert.ok(migration.includes('TO authenticated'));
});

test('guest admission references are returned only for completed, issued and non-revoked orders', () => {
    const referenceCase = migration.slice(migration.indexOf('CASE'), migration.indexOf('END AS ticket_reference') + 3);
    for (const condition of [
        "o.payment_status = 'COMPLETED'",
        "o.ticket_status = 'ISSUED'",
        'o.ticket_issued_at IS NOT NULL',
        'o.ticket_revoked_at IS NULL',
        "t.status = 'COMPLETED'",
        "t.payment_type = 'event_ticket'",
        "t.user_id IS NULL",
        "mp.status = 'approved'",
        "o.church_id IS NOT DISTINCT FROM e.church_id",
        "e.host_church_id IS NULL OR e.host_church_id IS NOT DISTINCT FROM o.church_id",
        "o.merchant_reference ~* '^BM-TICKET-[0-9a-f-]{36}
    ]) {
        assert.ok(referenceCase.includes(condition), 'ticket reference gate should include ' + condition);
    }
});

test('event manager lookup consumes the guarded guest-pass RPC and prints the selected guest ticket only', () => {
    const start = events.indexOf('async function handleEventCheckinLookup(e)');
    const end = events.indexOf('async function handleEventCheckin(e)', start);
    assert.ok(start >= 0 && end > start);
    const lookup = events.slice(start, end);
    assert.ok(lookup.includes("rpc('search_event_guest_ticket_passes'"));
    assert.ok(lookup.includes('renderGuestEventTicketLookupCard'));
    assert.ok(events.includes('id="guestTicketCard-\' + index'));
    assert.ok(events.includes('function printEventGuestTicket(index)'));
    assert.ok(events.includes('data-bm-ticket-qr='));
    assert.ok(events.includes('body.bm-print-coupon .bm-ticket-coupon.bm-print-target'));
});

test('unissued, pending and revoked guest orders never receive a visible QR or print action', () => {
    const start = events.indexOf('function renderGuestEventTicketLookupCard(');
    const end = events.indexOf('async function handleEventCheckinLookup(', start);
    const renderer = events.slice(start, end);
    assert.ok(renderer.includes('if (!hasReadyPass)'));
    assert.ok(renderer.includes('Ticket revoked or payment reversed'));
    assert.ok(renderer.includes('No QR code or admission reference has been issued'));
    assert.ok(renderer.indexOf('if (!hasReadyPass)') < renderer.indexOf('data-bm-ticket-qr='));
});
",
        'ELSE NULL'
    ]) {
        assert.ok(referenceCase.includes(condition), 'ticket reference gate should include ' + condition);
    }
});

test('event manager lookup consumes the guarded guest-pass RPC and prints the selected guest ticket only', () => {
    const start = events.indexOf('async function handleEventCheckinLookup(e)');
    const end = events.indexOf('async function handleEventCheckin(e)', start);
    assert.ok(start >= 0 && end > start);
    const lookup = events.slice(start, end);
    assert.ok(lookup.includes("rpc('search_event_guest_ticket_passes'"));
    assert.ok(lookup.includes('renderGuestEventTicketLookupCard'));
    assert.ok(events.includes('id="guestTicketCard-\' + index'));
    assert.ok(events.includes('function printEventGuestTicket(index)'));
    assert.ok(events.includes('data-bm-ticket-qr='));
    assert.ok(events.includes('body.bm-print-coupon .bm-ticket-coupon.bm-print-target'));
});

test('unissued, pending and revoked guest orders never receive a visible QR or print action', () => {
    const start = events.indexOf('function renderGuestEventTicketLookupCard(');
    const end = events.indexOf('async function handleEventCheckinLookup(', start);
    const renderer = events.slice(start, end);
    assert.ok(renderer.includes('if (!hasReadyPass)'));
    assert.ok(renderer.includes('Ticket revoked or payment reversed'));
    assert.ok(renderer.includes('No QR code or admission reference has been issued'));
    assert.ok(renderer.indexOf('if (!hasReadyPass)') < renderer.indexOf('data-bm-ticket-qr='));
});
