const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const migrationPath = 'supabase/migrations/20261209091847_restore_can_access_direct_message_rpc.sql';
const callerPath = 'supabase/migrations/20261209091849_secure_assigned_church_finance_contact_rpc.sql';
const migration = fs.readFileSync(path.join(process.cwd(), migrationPath), 'utf8');
const caller = fs.readFileSync(path.join(process.cwd(), callerPath), 'utf8');

test('direct-message authorization helper is restored before the Finance message policies use it', () => {
    assert.ok(migrationPath < callerPath, 'Helper recovery must precede its caller');
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.can_access_direct_message\(\s*p_sender_id uuid,\s*p_receiver_id uuid\s*\)/);
    assert.match(caller, /public\.can_access_direct_message\(/);
});

test('direct messaging remains same-church or accepted-connection only', () => {
    assert.match(migration, /sender\.church_id = receiver\.church_id/);
    assert.match(migration, /accepted_connection\.status = 'accepted'/);
    assert.match(migration, /accepted_connection\.requester_id = p_sender_id/);
    assert.match(migration, /accepted_connection\.recipient_id = p_receiver_id/);
    assert.match(migration, /accepted_connection\.requester_id = p_receiver_id/);
    assert.match(migration, /accepted_connection\.recipient_id = p_sender_id/);
});

test('direct-message authorization requires active unblocked users and approved churches', () => {
    assert.match(migration, /auth\.uid\(\) IN \(p_sender_id, p_receiver_id\)/);
    assert.match(migration, /sender\.status = 'active'/);
    assert.match(migration, /receiver\.status = 'active'/);
    assert.match(migration, /sender_church\.status = 'approved'/);
    assert.match(migration, /receiver_church\.status = 'approved'/);
    assert.match(migration, /COALESCE\(sender\.is_blocked, false\) = false/);
    assert.match(migration, /COALESCE\(receiver\.is_blocked, false\) = false/);
    assert.match(migration, /FROM public\.blocks AS b/);
});

test('direct-message helper preserves the Staging security boundary', () => {
    assert.match(migration, /LANGUAGE sql\s+STABLE\s+SECURITY DEFINER\s+SET search_path TO ''/);
    assert.match(migration, /ALTER FUNCTION public\.can_access_direct_message\(uuid, uuid\) OWNER TO postgres/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.can_access_direct_message\(uuid, uuid\)\s+FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.can_access_direct_message\(uuid, uuid\)\s+TO authenticated/);
});
