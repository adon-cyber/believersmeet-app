'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const migrationDirectory = path.join(process.cwd(), 'supabase/migrations');
const cronMigrationName = '20261216185500_install_pg_cron_for_visitor_retention.sql';
const visitorMigrationName = '20261216190000_church_visitor_management_foundation.sql';
const cronMigration = fs.readFileSync(path.join(migrationDirectory, cronMigrationName), 'utf8');
const visitorMigration = fs.readFileSync(path.join(migrationDirectory, visitorMigrationName), 'utf8');

test('Supabase Cron is enabled and verified before Visitor Management schedules retention', () => {
    assert.ok(cronMigrationName < visitorMigrationName,
        'pg_cron prerequisite must run before Visitor Management');
    assert.match(cronMigration, /CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog/i);
    assert.match(cronMigration, /GRANT USAGE ON SCHEMA cron TO postgres/i);
    assert.match(cronMigration, /GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA cron TO postgres/i);
    assert.match(cronMigration, /to_regclass\('cron\.job'\)/i);
    assert.match(cronMigration, /to_regprocedure\('cron\.schedule\(text,text,text\)'\)/i);
    assert.match(cronMigration, /to_regprocedure\('cron\.unschedule\(text\)'\)/i);
    assert.match(cronMigration, /v_extension_schema IS DISTINCT FROM 'pg_catalog'/i);
    const executableSql = cronMigration
        .replace(/--.*$/gm, '')
        .replace(/'(?:[^']|'')*'/g, "''");
    assert.doesNotMatch(executableSql, /DROP\\s+EXTENSION|cron\\.schedule\\s*\\(|cron\\.unschedule\\s*\\(/i,
        'the prerequisite must not delete or create any jobs');

    assert.match(visitorMigration, /cron\.schedule\s*\(/i);
    assert.match(visitorMigration, /FROM cron\.job/i);
    assert.match(visitorMigration, /public\.run_church_visitor_retention\(\)/i);
});
