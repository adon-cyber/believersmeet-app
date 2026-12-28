'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261228120000_restrict_public_visibility_of_invited_global_events.sql'),
    'utf8'
);

function functionBody(sql) {
    const start = sql.indexOf('CREATE OR REPLACE FUNCTION public.can_view_event');
    const end = sql.indexOf('$function$;', start);
    assert.ok(start >= 0 && end > start, 'missing can_view_event replacement');
    return sql.slice(start, end);
}

test('anonymous visibility for unowned events requires no church-wide or recorded individual invitation', () => {
    const body = functionBody(migration);
    const publicBranch = body.slice(
        body.indexOf('e.church_id IS NULL'),
        body.indexOf('OR (', body.indexOf('e.church_id IS NULL') + 1)
    );

    assert.match(publicBranch, /e\.host_church_id IS NULL/);
    assert.match(publicBranch, /COALESCE\(pg_catalog\.cardinality\(e\.invited_church_ids\), 0\) = 0/);
    assert.match(publicBranch, /NOT EXISTS[\s\S]*?public\.event_invitations/);
    assert.match(publicBranch, /public_invitation\.event_id = e\.id/);
    assert.doesNotMatch(publicBranch, /public_invitation[.]status/);
});

test('existing church-wide and individual invitee access paths are preserved', () => {
    const body = functionBody(migration);
    assert.match(body, /e\.invited_church_ids\s*@> ARRAY\[viewer\.church_id\]/);
    assert.match(body, /individual_invitation\.member_id = invited_viewer\.id/);
    assert.match(body, /individual_invitation\.status = 'invited'/);
    assert.match(body, /invited_viewer\.status = 'active'/);
    assert.match(body, /COALESCE\(invited_viewer\.is_blocked, false\) = false/);
    assert.match(body, /public\.is_super_admin\(\)/);
});

test('repair preserves the SECURITY DEFINER hardening and exact intended execution grants', () => {
    assert.match(migration, /LANGUAGE sql[\s\S]*?STABLE[\s\S]*?SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
    assert.match(migration, /ALTER FUNCTION public\.can_view_event\(uuid\) OWNER TO postgres/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.can_view_event\(uuid\)[\s\S]*FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.can_view_event\(uuid\)[\s\S]*TO anon, authenticated/);
    assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION public\.can_view_event\(uuid\)[\s\S]*TO service_role/);
});

function publicChurchEventsBody(sql) {
    const start = sql.indexOf('CREATE OR REPLACE FUNCTION public.get_public_church_events');
    const end = sql.indexOf('$function$;', start);
    assert.ok(start >= 0 && end > start, 'missing public church events replacement');
    return sql.slice(start, end);
}

test('public church event cards exclude every event with individual invitation history', () => {
    const body = publicChurchEventsBody(migration);
    assert.match(body, /e\.church_id = p_church_id/);
    assert.match(body, /e\.host_church_id = p_church_id/);
    assert.match(body, /COALESCE\(pg_catalog\.cardinality\(e\.invited_church_ids\), 0\) = 0/);
    assert.match(body, /NOT EXISTS[\s\S]*?public\.event_invitations/);
    assert.match(body, /individual_invitation\.event_id = e\.id/);
    assert.doesNotMatch(body, /individual_invitation[.]status/);
    assert.match(migration, /ALTER FUNCTION public\.get_public_church_events\(uuid, integer\) OWNER TO postgres/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_public_church_events\(uuid, integer\)[\s\S]*TO anon, authenticated/);
});

test('direct anonymous events RLS uses the same invitation-aware visibility helper', () => {
    assert.ok(migration.includes('DROP POLICY IF EXISTS events_anon_read_general ON public.events;'));
    assert.ok(migration.includes('CREATE POLICY events_anon_read_general'));
    assert.ok(migration.includes('USING (public.can_view_event(id));'));
});

test('migration replaces only the visibility functions and does not change existing event data', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.can_view_event/);
    assert.doesNotMatch(migration, /\b(DROP TABLE|TRUNCATE|DELETE FROM|UPDATE public\.events|INSERT INTO public\.events)\b/i);
});
