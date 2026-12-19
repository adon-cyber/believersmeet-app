'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const script = fs.readFileSync(path.join(root, 'scripts/backup-staging-application-db.ps1'), 'utf8');

test('Staging export helper requires PostgreSQL 17 native client tools and a hidden connection prompt', () => {
    assert.match(script, /Get-Command pg_dump/);
    assert.match(script, /Get-Command pg_restore/);
    assert.match(script, /clientMajor -lt 17/);
    assert.match(script, /restoreMajor -lt 17/);
    assert.match(script, /Read-Host[\s\S]{0,120}-AsSecureString/);
});

test('Staging export refuses a connection URI for another project', () => {
    assert.ok(script.includes('namosoubpvwbspuczzqj'));
    assert.ok(script.includes('$uri.Host -eq $expectedDirectHost'));
    assert.ok(script.includes("$uri.Host -match '^[a-z0-9-]+[.]pooler[.]supabase[.]com$' -and $dbUser -eq $expectedPoolerUser"));
    assert.ok(script.includes("$dbUser -eq 'postgres'"));
    assert.ok(script.includes("$dbName -ne 'postgres'"));
    assert.ok(script.includes('$dbPort -ne 5432'));
    assert.ok(script.includes('Refusing to continue'));
});
test('Application snapshot scope is explicit and does not claim a full Supabase backup', () => {
    assert.match(script, /'--schema=public'/);
    assert.match(script, /'--schema=private'/);
    assert.match(script, /'--schema=supabase_migrations'/);
    assert.match(script, /IncludedContent=Selected schema definitions and table data/);
    assert.match(script, /'--format=custom'/);
    assert.doesNotMatch(script, /'--schema-only'|'--data-only'/);
    assert.match(script, /auth\/storage schemas, auth user records, Storage object files/);
    assert.match(script, /not a full Supabase project backup/);
});

test('Snapshot checks archive readability and writes a SHA-256 manifest', () => {
    assert.match(script, /\$pgRestore\.Source '--list'/);
    assert.match(script, /Get-FileHash[\s\S]{0,100}SHA256/);
    assert.match(script, /ArchiveTocVerified=True/);
    assert.match(script, /RestoreDrillCompleted=False/);
});

test('Database password is not placed in the pg_dump command line and temporary environment is restored', () => {
    assert.match(script, /\$env:PGPASSWORD = \$dbPassword/);
    assert.match(script, /'--no-password'/);
    assert.match(script, /\$previousPgPassword = \$env:PGPASSWORD/);
    assert.match(script, /\$env:PGPASSWORD = \$previousPgPassword/);
});

test('Backup stays local and the helper contains no database mutation command', () => {
    assert.match(script, /icacls\.exe/);
    assert.match(script, /do not commit or upload it/);
    assert.doesNotMatch(script, /supabase\s+db\s+push/i);
    assert.doesNotMatch(script, /apply_migration|DROP\s+DATABASE|TRUNCATE\s+/i);
});
/);
    assert.match(script, /\$dbUser -eq \$expectedPoolerUser/);
    assert.match(script, /\$dbName -ne 'postgres'/);
    assert.match(script, /\$dbPort -ne 5432/);
    assert.match(script, /Refusing to continue/);
});

test('Application snapshot scope is explicit and does not claim a full Supabase backup', () => {
    assert.match(script, /'--schema=public'/);
    assert.match(script, /'--schema=private'/);
    assert.match(script, /'--schema=supabase_migrations'/);
    assert.match(script, /IncludedContent=Selected schema definitions and table data/);
    assert.match(script, /'--format=custom'/);
    assert.doesNotMatch(script, /'--schema-only'|'--data-only'/);
    assert.match(script, /auth\/storage schemas, auth user records, Storage object files/);
    assert.match(script, /not a full Supabase project backup/);
});

test('Snapshot checks archive readability and writes a SHA-256 manifest', () => {
    assert.match(script, /\$pgRestore\.Source '--list'/);
    assert.match(script, /Get-FileHash[\s\S]{0,100}SHA256/);
    assert.match(script, /ArchiveTocVerified=True/);
    assert.match(script, /RestoreDrillCompleted=False/);
});

test('Database password is not placed in the pg_dump command line and temporary environment is restored', () => {
    assert.match(script, /\$env:PGPASSWORD = \$dbPassword/);
    assert.match(script, /'--no-password'/);
    assert.match(script, /\$previousPgPassword = \$env:PGPASSWORD/);
    assert.match(script, /\$env:PGPASSWORD = \$previousPgPassword/);
});

test('Backup stays local and the helper contains no database mutation command', () => {
    assert.match(script, /icacls\.exe/);
    assert.match(script, /do not commit or upload it/);
    assert.doesNotMatch(script, /supabase\s+db\s+push/i);
    assert.doesNotMatch(script, /apply_migration|DROP\s+DATABASE|TRUNCATE\s+/i);
});
