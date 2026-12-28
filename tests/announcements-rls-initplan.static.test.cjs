'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('announcement Super Admin insert policy keeps its authorization semantics and hoists identity checks', () => {
    const migration = read('supabase/migrations/20261228140000_optimize_announcements_rls_initplan.sql');
    assert.match(migration, /ALTER POLICY announcements_super_admin_broadcast_insert/);
    assert.match(migration, /\(SELECT public\.is_super_admin\(\)\)/);
    assert.match(migration, /sender_id = \(SELECT auth\.uid\(\)\)/);
    assert.match(migration, /church_id IS NULL/);
    assert.match(migration, /target_type = ANY \(ARRAY\['all'::text, 'admins'::text, 'church'::text\]\)/);
    assert.match(migration, /expires_at > starts_at/);
    assert.match(migration, /public\.is_approved_public_church\(target_id\)/);
    assert.match(migration, /roles IS DISTINCT FROM ARRAY\['authenticated'\]::name\[\]/);
});
