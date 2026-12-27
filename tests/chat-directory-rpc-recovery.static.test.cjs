const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const migrationPath = 'supabase/migrations/20261209091848_restore_get_chat_directory_rpc.sql';
const callerPath = 'supabase/migrations/20261209091849_secure_assigned_church_finance_contact_rpc.sql';
const migration = fs.readFileSync(path.join(process.cwd(), migrationPath), 'utf8');
const caller = fs.readFileSync(path.join(process.cwd(), callerPath), 'utf8');

test('restored chat directory RPC precedes the Finance contact caller and has the exact signature', () => {
    assert.ok(migrationPath < callerPath, 'Recovery migration must run before the Finance contact caller');
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.get_chat_directory\(p_same_church boolean DEFAULT true\)/);
    assert.match(migration, /RETURNS TABLE\s*\(\s*id uuid,\s*full_name text,\s*church_id uuid,\s*is_verified boolean,\s*avatar_url text,\s*connection_id uuid,\s*connection_status text,\s*connection_requester_id uuid/s);
    assert.match(caller, /public\.get_chat_directory\(true\)/);
    assert.match(caller, /public\.get_chat_directory\(false\)/);
});

test('chat directory keeps its Staging security boundary', () => {
    assert.match(migration, /LANGUAGE sql\s+STABLE\s+SECURITY DEFINER\s+SET search_path TO ''/);
    assert.match(migration, /ALTER FUNCTION public\.get_chat_directory\(boolean\) OWNER TO postgres/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_chat_directory\(boolean\)\s+FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_chat_directory\(boolean\)\s+TO authenticated/);
});

test('directory results remain limited to active, unblocked users in approved churches and honor blocking', () => {
    assert.match(migration, /actor\.status = 'active'/);
    assert.match(migration, /target\.status = 'active'/);
    assert.match(migration, /actor_church\.status = 'approved'/);
    assert.match(migration, /target_church\.status = 'approved'/);
    assert.match(migration, /COALESCE\(actor\.is_blocked, false\) = false/);
    assert.match(migration, /COALESCE\(target\.is_blocked, false\) = false/);
    assert.match(migration, /FROM public\.blocks AS b/);
    assert.match(migration, /b\.blocker_id = actor\.id AND b\.blocked_id = target\.id/);
    assert.match(migration, /b\.blocker_id = target\.id AND b\.blocked_id = actor\.id/);
    assert.match(migration, /target\.church_id IS DISTINCT FROM actor\.church_id/);
});
