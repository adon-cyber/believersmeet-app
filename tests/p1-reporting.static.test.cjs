'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

const attendanceSql = read('supabase/migrations/20261217083000_add_church_attendance_reporting_rpc.sql');
const visitorSql = read('supabase/migrations/20261217083100_add_church_visitor_reporting_rpcs.sql');

function functionBlock(source, functionName) {
    const startMarker = 'CREATE OR REPLACE FUNCTION public.' + functionName + '(';
    const start = source.indexOf(startMarker);
    assert.ok(start >= 0, 'Missing reporting function: ' + functionName);
    const end = source.indexOf('$function$;', start);
    assert.ok(end > start, 'Could not locate end of function: ' + functionName);
    return source.slice(start, end + '$function$;'.length);
}

function returnColumns(block) {
    const start = block.indexOf('RETURNS TABLE (');
    assert.ok(start >= 0, 'Reporting function must return a fixed table contract.');
    const end = block.indexOf(')\nLANGUAGE', start);
    assert.ok(end > start, 'Could not locate reporting return columns.');
    return block.slice(start, end);
}

test('attendance report returns aggregate columns only and uses a half-open bounded period', () => {
    const block = functionBlock(attendanceSql, 'get_church_attendance_report');
    const columns = returnColumns(block);

    assert.match(columns, /session_count bigint/);
    assert.match(columns, /present_count bigint/);
    assert.match(columns, /anonymous_visitor_count bigint/);
    assert.doesNotMatch(columns, /profile_id|display_name|email|phone|visitor_id|operational_note/i);

    assert.match(block, /p_to - p_from > INTERVAL '180 days'/i);
    assert.match(block, /s.starts_at >= p_from/);
    assert.match(block, /s.starts_at < p_to/);
    assert.match(block, /private\.can_manage_attendance\(/);
});

test('attendance report filters every session through the existing manager authorization helper', () => {
    const block = functionBlock(attendanceSql, 'get_church_attendance_report');

    assert.match(block, /private\.can_manage_attendance\(p_church_id, NULL, 'church_service'\)/);
    assert.match(block, /private\.can_manage_attendance\(\s*s\.church_id, s\.group_id, s\.session_type/s);
    assert.match(block, /FROM private\.church_attendance_sessions/);
    assert.match(block, /FROM private\.church_attendance_records/);
});

test('Church Admin visitor report derives church scope from auth.uid and the visitor-specific helper', () => {
    const block = functionBlock(visitorSql, 'get_church_visitor_report');
    const columns = returnColumns(block);

    assert.match(block, /p\.id = auth\.uid\(\)/);
    assert.match(block, /private\.can_manage_church_visitors\(v_church_id\)/);
    assert.match(block, /p_to - p_from > INTERVAL '180 days'/i);
    assert.doesNotMatch(columns, /visitor_id|display_name|email|phone|profile_id|assignment_id|operational_note/i);
    assert.doesNotMatch(block, /p_church_id\s+uuid/i);
});

test('assigned-worker visitor report is derived from auth.uid and filters active assignments', () => {
    const block = functionBlock(visitorSql, 'get_my_visitor_followup_report');
    const columns = returnColumns(block);

    assert.match(block, /v_actor uuid := auth\.uid\(\)/);
    assert.match(block, /a\.assigned_profile_id = v_actor/);
    assert.match(block, /private\.can_access_assigned_church_visitor\(a\.visitor_id\)/);
    assert.doesNotMatch(columns, /visitor_id|display_name|email|phone|profile_id|assignment_id|operational_note/i);
});

test('reporting functions are SECURITY DEFINER with empty search_path and authenticated-only execute grants', () => {
    for (const [source, signatures] of [
        [attendanceSql, ['get_church_attendance_report(uuid, timestamptz, timestamptz, text)']],
        [visitorSql, [
            'get_church_visitor_report(timestamptz, timestamptz)',
            'get_my_visitor_followup_report(timestamptz, timestamptz)'
        ]]
    ]) {
        assert.match(source, /SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
        for (const signature of signatures) {
            assert.ok(source.includes('REVOKE ALL ON FUNCTION public.' + signature));
            assert.ok(source.includes('FROM PUBLIC, anon, authenticated, service_role'));
            assert.ok(source.includes('GRANT EXECUTE ON FUNCTION public.' + signature));
            assert.ok(source.includes('TO authenticated'));
        }
    }
});

test('visitor report keeps withdrawn and retention-anonymized contact records out of identifiable metrics', () => {
    const block = functionBlock(visitorSql, 'get_church_visitor_report');

    assert.match(block, /consent_withdrawn_at IS NULL/);
    assert.match(block, /retention_anonymized_at IS NULL/);
    assert.match(block, /consent_withdrawals bigint/);
    assert.match(block, /retention_anonymizations bigint/);
    assert.match(block, /action_type NOT IN \('consent_withdrawn', 'retention_anonymized'\)/);
});
