'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const migration = read('supabase/migrations/20261218214000_benevolence_retention_engine.sql');
const runtime = read('tests/benevolence-w2-workflow.runtime.sql');

const classCodes = [
    'case_narrative',
    'assessment',
    'consent_evidence',
    'identity_link',
    'assignment_history',
    'case_lifecycle_audit',
    'case_index'
];

test('retention migration has no default or seeded retention durations and installs no cron schedule', () => {
    assert.match(migration, /retention_days integer NOT NULL/i);
    assert.doesNotMatch(migration, /retention_days integer NOT NULL DEFAULT/i);
    assert.doesNotMatch(migration, /INSERT INTO private\.benevolence_retention_policies/i);
    assert.doesNotMatch(migration, /cron\.schedule|pg_cron|cron\.job/i);
    assert.doesNotMatch(migration, /interval\s*'\s*\d+\s+days'/i);
    assert.doesNotMatch(migration, /retention_days\s*=\s*\d+/i);
});

test('policy versions and case snapshots cover the complete seven-class catalogue', () => {
    for (const code of classCodes) {
        assert.ok(migration.includes("'" + code + "'"), 'missing policy class: ' + code);
    }
    assert.match(migration, /PRIMARY KEY \(church_id, policy_version, record_class_code\)/i);
    assert.match(migration, /policy_version_snapshot text NOT NULL/i);
    assert.match(migration, /retention_days_snapshot integer NOT NULL/i);
    assert.match(migration, /benevolence_snapshot_case_retention/i);
    assert.match(migration, /GET DIAGNOSTICS v_count = ROW_COUNT/i);
    assert.match(migration, /v_count <> 7/i);
});

test('retention clocks are driven only by a formal terminal case closure transition', () => {
    assert.match(migration, /closed_at timestamptz/i);
    assert.match(migration, /NEW\.status IN \('closed', 'declined', 'withdrawn'\)/i);
    assert.match(migration, /retention_started_at = NEW\.closed_at/i);
    assert.match(migration, /expires_at = NEW\.closed_at/i);
    assert.match(migration, /status IN \('closed', 'declined', 'withdrawn'\)/i);
    assert.doesNotMatch(migration, /submitted_at\s*\+\s*pg_catalog\.make_interval/i);
    assert.doesNotMatch(migration, /updated_at\s*\+\s*pg_catalog\.make_interval/i);
});

test('trusted purge worker is bounded, row-locked, closed-case-only and service-role gated', () => {
    assert.match(migration, /CREATE FUNCTION public\.benevolence_purge_expired_records/i);
    assert.match(migration, /auth\.role\(\) IS DISTINCT FROM 'service_role'/i);
    assert.match(migration, /LEAST\(GREATEST\(COALESCE\(p_limit, 100\), 1\), 250\)/i);
    assert.match(migration, /FOR UPDATE OF snapshot SKIP LOCKED/i);
    assert.match(migration, /case_row\.closed_at IS NOT NULL/i);
    assert.match(migration, /case_row\.status IN \('closed', 'declined', 'withdrawn'\)/i);
    assert.match(migration, /last_successful_run_at = v_now/i);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.benevolence_purge_expired_records\(integer\) TO service_role/i);
    assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION public\.benevolence_purge_expired_records\(integer\) TO authenticated/i);
});

test('record-class holds and dependency ordering block premature case/assignment deletion', () => {
    assert.match(migration, /CREATE TABLE private\.benevolence_retention_holds/i);
    assert.match(migration, /record_class_code = snapshot\.record_class_code/i);
    assert.match(migration, /WHEN 'case_narrative' THEN 1/i);
    assert.match(migration, /WHEN 'assignment_history' THEN 5/i);
    assert.match(migration, /WHEN 'case_index' THEN 7/i);
    assert.match(migration, /record_class_code IN \('case_narrative', 'assessment'\)/i);
    assert.match(migration, /DELETE FROM private\.benevolence_cases/i);
});

