'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

const page = read('attendance.html');
const client = read('js/attendance.js');

function section(startMarker, endMarker) {
    const start = client.indexOf(startMarker);
    const end = client.indexOf(endMarker, start + startMarker.length);

    assert.ok(start >= 0, 'Missing source section: ' + startMarker);
    assert.ok(end > start, 'Missing end marker: ' + endMarker);

    return client.slice(start, end);
}

test('manual attendance corrections enforce the database 8–500 character reason limit', () => {
    const handler = section(
        'async function handleRosterClick',
        'async function saveVisitorCount'
    );

    assert.ok(handler.includes('8–500 characters'));
    assert.ok(handler.includes('reason = reason.trim()'));
    assert.ok(handler.includes('reason.length < 8 || reason.length > 500'));

    const validation = handler.indexOf('reason.length < 8 || reason.length > 500');
    const save = handler.indexOf("callRpc('attendance_mark_member'");

    assert.ok(validation >= 0 && save > validation,
        'Correction reason must be validated before the attendance RPC.');
});

test('anonymous visitor-count notes enforce 8–500 characters before saving', () => {
    const handler = section(
        'async function saveVisitorCount',
        'async function setSelectedSessionStatus'
    );

    assert.ok(page.includes('minlength="8"'));
    assert.ok(page.includes('maxlength="500"'));
    assert.ok(page.includes('Reason / session note (8–500 characters)'));
    assert.ok(handler.includes('reason.length < 8 || reason.length > 500'));

    const validation = handler.indexOf('reason.length < 8 || reason.length > 500');
    const save = handler.indexOf("callRpc('attendance_set_visitor_count'");

    assert.ok(validation >= 0 && save > validation,
        'Visitor note must be validated before the attendance RPC.');
});

test('QR issuance displays expiry and uses the server-issued check-in URL', () => {
    const handler = section(
        'async function issueCheckinCode',
        'async function copyCheckinLink'
    );

    assert.ok(handler.includes("callRpc('attendance_issue_checkin_code'"));
    assert.ok(handler.includes('row.checkin_url_path'));
    assert.ok(handler.includes('new URL(row.checkin_url_path'));
    assert.ok(handler.includes('row.expires_at'));
    assert.ok(handler.includes('latestCheckinUrl'));
});

test('self check-in handles success and duplicates without direct attendance-table access', () => {
    const handler = section(
        'async function submitSelfCheckin',
        'async function loadMyHistory'
    );

    assert.ok(handler.includes("callRpc('attendance_self_checkin'"));
    assert.ok(handler.includes("'already_checked_in'"));
    assert.ok(handler.includes("'checked_in'"));

    assert.doesNotMatch(
        client,
        /\.from\(\s*['"]church_attendance_(schedules|sessions|records|audit_log)['"]/
    );
    assert.doesNotMatch(client, /SUPABASE_SERVICE_ROLE_KEY|service_role/i);
});

test('QR credentials are removed from the browser address before self check-in', () => {
    const initialize = section(
        'async function initialize()',
        'function wireEvents()'
    );

    const cleanUrl = initialize.indexOf('window.history.replaceState');
    const submit = initialize.indexOf('await submitSelfCheckin(sessionFromLink, codeFromLink)');

    assert.ok(cleanUrl >= 0 && submit > cleanUrl);
});