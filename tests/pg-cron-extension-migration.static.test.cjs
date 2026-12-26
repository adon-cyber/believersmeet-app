'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const migrationDirectory = path.join(process.cwd(), 'supabase/migrations');
const migrationName = '20261216184000_enable_pg_cron_extension.sql';
const visitorName = '20261216190000_church_visitor_management_foundation.sql';
const pastoralCronName = '20261226063704_pastoral_care_retention_cron_job.sql';
const migration = fs.readFileSync(path.join(migrationDirectory, migrationName), 'utf8');

test('pg_cron is enabled before Visitor Management and Pastoral Care schedule jobs', () => {
    assert.ok(migrationName < visitorName, 'pg_cron prerequisite must precede Visitor Management');
    assert.ok(migrationName < pastoralCronName, 'pg_cron prerequisite must precede Pastoral Care scheduler');
    assert.match(migration, /CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog/i);
    assert.match(migration, /to_regclass\('cron\.job'\)/i);
    assert.match(migration, /to_regprocedure\('cron\.schedule\(text,text,text\)'\)/i);
});

test('pg_cron migration fails closed when unavailable and grants only the database owner', () => {
    assert.match(migration, /pg_catalog\.pg_available_extensions[\s\S]*?name = 'pg_cron'/i);
    assert.match(migration, /GRANT USAGE ON SCHEMA cron TO postgres/i);
    assert.match(migration, /GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA cron TO postgres/i);
    assert.doesNotMatch(migration, /GRANT .* TO authenticated|GRANT .* TO anon|GRANT .* TO service_role/i);
});
