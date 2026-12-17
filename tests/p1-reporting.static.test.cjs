'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

const attendanceSql = read('supabase/migrations/20261217083000_add_church_attendance_reporting_rpc.sql');
const visitorSql = read('supabase/migrations/20261217083100_add_church_visitor_reporting_rpcs.sql');

const attendanceExportSql = read('supabase/migrations/20261217083200_add_attendance_report_export_audit.sql');
const visitorExportSql = read('supabase/migrations/20261217083300_add_visitor_report_export_audit.sql');
const attendancePage = read('attendance.html');
const visitorsPage = read('visitors.html');
const reportingClient = read('js/p1-reporting.js');

function functionBlock(source, functionName) {
    const startMarker = 'CREATE OR REPLACE FUNCTION public.' + functionName + '(';
    const start = source.indexOf(startMarker);
    assert.ok(start >= 0, 'Missing reporting function: ' + functionName);
    const end = source.indexOf('$function$;', start);
    assert.ok(end > start, 'Could not locate end of function: ' + functionName);
    return source.slice(start, end + '$function$;'.length);
}

function returnColumns(block) {
    // Normalize Windows CRLF checkouts so this static SQL contract check is platform-independent.
    const normalized = block.replace(/\r\n?/g, '\n');
    const start = normalized.indexOf('RETURNS TABLE (');
    assert.ok(start >= 0, 'Reporting function must return a fixed table contract.');
    const end = normalized.indexOf(')\nLANGUAGE', start);
    assert.ok(end > start, 'Could not locate reporting return columns.');
    return normalized.slice(start, end);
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

test('worker report and export require an eligible assignment or the Church Admin permission', () => {
    const helperStart = visitorSql.indexOf(
        'CREATE OR REPLACE FUNCTION private.can_view_my_visitor_followup_report('
    );
    const helperEnd = visitorSql.indexOf('$function$;', helperStart);
    assert.ok(helperStart >= 0 && helperEnd > helperStart, 'Missing worker report access helper.');
    const helper = visitorSql.slice(helperStart, helperEnd + '$function$;'.length);
    const report = functionBlock(visitorSql, 'get_my_visitor_followup_report');
    const audit = functionBlock(visitorExportSql, 'record_visitor_report_export');

    assert.match(helper, /p\.role = 'church_admin'/);
    assert.match(helper, /a\.assigned_profile_id = p\.id/);
    assert.match(helper, /a\.status IN \('active', 'completed', 'declined'\)/);
    assert.match(helper, /c\.status = 'approved'/);
    assert.match(helper, /private\.church_has_subscription_entitlement/);
    assert.match(helper, /NOT public\.is_platform_admin/);
    assert.match(report, /private\.can_view_my_visitor_followup_report\(v_church_id\)/);
    assert.match(audit, /p_report_type = 'my_visitor_followup'[\s\S]*?private\.can_view_my_visitor_followup_report\(v_church_id\)/);
    assert.ok(visitorSql.includes('REVOKE ALL ON FUNCTION private.can_view_my_visitor_followup_report(uuid)'));
    assert.ok(!visitorSql.includes('GRANT EXECUTE ON FUNCTION private.can_view_my_visitor_followup_report(uuid)'));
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

test('attendance and visitor report panels are present and load the shared reporting client', () => {
    for (const id of [
        'attendance-report-section',
        'attendance-report-from',
        'attendance-report-to',
        'attendance-report-time-zone',
        'attendance-report-session-type',
        'attendance-report-generate',
        'attendance-report-export',
        'attendance-report-metrics'
    ]) assert.ok(attendancePage.includes('id="' + id + '"'), 'missing attendance report UI: ' + id);

    for (const id of [
        'visitor-report-workspace',
        'visitor-report-heading',
        'visitor-report-from',
        'visitor-report-to',
        'visitor-report-time-zone',
        'visitor-report-generate',
        'visitor-report-export',
        'visitor-report-metrics'
    ]) assert.ok(visitorsPage.includes('id="' + id + '"'), 'missing visitor report UI: ' + id);

    assert.ok(attendancePage.includes('js/p1-reporting.js'));
    assert.ok(visitorsPage.includes('js/p1-reporting.js'));
    assert.ok(visitorsPage.includes('Visitor contact details and follow-up notes are never included'));
});

test('reporting browser client uses only the scoped aggregate RPCs and never selects private tables', () => {
    for (const rpc of [
        'get_church_attendance_report',
        'get_church_visitor_report',
        'get_my_visitor_followup_report',
        'record_attendance_report_export',
        'record_visitor_report_export'
    ]) assert.ok(reportingClient.includes("'" + rpc + "'"), 'missing reporting RPC: ' + rpc);

    assert.doesNotMatch(reportingClient, /\.from\(\s*['"](?:church_attendance_|church_visitor_|private\.)/i);
    assert.doesNotMatch(reportingClient, /SUPABASE_SERVICE_ROLE_KEY|service_role/i);
    assert.match(reportingClient, /p_church_id:\s*churchId/);
    assert.match(reportingClient, /const rpcName = reportType === 'visitor_followup'/);
});

test('report date boundaries use the explicitly entered church IANA timezone and half-open UTC instants', () => {
    assert.ok(attendancePage.includes('id="attendance-report-time-zone"'));
    assert.ok(visitorsPage.includes('id="visitor-report-time-zone"'));
    assert.ok(reportingClient.includes("const timeZone = el(prefix + '-time-zone')?.value.trim()"));
    assert.ok(reportingClient.includes("new Intl.DateTimeFormat('en-US', { timeZone })"));
    assert.ok(reportingClient.includes('zonedMidnightToIso'));
    assert.ok(reportingClient.includes('addCalendarDays(to, 1)'));
    assert.ok(reportingClient.includes('The selected church time-zone boundary could not be resolved'));
});

test('CSV export is blocked unless the server audit RPC succeeds first', () => {
    const attendanceExport = reportingClient.split("el('attendance-report-export').addEventListener('click'")[1] || '';
    const visitorExport = reportingClient.split("el('visitor-report-export').addEventListener('click'")[1] || '';

    assert.ok(attendanceExport.indexOf("client.rpc('record_attendance_report_export'") >= 0);
    assert.ok(attendanceExport.indexOf('saveBlob(') > attendanceExport.indexOf("client.rpc('record_attendance_report_export'"));
    assert.ok(visitorExport.indexOf("client.rpc('record_visitor_report_export'") >= 0);
    assert.ok(visitorExport.indexOf('saveBlob(') > visitorExport.indexOf("client.rpc('record_visitor_report_export'"));
    assert.match(reportingClient, /The export could not be audited; no file was downloaded/);
});

test('export audit log stores only scope metadata and exposes no direct browser reads', () => {
    for (const source of [attendanceExportSql, visitorExportSql]) {
        assert.match(source, /CREATE TABLE IF NOT EXISTS private\.church_report_export_audit_log/);
        assert.match(source, /ENABLE ROW LEVEL SECURITY/);
        assert.match(source, /REVOKE ALL ON TABLE private\.church_report_export_audit_log/);
        assert.match(source, /actor_profile_id uuid/);
        assert.match(source, /period_start timestamptz/);
        assert.match(source, /period_end timestamptz/);
        assert.match(source, /row_count integer/);
        assert.doesNotMatch(source, /visitor_name|visitor_email|visitor_phone|display_name|operational_note/i);
    }
    assert.match(attendanceExportSql, /private\.can_manage_attendance/);
    assert.match(visitorExportSql, /private\.can_manage_church_visitors/);
    assert.match(visitorExportSql, /p_report_type = 'my_visitor_followup'/);
    assert.match(visitorExportSql, /private\.can_view_my_visitor_followup_report\(v_church_id\)/);
});

test('report export audit RPCs are authenticated, scope-checked and store metadata only', () => {
    const attendanceFunction = functionBlock(attendanceExportSql, 'record_attendance_report_export');
    const visitorFunction = functionBlock(visitorExportSql, 'record_visitor_report_export');

    assert.match(attendanceExportSql, /CREATE TABLE IF NOT EXISTS private\.church_report_export_audit_log/);
    assert.match(attendanceExportSql, /ENABLE ROW LEVEL SECURITY/);
    assert.match(attendanceExportSql, /REVOKE ALL ON TABLE private\.church_report_export_audit_log/);
    assert.match(attendanceFunction, /private\.can_manage_attendance/);
    assert.match(visitorFunction, /private\.can_manage_church_visitors/);
    assert.match(visitorFunction, /private\.can_view_my_visitor_followup_report\(v_church_id\)/);

    for (const [source, block, signature] of [
        [attendanceExportSql, attendanceFunction, 'record_attendance_report_export(uuid, timestamptz, timestamptz, text, integer)'],
        [visitorExportSql, visitorFunction, 'record_visitor_report_export(text, timestamptz, timestamptz, integer)']
    ]) {
        assert.match(block, /SECURITY DEFINER/);
        assert.match(block, /SET search_path TO ''/);
        assert.ok(source.includes('REVOKE ALL ON FUNCTION public.' + signature));
        assert.ok(source.includes('FROM PUBLIC, anon, authenticated, service_role'));
        assert.ok(source.includes('GRANT EXECUTE ON FUNCTION public.' + signature));
        assert.ok(source.includes('TO authenticated'));
    }

    assert.doesNotMatch(attendanceExportSql + visitorExportSql, /visitor_name|visitor_email|visitor_phone|display_name|operational_note/i);
});

test('runtime fixtures apply export audit migrations and assert export events', () => {
    const attendanceRuntime = read('tests/attendance-checkin.runtime.sql');
    const visitorRuntime = read('tests/church-visitor-management.runtime.sql');

    assert.ok(attendanceRuntime.includes('\\i supabase/migrations/20261217083200_add_attendance_report_export_audit.sql'));
    assert.ok(attendanceRuntime.includes('public.record_attendance_report_export'));
    assert.ok(attendanceRuntime.includes('private.church_report_export_audit_log'));

    assert.ok(visitorRuntime.includes('\\i supabase/migrations/20261217083300_add_visitor_report_export_audit.sql'));
    assert.ok(visitorRuntime.includes("public.record_visitor_report_export('visitor_followup'"));
    assert.ok(visitorRuntime.includes("public.record_visitor_report_export('my_visitor_followup'"));
    assert.ok(visitorRuntime.includes('Unassigned member was incorrectly allowed to access the worker report'));
    assert.ok(visitorRuntime.includes('Unassigned member was incorrectly allowed to audit/export the worker report'));
    assert.ok(visitorRuntime.includes('An unauthorised worker export was recorded in the audit log'));
    assert.ok(visitorRuntime.includes('Visitor and worker aggregate export metadata was not audited'));
});

test('shared reporting browser module parses and report UI ids are unique on each page', () => {
    assert.doesNotThrow(() => new Function(reportingClient));

    for (const [page, ids] of [
        [attendancePage, [
            'attendance-report-section','attendance-report-from','attendance-report-to',
            'attendance-report-time-zone','attendance-report-session-type',
            'attendance-report-generate','attendance-report-export','attendance-report-metrics'
        ]],
        [visitorsPage, [
            'visitor-report-workspace','visitor-report-heading','visitor-report-from',
            'visitor-report-to','visitor-report-time-zone','visitor-report-generate',
            'visitor-report-export','visitor-report-metrics'
        ]]
    ]) {
        for (const id of ids) {
            const count = page.split('id="' + id + '"').length - 1;
            assert.equal(count, 1, 'expected exactly one element id: ' + id);
        }
    }
});

test('CSV cells neutralise spreadsheet formulas while preserving normal CSV escaping', () => {
    const start = reportingClient.indexOf('    function csvCell(value) {');
    const end = reportingClient.indexOf('\\n    function createCsvBlob', start);
    assert.ok(start >= 0 && end > start, 'Could not locate csvCell implementation.');
    const csvCell = new Function(reportingClient.slice(start, end) + '\\nreturn csvCell;')();

    for (const value of ['=1+1', '+SUM(A1:A2)', '-1+2', '@SUM(A1:A2)', '  =cmd|\' /C calc']) {
        assert.equal(csvCell(value), "'" + value, 'formula-like cell was not neutralised: ' + value);
    }
    assert.equal(csvCell('BelieversMeet Church'), 'BelieversMeet Church');
    assert.equal(csvCell('Church, Main Campus'), '"Church, Main Campus"');
    assert.equal(csvCell('"Welcome"'), '"""Welcome"""');
});
