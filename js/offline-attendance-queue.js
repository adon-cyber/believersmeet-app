/* P5.3 — browser-local first-time attendance queue.
 * IndexedDB is the only persistence layer. This module never caches data or
 * synchronizes from a service worker. Server authorization remains authoritative.
 */
(() => {
    'use strict';

    const DB_NAME = 'believersmeet-offline';
    const DB_VERSION = 1;
    const OPS_STORE = 'attendance_ops';
    const LOCKS_STORE = 'active_target_locks';
    const LEASE_STORE = 'sync_lease';
    const LEASE_KEY = 'attendance';
    const LEASE_MS = 60000;
    const RETRY_BASE_MS = 1500;
    const RETRY_MAX_MS = 300000;
    const ALLOWED_STATUSES = new Set(['present', 'late', 'excused', 'absent']);
    const ALLOWED_RESULT_CODES = new Set([
        'operation_id_reused',
        'attendance_already_exists',
        'session_not_found',
        'not_authorized',
        'church_scope_mismatch',
        'target_not_eligible',
        'session_not_replayable',
        'outside_sync_window',
        'outside_session_lifecycle',
        'server_rejected',
        'unexpected_response'
    ]);

    const state = {
        db: null,
        client: null,
        ownerUserId: null,
        expectedChurchId: null,
        enabled: false,
        available: false,
        syncing: false,
        leaseToken: null,
        showFeedback: null,
        onSynced: null,
        onDiscard: null,
        initialized: false,
        accountMatches: true,
        authSubscription: null
    };

    const byId = id => document.getElementById(id);

    function isFeatureEnabled() {
        if (window.BM_FEATURE_FLAGS?.offlineAttendanceQueue === true) return true;
        try {
            return new URLSearchParams(window.location.search)
                .get('bm-offline-attendance-queue') === '1';
        } catch (_) {
            return false;
        }
    }

    function safeCode(value) {
        const code = String(value || '');
        return ALLOWED_RESULT_CODES.has(code) ? code : 'server_rejected';
    }

    function escapeHTML(value) {
        return String(value ?? '').replace(/[&<>"']/g, character => ({
            '&': '&amp;',
            '<': '&lt;',
            '>': '&gt;',
            '"': '&quot;',
            "'": '&#39;'
        }[character]));
    }

    function makeUuid() {
        if (window.crypto?.randomUUID) return window.crypto.randomUUID();
        if (!window.crypto?.getRandomValues) {
            throw new Error('Secure UUID generation is unavailable in this browser.');
        }
        const bytes = new Uint8Array(16);
        window.crypto.getRandomValues(bytes);
        bytes[6] = (bytes[6] & 0x0f) | 0x40;
        bytes[8] = (bytes[8] & 0x3f) | 0x80;
        const hex = Array.from(bytes, value => value.toString(16).padStart(2, '0'));
        return [
            hex.slice(0, 4).join(''),
            hex.slice(4, 6).join(''),
            hex.slice(6, 8).join(''),
            hex.slice(8, 10).join(''),
            hex.slice(10, 16).join('')
        ].join('-');
    }

    function openDatabase() {
        return new Promise((resolve, reject) => {
            if (!('indexedDB' in window)) {
                reject(new Error('IndexedDB is not available in this browser.'));
                return;
            }

            let request;
            try {
                request = window.indexedDB.open(DB_NAME, DB_VERSION);
            } catch (_) {
                reject(new Error('This browser blocked local attendance storage.'));
                return;
            }

            request.onupgradeneeded = () => {
                const db = request.result;
                if (!db.objectStoreNames.contains(OPS_STORE)) {
                    const operations = db.createObjectStore(OPS_STORE, { keyPath: 'operationId' });
                    operations.createIndex('byOwner', 'ownerUserId', { unique: false });
                    operations.createIndex('byCreated', ['ownerUserId', 'createdAt'], { unique: false });
                    operations.createIndex('byOwnerSession', ['ownerUserId', 'sessionId', 'createdAt'], { unique: false });
                }
                if (!db.objectStoreNames.contains(LOCKS_STORE)) {
                    const locks = db.createObjectStore(LOCKS_STORE, { keyPath: 'lockKey' });
                    locks.createIndex('byOwner', 'ownerUserId', { unique: false });
                }
                if (!db.objectStoreNames.contains(LEASE_STORE)) {
                    db.createObjectStore(LEASE_STORE, { keyPath: 'key' });
                }
            };

            request.onsuccess = () => {
                const db = request.result;
                db.onversionchange = () => db.close();
                resolve(db);
            };
            request.onerror = () => reject(new Error('This browser could not open local attendance storage.'));
            request.onblocked = () => reject(new Error('Close other BelieversMeet tabs to finish setting up local attendance storage.'));
        });
    }

    function runTransaction(storeNames, mode, handler) {
        return new Promise((resolve, reject) => {
            let tx;
            let value;
            let explicitError = null;
            try {
                tx = state.db.transaction(storeNames, mode);
            } catch (_) {
                reject(new Error('Local attendance storage is unavailable.'));
                return;
            }

            const fail = error => {
                explicitError = error instanceof Error ? error : new Error('Local attendance storage operation failed.');
                try { tx.abort(); } catch (_) {}
            };

            tx.oncomplete = () => explicitError ? reject(explicitError) : resolve(value);
            tx.onerror = () => reject(explicitError || new Error('Local attendance storage transaction failed.'));
            tx.onabort = () => reject(explicitError || new Error('Local attendance storage transaction was not completed.'));

            try {
                handler(tx, result => { value = result; }, fail);
            } catch (_) {
                fail(new Error('Local attendance storage operation failed.'));
            }
        });
    }

    // getSession reads the Supabase client's persisted browser session. This is
    // only a local queue-owner guard; it is never used to authorize attendance.
    async function getCachedSessionUserId() {
        if (!state.client?.auth?.getSession) return null;
        try {
            const { data, error } = await state.client.auth.getSession();
            if (error) return null;
            return data?.session?.user?.id || null;
        } catch (_) {
            return null;
        }
    }

    // getUser contacts Supabase Auth. Require this server-confirmed identity
    // before any queued attendance operation is sent to the database.
    async function getVerifiedUserId() {
        if (!state.client?.auth?.getUser) return null;
        try {
            const { data, error } = await state.client.auth.getUser();
            if (error) return null;
            return data?.user?.id || null;
        } catch (_) {
            return null;
        }
    }

    async function accountIsCurrent() {
        const userId = await getCachedSessionUserId();
        state.accountMatches = Boolean(userId && userId === state.ownerUserId);
        return state.accountMatches;
    }

    async function serverAccountIsCurrent() {
        const userId = await getVerifiedUserId();
        return Boolean(userId && userId === state.ownerUserId);
    }

    function isUuid(value) {
        return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(String(value || ''));
    }

    function targetLockKey(operation) {
        return [
            operation.ownerUserId,
            operation.sessionId,
            operation.targetProfileId
        ].join('|');
    }

    async function listOwnerOperations() {
        return runTransaction([OPS_STORE], 'readonly', (tx, set, fail) => {
            const request = tx.objectStore(OPS_STORE).index('byOwner').getAll(state.ownerUserId);
            request.onsuccess = () => set(Array.isArray(request.result) ? request.result : []);
            request.onerror = () => fail(new Error('Could not read the pending attendance queue.'));
        });
    }

    async function saveOperation(operation) {
        return runTransaction([OPS_STORE], 'readwrite', (tx, set, fail) => {
            tx.objectStore(OPS_STORE).put(operation);
            set(true);
        });
    }

    async function enqueue(operationInput) {
        if (!state.enabled || !state.available || !state.db) {
            throw new Error('Offline attendance storage is not enabled on this page.');
        }
        if (!await accountIsCurrent()) {
            throw new Error('Sign back into the account that opened this attendance workspace before saving offline marks.');
        }
        if (navigator.onLine !== false) {
            throw new Error('Your device appears to be online. Save attendance normally while connected.');
        }
        if (!state.expectedChurchId || operationInput.expectedChurchId !== state.expectedChurchId) {
            throw new Error('The selected session is outside the current church workspace.');
        }
        if (!isUuid(operationInput.expectedChurchId) ||
            !isUuid(operationInput.sessionId) ||
            !isUuid(operationInput.targetProfileId) ||
            !ALLOWED_STATUSES.has(operationInput.attendanceStatus)) {
            throw new Error('Choose an eligible member and a valid first-time attendance status.');
        }

        const createdAt = new Date().toISOString();
        const operation = {
            operationId: makeUuid(),
            operationType: 'attendance_first_mark_v1',
            payloadVersion: 1,
            ownerUserId: state.ownerUserId,
            expectedChurchId: operationInput.expectedChurchId,
            sessionId: operationInput.sessionId,
            targetProfileId: operationInput.targetProfileId,
            attendanceStatus: operationInput.attendanceStatus,
            clientCreatedAt: createdAt,
            localState: 'queued',
            createdAt,
            updatedAt: createdAt,
            attemptCount: 0,
            nextAttemptAt: createdAt,
            lastResultCode: null,
            syncedAt: null
        };
        const lockKey = targetLockKey(operation);

        await runTransaction([OPS_STORE, LOCKS_STORE], 'readwrite', (tx, set, fail) => {
            const locks = tx.objectStore(LOCKS_STORE);
            const lookup = locks.get(lockKey);
            lookup.onsuccess = () => {
                if (lookup.result) {
                    fail(new Error('A local attendance mark already exists for this member and session. Review or discard that item before creating another.'));
                    return;
                }
                tx.objectStore(OPS_STORE).add(operation);
                locks.add({
                    lockKey,
                    ownerUserId: state.ownerUserId,
                    sessionId: operation.sessionId,
                    targetProfileId: operation.targetProfileId,
                    operationId: operation.operationId,
                    createdAt
                });
                set(operation);
            };
            lookup.onerror = () => fail(new Error('Could not check for a duplicate local attendance mark.'));
        });

        await render();
        return operation;
    }

    async function acquireLease() {
        const token = makeUuid();
        const now = Date.now();
        const acquired = await runTransaction([LEASE_STORE], 'readwrite', (tx, set, fail) => {
            const store = tx.objectStore(LEASE_STORE);
            const request = store.get(LEASE_KEY);
            request.onsuccess = () => {
                const current = request.result;
                if (current && Number(current.expiresAt) > now) {
                    set(null);
                    return;
                }
                store.put({
                    key: LEASE_KEY,
                    ownerUserId: state.ownerUserId,
                    token,
                    expiresAt: now + LEASE_MS
                });
                set(token);
            };
            request.onerror = () => fail(new Error('Could not coordinate attendance sync across tabs.'));
        });
        state.leaseToken = acquired;
        return acquired;
    }

    async function releaseLease() {
        const token = state.leaseToken;
        state.leaseToken = null;
        if (!token || !state.db) return;
        try {
            await runTransaction([LEASE_STORE], 'readwrite', (tx, set, fail) => {
                const store = tx.objectStore(LEASE_STORE);
                const request = store.get(LEASE_KEY);
                request.onsuccess = () => {
                    if (request.result?.token === token) store.delete(LEASE_KEY);
                    set(true);
                };
                request.onerror = () => fail(new Error('Could not release the attendance sync lease.'));
            });
        } catch (_) {
            // The lease expires automatically if this tab cannot release it.
        }
    }

    async function recoverInterruptedOperations() {
        const operations = await listOwnerOperations();
        const now = new Date().toISOString();
        for (const operation of operations) {
            if (operation.localState === 'syncing') {
                operation.localState = 'queued';
                operation.updatedAt = now;
                await saveOperation(operation);
            }
        }
    }

    async function updateOperationAndMaybeUnlock(operation, unlockTarget) {
        const now = new Date().toISOString();
        operation.updatedAt = now;
        await runTransaction(
            unlockTarget ? [OPS_STORE, LOCKS_STORE] : [OPS_STORE],
            'readwrite',
            (tx, set, fail) => {
                tx.objectStore(OPS_STORE).put(operation);
                if (unlockTarget) {
                    const lockKey = targetLockKey(operation);
                    const locks = tx.objectStore(LOCKS_STORE);
                    const request = locks.get(lockKey);
                    request.onsuccess = () => {
                        if (request.result?.operationId === operation.operationId) locks.delete(lockKey);
                        set(true);
                    };
                    request.onerror = () => fail(new Error('Could not release a completed attendance target lock.'));
                } else {
                    set(true);
                }
            }
        );
    }

    function retryDelay(attemptCount) {
        const exponent = Math.min(Math.max(Number(attemptCount) || 1, 1), 8);
        return Math.min(RETRY_MAX_MS, RETRY_BASE_MS * (2 ** exponent));
    }

    function transientRetry(operation, resultCode) {
        operation.localState = 'queued';
        operation.lastResultCode = safeCode(resultCode || 'unexpected_response');
        operation.nextAttemptAt = new Date(Date.now() + retryDelay(operation.attemptCount)).toISOString();
    }

    function showServerNeedsAttention(operation, status, code) {
        operation.localState = 'needs_attention';
        operation.lastResultCode = safeCode(code || (status === 'conflict' ? 'attendance_already_exists' : 'server_rejected'));
        operation.nextAttemptAt = null;
    }

    async function syncNow() {
        if (!state.enabled || !state.available || !state.db || state.syncing) return;
        if (!document.visibilityState || document.visibilityState !== 'visible') return;
        if (navigator.onLine === false) {
            await render();
            return;
        }
        if (!await accountIsCurrent()) {
            await render();
            return;
        }
        if (!await serverAccountIsCurrent()) {
            state.showFeedback?.('The signed-in account could not be verified with the server. Pending marks remain on this device and were not sent.', 'error');
            await render();
            return;
        }

        let token = null;
        try {
            token = await acquireLease();
        } catch (_) {
            state.showFeedback?.('Local attendance storage could not coordinate a safe sync. Your pending marks remain on this device.', 'error');
            await render();
            return;
        }
        if (!token) {
            await render();
            return;
        }

        state.syncing = true;
        try {
            await recoverInterruptedOperations();
            const operations = (await listOwnerOperations()).sort((a, b) =>
                String(a.createdAt).localeCompare(String(b.createdAt))
            );
            const blockedSessions = new Set();

            for (const operation of operations) {
                if (operation.localState !== 'queued' || blockedSessions.has(operation.sessionId)) continue;
                if (operation.nextAttemptAt && new Date(operation.nextAttemptAt).getTime() > Date.now()) {
                    // Preserve FIFO delivery within this session while an earlier
                    // operation is waiting for its bounded retry window.
                    blockedSessions.add(operation.sessionId);
                    continue;
                }
                if (navigator.onLine === false || document.visibilityState !== 'visible') break;
                if (!await accountIsCurrent()) break;
                if (!await serverAccountIsCurrent()) {
                    state.showFeedback?.('The signed-in account could not be verified with the server. Pending marks remain on this device and were not sent.', 'error');
                    break;
                }

                operation.localState = 'syncing';
                operation.attemptCount = Number(operation.attemptCount || 0) + 1;
                operation.updatedAt = new Date().toISOString();
                await saveOperation(operation);

                // Recheck after the IndexedDB write so an account switch during
                // that await pauses delivery before the RPC is started.
                if (!state.accountMatches ||
                    !await accountIsCurrent() ||
                    !await serverAccountIsCurrent()) {
                    operation.localState = 'queued';
                    operation.nextAttemptAt = new Date().toISOString();
                    await saveOperation(operation);
                    break;
                }

                let data;
                let rpcError = null;
                try {
                    const rpcRequest = state.client.rpc('attendance_sync_first_mark', {
                        p_operation_id: operation.operationId,
                        p_session_id: operation.sessionId,
                        p_expected_church_id: operation.expectedChurchId,
                        p_profile_id: operation.targetProfileId,
                        p_status: operation.attendanceStatus,
                        p_client_created_at: operation.clientCreatedAt
                    });
                    const response = await rpcRequest;
                    data = response?.data;
                    rpcError = response?.error || null;
                } catch (_) {
                    rpcError = { code: 'network_error' };
                }

                if (rpcError) {
                    const errorCode = String(rpcError.code || '').toUpperCase();
                    if (['42501', '22023', '55000'].includes(errorCode)) {
                        showServerNeedsAttention(operation, 'rejected', 'server_rejected');
                        await updateOperationAndMaybeUnlock(operation, false);
                        blockedSessions.add(operation.sessionId);
                    } else {
                        transientRetry(operation, 'unexpected_response');
                        await updateOperationAndMaybeUnlock(operation, false);
                        blockedSessions.add(operation.sessionId);
                        if (navigator.onLine === false) break;
                    }
                    continue;
                }

                const result = Array.isArray(data) ? data[0] : data;
                // P5.2 returns the stored result inside already_applied. A prior
                // conflict is NOT a successful attendance mark and must stay visible.
                const storedResult = result?.status === 'already_applied'
                    ? result.original_result
                    : result;
                const terminalStatus = result?.status === 'applied'
                    ? 'applied'
                    : result?.status === 'already_applied'
                        ? storedResult?.status
                        : result?.status;

                if (terminalStatus === 'applied') {
                    operation.localState = 'synced';
                    operation.lastResultCode = result.status;
                    operation.syncedAt = new Date().toISOString();
                    operation.nextAttemptAt = null;
                    await updateOperationAndMaybeUnlock(operation, true);
                    if (typeof state.onSynced === 'function') {
                        try { await state.onSynced(); } catch (_) {}
                    }
                } else if (terminalStatus === 'conflict' || terminalStatus === 'rejected') {
                    showServerNeedsAttention(operation, terminalStatus, storedResult?.code || result?.code);
                    await updateOperationAndMaybeUnlock(operation, false);
                    blockedSessions.add(operation.sessionId);
                } else {
                    transientRetry(operation, 'unexpected_response');
                    await updateOperationAndMaybeUnlock(operation, false);
                    blockedSessions.add(operation.sessionId);
                }
            }
        } catch (_) {
            state.showFeedback?.('Offline attendance could not sync. Your pending marks remain on this device.', 'error');
        } finally {
            await releaseLease();
            state.syncing = false;
            await render();
        }
    }

    async function discard(operationId) {
        if (!await accountIsCurrent()) {
            throw new Error('Only the account that created this offline mark can discard it.');
        }
        await runTransaction([OPS_STORE, LOCKS_STORE], 'readwrite', (tx, set, fail) => {
            const operations = tx.objectStore(OPS_STORE);
            const lookup = operations.get(operationId);
            lookup.onsuccess = () => {
                const operation = lookup.result;
                if (!operation || operation.ownerUserId !== state.ownerUserId) {
                    fail(new Error('That offline attendance item is not available to this account.'));
                    return;
                }
                if (operation.localState === 'syncing') {
                    fail(new Error('This item is currently syncing. Try again when sync has finished.'));
                    return;
                }
                operations.delete(operationId);
                const locks = tx.objectStore(LOCKS_STORE);
                const lockKey = targetLockKey(operation);
                const lockLookup = locks.get(lockKey);
                lockLookup.onsuccess = () => {
                    if (lockLookup.result?.operationId === operationId) locks.delete(lockKey);
                    set(true);
                };
                lockLookup.onerror = () => fail(new Error('Could not release the local attendance target lock.'));
            };
            lookup.onerror = () => fail(new Error('Could not find that local attendance item.'));
        });
        await render();
        if (typeof state.onDiscard === 'function') {
            try { state.onDiscard(operation); } catch (_) {}
        }
    }

    function friendlyState(operation) {
        if (operation.localState === 'synced') return 'Synced to church records';
        if (operation.localState === 'needs_attention') return 'Needs attention — not recorded';
        if (operation.localState === 'syncing') return 'Syncing securely…';
        return 'Saved on this device — not synced';
    }

    function friendlyResultCode(code) {
        const messages = {
            operation_id_reused: 'The server found an operation ID conflict.',
            attendance_already_exists: 'A server attendance record already exists for this member and session.',
            session_not_found: 'The session is no longer available.',
            not_authorized: 'Your attendance-management permission has changed.',
            church_scope_mismatch: 'The session no longer matches this church workspace.',
            target_not_eligible: 'The member is no longer eligible for this session.',
            session_not_replayable: 'This session cannot accept an offline mark.',
            outside_sync_window: 'The attendance check-in window has expired.',
            outside_session_lifecycle: 'The session lifecycle does not accept this offline mark.',
            server_rejected: 'The server rejected this operation. Review the session and member online.',
            unexpected_response: 'The server response could not be confirmed.'
        };
        return messages[code] || '';
    }

    async function render() {
        const panel = byId('attendance-offline-queue-panel');
        if (!panel || !state.enabled) return;
        panel.classList.remove('hidden');

        const message = byId('attendance-offline-queue-message');
        const list = byId('attendance-offline-queue-list');
        const retryButton = byId('attendance-offline-queue-retry-all');
        if (!message || !list || !retryButton) return;

        if (!state.available) {
            message.textContent = 'Offline attendance storage is unavailable. This device cannot safely save a mark for later sync.';
            list.innerHTML = '';
            retryButton.disabled = true;
            return;
        }
        if (!await accountIsCurrent()) {
            message.textContent = 'Pending attendance belongs to the account that opened this workspace. Sign back into that account to view or sync it.';
            list.innerHTML = '';
            retryButton.disabled = true;
            return;
        }

        let operations;
        try {
            operations = (await listOwnerOperations()).sort((a, b) =>
                String(b.createdAt).localeCompare(String(a.createdAt))
            );
        } catch (_) {
            message.textContent = 'Local attendance storage could not be read. Pending marks have not been deleted.';
            list.innerHTML = '';
            retryButton.disabled = true;
            return;
        }
        const queued = operations.filter(item => item.localState === 'queued').length;
        const syncingCount = operations.filter(item => item.localState === 'syncing').length;
        const attention = operations.filter(item => item.localState === 'needs_attention').length;
        const synced = operations.filter(item => item.localState === 'synced').length;

        let messageText;
        if (navigator.onLine === false) {
            messageText = 'You are offline. New first-time marks can be saved locally only after the storage transaction succeeds. They are not in church records yet.';
        } else if (state.syncing) {
            messageText = 'The queue is syncing from this open page. Keep this page visible until each item has a confirmed result.';
        } else {
            messageText = 'You are online. Pending marks sync only while this signed-in attendance page is open and visible. Use Sync pending marks to retry waiting items.';
        }

        const queueSummary = [];
        if (queued > 0) queueSummary.push(queued + ' waiting to sync');
        if (syncingCount > 0) queueSummary.push(syncingCount + ' syncing');
        if (attention > 0) queueSummary.push(attention + ' need review — not recorded in church attendance');
        if (synced > 0) queueSummary.push(synced + ' confirmed by the server');
        if (queueSummary.length) messageText += ' Queue: ' + queueSummary.join(' · ') + '.';
        message.textContent = messageText;

        const retryable = queued > 0;
        retryButton.disabled = !navigator.onLine || !retryable || state.syncing;
        if (!operations.length) {
            list.innerHTML = '<div class="text-xs text-slate-500">No offline attendance marks on this device.</div>';
            return;
        }

        list.innerHTML = operations.map(operation => {
            const status = friendlyState(operation);
            const resultMessage = operation.localState === 'needs_attention'
                ? friendlyResultCode(operation.lastResultCode)
                : '';
            const time = new Date(operation.createdAt);
            const formatted = Number.isFinite(time.getTime())
                ? new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(time)
                : 'Saved locally';
            const discardButton = operation.localState === 'syncing' ? '' :
                '<button type="button" data-offline-discard="' + escapeHTML(operation.operationId) +
                '" class="bm-attendance-secondary text-[10px]">Discard</button>';
            const retryOne = operation.localState === 'queued' || operation.localState === 'needs_attention'
                ? '<button type="button" data-offline-retry="' + escapeHTML(operation.operationId) +
                  '" class="bm-attendance-secondary text-[10px]">Retry</button>'
                : '';
            const targetReference = String(operation.targetProfileId || '').slice(-6);
            return '<article class="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-slate-200 bg-white p-3">' +
                '<div class="min-w-0">' +
                    '<strong class="block text-xs text-slate-800">Member reference · ' + escapeHTML(targetReference) + '</strong>' +
                    '<span class="mt-1 block text-[10px] text-slate-500">' + formatted + ' · ' + status + '</span>' +
                    (resultMessage ? '<span class="mt-1 block text-[10px] text-amber-800">' + resultMessage + '</span>' : '') +
                '</div><div class="flex shrink-0 gap-2">' + retryOne + discardButton + '</div></article>';
        }).join('');
    }

    async function retryOne(operationId) {
        if (!await accountIsCurrent()) return;
        const operations = await listOwnerOperations();
        const operation = operations.find(item => item.operationId === operationId);
        if (!operation || operation.localState === 'synced' || operation.localState === 'syncing') return;
        operation.localState = 'queued';
        operation.nextAttemptAt = new Date().toISOString();
        operation.lastResultCode = null;
        await saveOperation(operation);
        await syncNow();
    }

    function wirePanel() {
        const panel = byId('attendance-offline-queue-panel');
        if (!panel || panel.dataset.queueWired === 'true') return;
        panel.dataset.queueWired = 'true';
        panel.addEventListener('click', async event => {
            const retryAll = event.target.closest('#attendance-offline-queue-retry-all');
            const retry = event.target.closest('[data-offline-retry]');
            const discardButton = event.target.closest('[data-offline-discard]');
            try {
                if (retryAll) {
                    if (!await accountIsCurrent()) return;
                    const operations = await listOwnerOperations();
                    for (const operation of operations) {
                        if (operation.localState === 'queued') {
                            operation.nextAttemptAt = new Date().toISOString();
                            await saveOperation(operation);
                        }
                    }
                    await syncNow();
                } else if (retry) {
                    await retryOne(retry.dataset.offlineRetry);
                    await render();
                } else if (discardButton) {
                    if (!window.confirm('Discard this offline attendance mark from this device? It will not be sent to the church.')) return;
                    await discard(discardButton.dataset.offlineDiscard);
                    state.showFeedback?.('Offline attendance mark discarded from this device.', 'info');
                }
            } catch (error) {
                state.showFeedback?.(error?.message || 'Could not update the offline attendance queue.', 'error');
            }
        });
    }

    async function initialize(options) {
        if (state.initialized) return state.enabled;
        if (!isFeatureEnabled()) return false;
        state.enabled = true;
        state.initialized = true;
        state.client = options?.client || null;
        state.ownerUserId = options?.ownerUserId || null;
        state.expectedChurchId = options?.expectedChurchId || null;
        state.showFeedback = options?.showFeedback || null;
        state.onSynced = options?.onSynced || null;
        state.onDiscard = options?.onDiscard || null;

        const panel = byId('attendance-offline-queue-panel');
        panel?.classList.remove('hidden');
        wirePanel();

        if (!state.client || !state.ownerUserId || !state.expectedChurchId || !await accountIsCurrent()) {
            state.showFeedback?.('Offline attendance is available only to the signed-in manager who opened this workspace.', 'error');
            await render();
            return false;
        }

        try {
            state.db = await openDatabase();
            state.available = true;
        } catch (_) {
            state.available = false;
        }

        window.addEventListener('online', () => { void syncNow(); void render(); });
        window.addEventListener('offline', () => { void render(); });
        document.addEventListener('visibilitychange', () => {
            if (document.visibilityState === 'visible') void syncNow();
            else void render();
        });

        if (state.client.auth?.onAuthStateChange) {
            const subscription = state.client.auth.onAuthStateChange((_event, session) => {
                state.accountMatches = Boolean(session?.user?.id && session.user.id === state.ownerUserId);
                // Supabase advises against starting auth-dependent Supabase
                // requests inside the auth callback. Defer all follow-up work
                // until the callback has fully returned.
                queueMicrotask(() => {
                    if (state.accountMatches) void syncNow();
                    else void render();
                });
            });
            state.authSubscription = subscription?.data?.subscription || null;
        }

        await render();
        if (navigator.onLine !== false && document.visibilityState === 'visible') await syncNow();
        return state.available;
    }

    window.BMOfflineAttendanceQueue = Object.freeze({
        isEnabled: isFeatureEnabled,
        initialize,
        enqueue,
        refresh: render,
        syncNow
    });
})();