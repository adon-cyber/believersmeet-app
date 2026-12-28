const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261228130000_restrict_public_default_privileges.sql'),
    'utf8'
);

test('supabase_admin creates public tables and sequences without API-role defaults', () => {
    assert.match(migration, /ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public[\\s\\S]*REVOKE ALL ON TABLES FROM anon, authenticated, service_role/i);
    assert.match(migration, /ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public[\\s\\S]*REVOKE ALL ON SEQUENCES FROM anon, authenticated, service_role/i);
});

test('new public functions do not inherit PUBLIC or API-role execution', () => {
    assert.match(migration, /ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin[\\s\\S]*REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC/i);
    assert.match(migration, /ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public[\\s\\S]*REVOKE EXECUTE ON FUNCTIONS FROM anon, authenticated, service_role/i);
});

test('default-privilege hardening does not mutate grants on existing objects', () => {
    assert.match(migration, /ALTER DEFAULT PRIVILEGES/);
    assert.doesNotMatch(migration, /\\b(DROP|TRUNCATE|DELETE FROM|UPDATE public\\.)\\b/i);
});
