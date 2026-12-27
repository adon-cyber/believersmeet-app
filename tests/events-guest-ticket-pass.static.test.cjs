const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const events = read('events.html');
const migration = read('supabase/migrations/20261227190000_event_guest_ticket_pass_lookup.sql');

test('guest ticket pass lookup is a separate, narrowly scoped database RPC', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\\.search_event_guest_ticket_passes\\(/);
    assert.match(migration, /RETURNS TABLE\\s*\\([\\s\\S]*ticket_status text[\\s\\S]*ticket_issued_at timestamptz[\\s\\S]*ticket_revoked_at timestamptz[\\s\\S]*church_logo_url text[\\s\\S]*checked_in_at timestamptz/);
    assert.match(migration, /FROM private\\.event_ticket_guest_attendees/);
    assert.match(migration, /JOIN public\\.event_ticket_orders/);
    assert.match(migration, /o\\.buyer_user_id IS NULL/);
    assert.match(migration, /g\\.event_id = p_event_id/);
});

test('guest pass RPC authenticates the caller and preserves event or finance permission checks', () => {
    assert.match(migration, /SECURITY DEFINER[\\s\\S]*SET search_path TO ''/);
    assert.match(migration, /IF auth\\.uid\\(\\) IS NULL OR p_event_id IS NULL/);
    assert.match(migration, /public\\.can_manage_event\\(p_event_id\\)/);
    assert.match(migration, /public\\.has_church_financial_permission\\(v_church_id, 'events\\.payments\\.read'\\)/);
    assert.match(migration, /public\\.has_church_financial_permission\\(v_church_id, 'events\\.payments\\.approve'\\)/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\\.search_event_guest_ticket_passes\\(uuid, text\\)[\\s\\S]*FROM PUBLIC, anon, authenticated/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\\.search_event_guest_ticket_passes\\(uuid, text\\)[\\s\\S]*TO authenticated/);
});

test('guest admission references are returned only for completed, issued and non-revoked orders', () => {
    const referenceCase = migration.slice(migration.indexOf('CASE'), migration.indexOf('END AS ticket_reference') + 3);
    assert.match(referenceCase, /o\\.payment_status = 'COMPLETED'/);
    assert.match(referenceCase, /o\\.ticket_status = 'ISSUED'/);
    assert.match(referenceCase, /o\\.ticket_issued_at IS NOT NULL/);
    assert.match(referenceCase, /o\\.ticket_revoked_at IS NULL/);
    assert.match(referenceCase, /ELSE NULL/);
});

test('event manager lookup consumes the guarded guest-pass RPC and prints the selected guest ticket only', () => {
    const start = events.indexOf('async function handleEventCheckinLookup(e)');
    const end = events.indexOf('async function handleEventCheckin(e)', start);
    assert.ok(start >= 0 && end > start);
    const lookup = events.slice(start, end);
    assert.match(lookup, /search_event_guest_ticket_passes/);
    assert.match(lookup, /renderGuestEventTicketLookupCard/);
    assert.match(events, /id="guestTicketCard-\' \+ index/);
    assert.match(events, /function printEventGuestTicket\\(index\\)/);
    assert.match(events, /data-bm-ticket-qr=/);
    assert.match(events, /body\\.bm-print-coupon \\.bm-ticket-coupon\\.bm-print-target/);
});

test('unissued, pending and revoked guest orders never receive a visible QR or print action', () => {
    const start = events.indexOf('function renderGuestEventTicketLookupCard(');
    const end = events.indexOf('async function handleEventCheckinLookup(', start);
    const renderer = events.slice(start, end);
    assert.match(renderer, /if \\(!hasReadyPass\\)/);
    assert.match(renderer, /Ticket revoked or payment reversed/);
    assert.match(renderer, /No QR code or admission reference has been issued/);
    assert.match(renderer, /data-bm-ticket-qr=/);
    assert.ok(renderer.indexOf('if (!hasReadyPass)') < renderer.indexOf('data-bm-ticket-qr='));
});
