'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('public church activities exclude events targeted to invited churches', () => {
    const migration = read('supabase/migrations/20261223081140_public_church_event_feed_visibility.sql');
    assert.match(migration, /e\.church_id = p_church_id[\s\S]*OR e\.host_church_id = p_church_id/);
    assert.match(migration, /COALESCE\(pg_catalog\.cardinality\(e\.invited_church_ids\), 0\) = 0/);
    assert.doesNotMatch(migration, /e\.invited_church_ids\s*@>\s*ARRAY\[p_church_id\]/);
});

test('public church activities exclude individual invite-only events', () => {
    const migration = read('supabase/migrations/20261223081140_public_church_event_feed_visibility.sql');
    assert.match(migration, /NOT EXISTS\s*\([\s\S]*FROM public\.event_invitations AS ei[\s\S]*ei\.event_id = e\.id[\s\S]*ei\.status = 'invited'/);
});

test('public church activities return the next events rather than past events first', () => {
    const migration = read('supabase/migrations/20261223081140_public_church_event_feed_visibility.sql');
    assert.match(migration, /e\.event_date AT TIME ZONE 'UTC'[\s\S]*statement_timestamp\(\) AT TIME ZONE 'UTC'[\s\S]*\)::date/);
    assert.match(migration, /ORDER BY e\.event_date ASC, e\.id ASC/);
    assert.match(migration, /LIMIT GREATEST\(1, LEAST\(COALESCE\(p_limit, 6\), 12\)\)/);
});

test('public church event RPC preserves a hardened public-read-only grant boundary', () => {
    const migration = read('supabase/migrations/20261223081140_public_church_event_feed_visibility.sql');
    assert.match(migration, /LANGUAGE sql\s+STABLE\s+SECURITY DEFINER\s+SET search_path TO ''/);
    assert.match(migration, /ALTER FUNCTION public\.get_public_church_events\(uuid,integer\) OWNER TO postgres/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_public_church_events\(uuid,integer\)[\s\S]*FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_public_church_events\(uuid,integer\)[\s\S]*TO anon, authenticated/);
    assert.match(migration, /public\.church_directory/);
});

test('public church page continues to label only RPC results as Open to All', () => {
    const page = read('js/public-church.js');
    const churchPage = read('public-church.html');
    assert.ok(page.includes('rpc(') && page.includes("'get_public_church_events'"));
    assert.match(page, /Open to All/);
    assert.match(churchPage, /Programs & Activities/);
});
