'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261226195000_attach_profile_protection_trigger.sql'),
    'utf8'
);
const foundation = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261105180000_foundation_v4.sql'),
    'utf8'
);

test('clean V4 replay attaches the canonical profile protection trigger exactly once', () => {
    assert.match(migration, /to_regprocedure\('public\.prevent_admin_role_change\(\)'\)/);
    assert.match(migration, /t\.tgrelid = 'public\.profiles'::regclass/);
    assert.match(migration, /t\.tgfoid = v_guard_function/);
    assert.match(migration, /t\.tgtype = 19/);
    assert.match(migration, /t\.tgenabled IN \('O', 'A'\)/);
    assert.match(migration, /CREATE TRIGGER prevent_admin_role_change\s+BEFORE UPDATE ON public\.profiles\s+FOR EACH ROW\s+EXECUTE FUNCTION public\.prevent_admin_role_change\(\)/);
    assert.match(migration, /v_attached_count <> 1 OR v_valid_count <> 1/);
    assert.doesNotMatch(migration, /DROP TRIGGER/i);
});

test('profile protection migration preserves the V4 authorization workflow', () => {
    assert.match(foundation, /CREATE TABLE "private"\."profile_church_link_authorizations"/);
    assert.match(foundation, /CREATE TABLE "private"\."profile_role_authorizations"/);
    assert.match(foundation, /FROM private\.profile_church_link_authorizations a/);
    assert.match(foundation, /FROM private\.profile_role_authorizations a/);
    assert.match(migration, /transaction-scoped one-use authorization records/);
    assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION public\.prevent_admin_role_change/);
});
