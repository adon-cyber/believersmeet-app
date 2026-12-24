'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const page = read('attendance.html');
const attendance = read('js/attendance.js');
const queue = read('js/offline-attendance-queue.js');

test('the offline queue remains disabled by default and the panel stays hidden', () => {
    assert.match(queue, /BM_FEATURE_FLAGS\?\.offlineAttendanceQueue === true/);
    assert.match(queue, /get\('bm-offline-attendance-queue'\) === '1'/);
    assert.match(page, /id="attendance-offline-queue-panel" class="hidden/);
    assert.match(page, /This controlled feature remains off by default/);
});

test('authorized managers can enable the controlled queue without editing the URL manually', () => {
    assert.match(page, /id="attendance-offline-opt-in"/);
    assert.match(page, /id="attendance-offline-enable-button"/);
    assert.match(page, /Enable offline mode/);
    assert.match(page, /js\/attendance\.js\?v=20261224-offline-opt-in-v1/);
    assert.match(attendance, /attendance-offline-enable-button/);
    assert.match(attendance, /function enableOfflineAttendanceMode\(\)/);
    assert.match(attendance, /url\.searchParams\.set\('bm-offline-attendance-queue', '1'\)/);
    assert.match(attendance, /classList\.toggle\('hidden', offlineQueueEnabled\)/);
});

test('staff receive a three-step guide for preparing, marking and reconnecting', () => {
    for (const text of [
        'Before disconnecting',
        'While offline',
        'After reconnecting',
        'open this attendance page',
        'same account',
        'server-confirmed result'
    ]) assert.ok(page.includes(text), 'missing offline instruction: ' + text);
    assert.match(page, /A local save is not yet a church attendance record/);
});

test('the live queue summary distinguishes waiting, syncing, review and confirmed items', () => {
    assert.match(queue, /const queued = operations\.filter\(item => item\.localState === 'queued'\)\.length/);
    assert.match(queue, /const syncingCount = operations\.filter\(item => item\.localState === 'syncing'\)\.length/);
    assert.match(queue, /const attention = operations\.filter\(item => item\.localState === 'needs_attention'\)\.length/);
    assert.match(queue, /const synced = operations\.filter\(item => item\.localState === 'synced'\)\.length/);
    for (const label of [
        'waiting to sync',
        ' syncing',
        'need review — not recorded',
        'confirmed by the server'
    ]) assert.ok(queue.includes(label), 'missing queue status label: ' + label);
});

test('retry-all stays disabled while offline, when nothing is queued, or while syncing', () => {
    assert.match(queue, /const retryable = queued > 0/);
    assert.match(queue, /retryButton\.disabled = !navigator\.onLine \|\| !retryable \|\| state\.syncing/);
});

test('the controlled queue continues to use its existing owner-bound idempotent RPC', () => {
    assert.match(queue, /state\.client\.rpc\('attendance_sync_first_mark'/);
    assert.match(queue, /p_operation_id: operation\.operationId/);
    assert.match(queue, /p_profile_id: operation\.targetProfileId/);
    assert.match(queue, /await serverAccountIsCurrent\(\)/);
    assert.match(queue, /localState = 'needs_attention'/);
    assert.match(attendance, /await window\.BMOfflineAttendanceQueue\.enqueue\(/);
});

test('the local operation record still contains no member names, contact details or sensitive data', () => {
    const start = queue.indexOf('const operation = {');
    const end = queue.indexOf('const lockKey = targetLockKey(operation);', start);
    assert.ok(start >= 0 && end > start, 'local operation record exists');
    const record = queue.slice(start, end);
    assert.doesNotMatch(record, /display_name|full_name|phone|email|roster|group_name|qr|token|payment|financial|reason/i);
});

test('attendance page and offline queue controller parse as JavaScript', () => {
    assert.doesNotThrow(() => new vm.Script(queue));
    assert.doesNotThrow(() => new vm.Script(attendance));
});