test('retention audit aggregates run/class outcomes without retaining case identifiers', () => {
    const start = migration.indexOf('CREATE TABLE private.benevolence_retention_audit');
    const end = migration.indexOf('CREATE INDEX ', start);
    const table = migration.slice(start, end);
    assert.notEqual(start, -1);
    assert.doesNotMatch(table, /case_id/i);
    assert.match(table, /UNIQUE \(run_id, church_id, record_class_code\)/i);
    assert.match(table, /cases_processed integer NOT NULL/i);
    assert.match(migration, /ON CONFLICT \(run_id, church_id, record_class_code\)/i);
});

test('private retention objects have FORCE RLS and no direct client/service table grants', () => {
    for (const table of [
        'benevolence_retention_policies',
        'benevolence_case_retention_snapshots',
        'benevolence_retention_holds',
        'benevolence_retention_scheduler_state',
        'benevolence_retention_audit'
    ]) {
        assert.match(migration, new RegExp('ALTER TABLE private\\.' + table + ' ENABLE ROW LEVEL SECURITY', 'i'));
        assert.match(migration, new RegExp('ALTER TABLE private\\.' + table + ' FORCE ROW LEVEL SECURITY', 'i'));
    }
    assert.match(migration, /FROM PUBLIC, anon, authenticated, service_role/i);
});

test('trusted purge-only trigger exception and fixture test open, held and fully purged cases', () => {
    assert.match(migration, /CURRENT_USER = 'postgres'/i);
    assert.match(migration, /app\.benevolence_retention_purge/i);
    assert.match(migration, /set_config\('app\.benevolence_retention_purge', 'on', true\)/i);
    assert.match(runtime, /retention_snapshots_created/i);
    assert.match(runtime, /open_case_never_purged/i);
    assert.match(runtime, /class_hold_and_dependency/i);
    assert.match(runtime, /completed_case_purged/i);
    assert.match(runtime, /retention audit must not retain a case identifier/i);
    assert.match(runtime, /ROLLBACK;/i);
});

test('updated W2 access and submission gates require per-class policy and scheduler readiness', () => {
    assert.match(migration, /benevolence_retention_policy_is_ready/i);
    assert.match(migration, /benevolence_retention_scheduler_is_ready/i);
    assert.match(migration, /benevolence_snapshot_case_retention/i);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.benevolence_submit_request/i);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.benevolence_get_my_access/i);
});


test('retention worker dependency priority precedes expiry timestamp in a single bounded batch', () => {
    const start = migration.indexOf('ORDER BY CASE snapshot.record_class_code');
    const end = migration.indexOf('LIMIT v_limit', start);
    const order = migration.slice(start, end);
    assert.notEqual(start, -1);
    assert.ok(order.indexOf("WHEN 'case_narrative' THEN 1") < order.indexOf("WHEN 'case_index' THEN 7"));
    assert.ok(order.indexOf("WHEN 'case_index' THEN 7") < order.indexOf('snapshot.expires_at'));
    assert.match(order, /snapshot\.expires_at,\s*snapshot\.case_id/);
});

test('runtime denies direct access to every retention table and limits worker/config RPCs to service_role', () => {
    for (const table of [
        'benevolence_retention_policies',
        'benevolence_case_retention_snapshots',
        'benevolence_retention_holds',
        'benevolence_retention_scheduler_state',
        'benevolence_retention_audit'
    ]) {
        assert.match(runtime, new RegExp("'" + table + "'"));
    }
    assert.match(runtime, /has_function_privilege\('anon', 'public\.benevolence_purge_expired_records\(integer\)', 'EXECUTE'\)/i);
    assert.match(runtime, /has_function_privilege\('authenticated', 'public\.benevolence_purge_expired_records\(integer\)', 'EXECUTE'\)/i);
    assert.match(runtime, /has_function_privilege\('service_role', 'public\.benevolence_purge_expired_records\(integer\)', 'EXECUTE'\)/i);
    assert.match(runtime, /has_function_privilege\('anon', 'public\.benevolence_set_retention_scheduler_configured\(boolean\)', 'EXECUTE'\)/i);
    assert.match(runtime, /has_function_privilege\('authenticated', 'public\.benevolence_set_retention_scheduler_configured\(boolean\)', 'EXECUTE'\)/i);
    assert.match(runtime, /has_function_privilege\('service_role', 'public\.benevolence_set_retention_scheduler_configured\(boolean\)', 'EXECUTE'\)/i);
});
