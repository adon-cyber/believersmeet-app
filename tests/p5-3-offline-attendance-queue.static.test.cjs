'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const page = read('attendance.html');
const attendance = read('js/attendance.js');
const queue = read('js/offline-attendance-queue.js');
const worker = read('service-worker.js');

test('P5.3 queue is opt-in and off by default', () => {
    assert.match(queue, /BM_FEATURE_FLAGS\?\.offlineAttendanceQueue === true/);
    assert.match(queue, /bm-offline-attendance-queue/);
    assert.match(queue, /get\('bm-offline-attendance-queue'\) === '1'/);
    assert.match(page, /id="attendance-offline-queue-panel" class="hidden/);
});

test('authorized managers can enable the experimental queue without editing the page URL manually', () => {
    assert.match(page, /id="attendance-offline-opt-in"/);
    assert.match(page, /id="attendance-offline-enable-button"/);
    assert.match(page, /Enable offline mode/);
    assert.match(attendance, /attendance-offline-enable-button/);
    assert.match(attendance, /function enableOfflineAttendanceMode\(\)/);
    assert.match(attendance, /url\.searchParams\.set\('bm-offline-attendance-queue', '1'\)/);
    assert.match(attendance, /classList\.toggle\('hidden', offlineQueueEnabled\)/);
    assert.match(queue, /get\('bm-offline-attendance-queue'\) === '1'/);
});

test('the attendance page loads the queue adapter before the attendance controller', () => {
    const adapter = page.indexOf('js/offline-attendance-queue.js');
    const controller = page.indexOf('js/attendance.js?v=20261218-session-dropdown-v1');
    assert.ok(adapter >= 0, 'queue adapter is included');
    assert.ok(controller > adapter, 'queue adapter is loaded first');
    assert.ok(page.includes('attendance-offline-queue-message'));
    assert.ok(page.includes('attendance-offline-queue-list'));
    assert.ok(page.includes('attendance-offline-queue-retry-all'));
});

test('queue persistence uses IndexedDB with the three documented stores and no Cache Storage', () => {
    for (const store of ['attendance_ops', 'active_target_locks', 'sync_lease']) {
        assert.ok(queue.includes(store), 'missing IndexedDB store: ' + store);
    }
    assert.match(queue, /indexedDB\.open\(DB_NAME, DB_VERSION\)/);
    assert.match(queue, /createIndex\('byOwner'/);
    assert.doesNotMatch(queue, /localStorage|sessionStorage|caches\.|CacheStorage|serviceWorker|syncManager|PeriodicSync/);
    assert.doesNotMatch(worker, /attendance_ops|active_target_locks|sync_lease|offline-attendance-queue/i);
});

test('only minimal UUID/status/timestamp operation fields are persisted', () => {
    const start = queue.indexOf('const operation = {');
    const end = queue.indexOf('const lockKey = targetLockKey(operation);', start);
    assert.ok(start >= 0 && end > start, 'operation record declaration exists');
    const record = queue.slice(start, end);
    for (const field of [
        'operationId', 'operationType', 'payloadVersion', 'ownerUserId',
        'expectedChurchId', 'sessionId', 'targetProfileId',
        'attendanceStatus', 'clientCreatedAt', 'localState',
        'createdAt', 'updatedAt', 'attemptCount', 'nextAttemptAt',
        'lastResultCode', 'syncedAt'
    ]) assert.ok(record.includes(field), 'missing permitted field ' + field);
    assert.doesNotMatch(record, /display_name|full_name|phone|email|roster|group_name|qr|token|payment|financial|reason/i);
});

test('enqueuing an operation and its duplicate-target lock share one read/write transaction', () => {
    assert.match(queue, /runTransaction\(\[OPS_STORE, LOCKS_STORE\], 'readwrite'/);
    assert.match(queue, /tx\.objectStore\(OPS_STORE\)\.add\(operation\)/);
    assert.match(queue, /locks\.add\(\{/);
    assert.match(queue, /await runTransaction\(\[OPS_STORE, LOCKS_STORE\], 'readwrite'/);
    assert.match(queue, /await render\(\);\s*return operation;/);
    assert.match(attendance, /await window\.BMOfflineAttendanceQueue\.enqueue\(/);
    assert.match(attendance, /Saved on this device — not synced/);
});

test('offline marks are limited to first-time manual attendance and never corrections', () => {
    assert.match(attendance, /if \(navigator\.onLine === false\)/);
    assert.match(attendance, /if \(previous !== 'not_marked'\)/);
    assert.match(attendance, /Corrections to existing attendance cannot be queued offline/);
    assert.match(attendance, /selectedSession\.status === 'cancelled'/);
    assert.match(attendance, /attendance_mark_member/);
    assert.match(queue, /attendance_first_mark_v1/);
    assert.match(queue, /attendance_sync_first_mark/);
});

test('offline queue ownership uses the cached Supabase session only as a local guard', () => {
    const cachedStart = queue.indexOf('async function getCachedSessionUserId()');
    const verifiedStart = queue.indexOf('async function getVerifiedUserId()', cachedStart);
    const cachedBlock = queue.slice(cachedStart, verifiedStart);
    assert.ok(cachedBlock.includes('state.client?.auth?.getSession'));
    assert.ok(!cachedBlock.includes('.auth.getUser()'));
    assert.ok(queue.includes('async function accountIsCurrent()'));
    assert.ok(queue.includes('getCachedSessionUserId()'));
    assert.ok(queue.includes('state.accountMatches = Boolean(userId && userId === state.ownerUserId)'));

    const enqueueStart = queue.indexOf('async function enqueue(');
    const enqueueEnd = queue.indexOf('async function acquireLease(', enqueueStart);
    const enqueueBlock = queue.slice(enqueueStart, enqueueEnd);
    assert.ok(enqueueBlock.includes('await accountIsCurrent()'));
    assert.ok(!enqueueBlock.includes('serverAccountIsCurrent()'));
});

test('online sync requires server-verified identity before sending each attendance RPC', () => {
    assert.ok(queue.includes('async function getVerifiedUserId()'));
    assert.ok(queue.includes('state.client?.auth?.getUser'));
    assert.ok(queue.includes('async function serverAccountIsCurrent()'));
    assert.ok(queue.includes('getVerifiedUserId()'));
    assert.ok(queue.includes("document.visibilityState !== 'visible'"));
    assert.ok(queue.includes('navigator.onLine === false'));
    assert.ok(queue.includes('onAuthStateChange'));
    assert.ok(queue.includes('queueMicrotask(() => {'));

    const syncStart = queue.indexOf('async function syncNow(');
    const syncEnd = queue.indexOf('async function discard(', syncStart);
    const syncBlock = queue.slice(syncStart, syncEnd);
    const firstRpc = syncBlock.indexOf("state.client.rpc('attendance_sync_first_mark'");
    assert.ok(firstRpc > 0, 'sync RPC is present');
    const serverChecks = [...syncBlock.matchAll(/await serverAccountIsCurrent\(\)/g)];
    assert.ok(serverChecks.length >= 3, 'server identity is rechecked before and during delivery');
    assert.ok(serverChecks.every(match => match.index < firstRpc),
        'server account verification must run before the attendance RPC');
    assert.ok(!queue.includes('navigator.serviceWorker'));
    assert.ok(!queue.includes('registration.sync'));
    assert.ok(!queue.includes('syncManager'));
});
test('retries preserve the same operation UUID, timestamp and immutable payload', () => {
    for (const field of [
        'p_operation_id: operation.operationId',
        'p_session_id: operation.sessionId',
        'p_expected_church_id: operation.expectedChurchId',
        'p_profile_id: operation.targetProfileId',
        'p_status: operation.attendanceStatus',
        'p_client_created_at: operation.clientCreatedAt'
    ]) assert.ok(queue.includes(field), 'missing RPC field ' + field);
    assert.match(queue, /function transientRetry\(operation/);
    assert.match(queue, /operation\.nextAttemptAt = new Date\(Date\.now\(\) \+ retryDelay/);
});

test('a replayed original conflict or rejection is never reported as synced', () => {
    assert.match(queue, /result\.original_result/);
    assert.match(queue, /const terminalStatus = result\?\.status === 'applied'/);
    assert.match(queue, /terminalStatus === 'conflict' \|\| terminalStatus === 'rejected'/);
    assert.match(queue, /localState = 'needs_attention'/);
    assert.match(queue, /not recorded in church attendance/);
});

test('account-scoped discard verifies ownership and releases only that item lock', () => {
    assert.match(queue, /async function discard\(operationId\)/);
    assert.match(queue, /state\.onDiscard\(operation\)/);
    assert.match(attendance, /button\.textContent = 'Saved locally'/);
    assert.match(attendance, /button\.textContent = 'Save'/);
    assert.match(queue, /operation\.ownerUserId !== state\.ownerUserId/);
    assert.match(queue, /operations\.delete\(operationId\)/);
    assert.match(queue, /lockLookup\.result\?\.operationId === operationId/);
    assert.match(queue, /Discard this offline attendance mark from this device/);
});

test('visible UI distinguishes local pending marks from server-confirmed records', () => {
    assert.match(queue, /Saved on this device — not synced/);
    assert.match(queue, /Synced to church records/);
    assert.match(queue, /Needs attention — not recorded/);
    assert.match(attendance, /not yet part of church attendance records/);
    assert.match(page, /all financial actions remain online-only/);
});

test('service-worker public-shell cache allow-list remains unchanged', () => {
    assert.match(worker, /cache\.addAll\(\[OFFLINE_URL, ICON_URL\]\)/);
    assert.match(worker, /if \(request\.method !== 'GET'\) return/);
    assert.match(worker, /if \(url\.origin !== self\.location\.origin\) return/);
    const cachedAssets = worker.split('cache.addAll([')[1]?.split('])')[0] || '';
    assert.doesNotMatch(cachedAssets, /attendance|profiles|roster|giving/i);
    assert.ok(!worker.includes('cache.put(request, response'));
});
