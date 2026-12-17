'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261216195226_fix_attendance_schedule_local_date_window.sql'),
    'utf8'
);
const runtime = fs.readFileSync(
    path.join(root, 'tests/attendance-schedule-timezone.runtime.sql'),
    'utf8'
);

test('attendance generator uses one schedule-local date for its generation window', () => {
    assert.match(
        migration,
        /v_local_today\s*:=\s*\(\s*pg_catalog\.statement_timestamp\(\)\s+AT TIME ZONE v_schedule\.time_zone\s*\)::date/i
    );
    assert.doesNotMatch(migration, /\bCURRENT_DATE\b/i);
});

test('forward-only migration does not alter function grants or ownership', () => {
    assert.match(migration, /CREATE OR REPLACE FUNCTION\s+private\.generate_attendance_sessions/i);
    assert.doesNotMatch(migration, /\b(?:GRANT|REVOKE)\b/i);
    assert.doesNotMatch(migration, /\bALTER\s+FUNCTION\b/i);
    assert.match(migration, /SECURITY DEFINER/i);
    assert.match(migration, /SET search_path TO ''/i);
});

test('PostgreSQL runtime fixture checks both timezone directions and security metadata', () => {
    assert.match(runtime, /Pacific\/Kiritimati/);
    assert.match(runtime, /Pacific\/Pago_Pago/);
    assert.match(runtime, /attendance_function_security_before/);
    assert.match(runtime, /proacl/);
    assert.match(runtime, /prosecdef/);
    assert.match(runtime, /has_function_privilege/);
    assert.match(runtime, /America\/New_York/);
    assert.match(runtime, /recurrence_interval_weeks/);
    assert.match(runtime, /idempotent/i);
});
test('runtime fixture mirrors the live attendance generator table contract', () => {
    assert.match(runtime, /id uuid PRIMARY KEY DEFAULT pg_catalog\.gen_random_uuid\(\)/);
    assert.match(runtime, /day_of_week smallint/);
    assert.match(runtime, /duration_minutes smallint/);
    assert.match(runtime, /recurrence_interval_weeks smallint/);
    assert.match(runtime, /church_attendance_sessions_schedule_start_uidx/);
    assert.match(runtime, /IF NOT EXISTS \(SELECT 1 FROM pg_catalog\.pg_roles/);
});
