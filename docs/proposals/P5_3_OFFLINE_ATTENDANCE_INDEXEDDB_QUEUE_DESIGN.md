# P5.3 — offline attendance IndexedDB queue design

**Status:** P5.3 implementation candidate. The opt-in IndexedDB queue runtime is implemented on this branch but remains disabled by default. Browser offline/online acceptance has not yet been completed. P5.2 server RPC migration is applied to BelieversMeet-Staging (recorded version `20261217164838`); PR #50 remains open and unmerged.

## Purpose and first supported action

Provide a crash-safe local queue for the single operation defined in P5.2: a manager's first-time manual attendance mark for an eligible member in a session. The queue must not make local data authoritative and must never replay an operation under a different signed-in account. The implementation lives in `js/offline-attendance-queue.js` and is integrated with `attendance.html` / `js/attendance.js`.

No offline self-check-in/QR, corrections, visitor totals, session lifecycle changes, schedules, invitations, giving, payments, journals, budgets or other financial actions are in scope.

## Storage boundary

Use IndexedDB, not localStorage, Cache Storage or service-worker caches. Implemented database: `believersmeet-offline`, version 1. The service worker remains unchanged and continues to cache only the public offline page and app icon.

Object stores:
- `attendance_ops`, keyed by `operationId`; stores the immutable operation payload and mutable delivery metadata.
- `active_target_locks`, keyed by `ownerUserId|sessionId|targetProfileId`; prevents duplicate pending first marks for the same member/session.
- `sync_lease`, keyed by a fixed attendance sync lease key; coordinates tabs and prevents unnecessary parallel delivery.

IndexedDB transaction boundaries must cover both inserting the operation and acquiring its active-target lock. A failed transaction must not display a “saved locally” confirmation.

## Permitted queue record

Minimum immutable operation fields:
- `operationId`: UUID generated once when the user confirms the offline mark.
- `operationType`: fixed value `attendance_first_mark_v1`.
- `payloadVersion`: integer 1.
- `ownerUserId`: signed-in account UUID at enqueue time, used only to partition/pause the queue. It is not trusted by the server and is not a credential.
- `expectedChurchId`, `sessionId`, `targetProfileId`: UUIDs only.
- `attendanceStatus`: one of present, late, excused or absent.
- `clientCreatedAt`: UTC ISO timestamp created at the moment the manager confirms the mark.

Delivery metadata:
- `localState`: queued, syncing, synced, conflict, rejected or needs_attention.
- `createdAt`, `updatedAt`, `attemptCount`, `nextAttemptAt`.
- `lastResultCode`: allow-listed stable code only; never raw server exception text.
- `syncedAt`: present only after `applied` or `already_applied`.

Do not store names, phone numbers, email addresses, member/visitor details, full roster snapshots, group display names, QR codes/secrets, auth tokens, refresh tokens, service-role keys, payment credentials, financial data, reason text or complete server response bodies. Do not store any personally identifying display data for offline presentation; show a generic member reference such as “Member selected while online” only while the current roster context is available.

## P5.3 implementation candidate (2026-12-17)

- Feature gate is off by default. A controlled Preview/test session can opt in with `?bm-offline-attendance-queue=1`; a future app feature flag may also enable it. This client-side flag is not an authorization boundary.
- The attendance manager UI exposes the queue panel only when opted in. Offline Save is intercepted only for a first-time mark whose roster was already loaded while online. Corrections and cancelled sessions are refused offline.
- Enqueue writes the immutable operation and duplicate-target lock in one IndexedDB read/write transaction. The UI says “Saved on this device — not synced” only after that transaction completes.
- Sync runs only from the open, visible attendance page while online and while the current authenticated user matches the enqueue owner. A short IndexedDB lease coordinates tabs.
- Retries keep the original operation UUID, payload and client timestamp. Per-session FIFO is preserved when an earlier item is waiting for its backoff window.
- Server `applied` and a replay whose original result was `applied` become synced. A replay whose `original_result` is conflict/rejected remains `needs_attention`; it is never mislabeled as recorded.
- Needs-attention items stay visible and hold their duplicate-target lock until the owner explicitly discards them. Owner-scoped discard verifies the current account.
- No names, contact details, QR secrets, auth tokens, payments or financial information are persisted. No service-worker, background-sync or Cache Storage behavior was added.

## Enqueue rules

1. User must be signed in, active/unblocked, online-loaded into the attendance management screen and currently authorized to manage the session. These local checks improve UX only; P5.2 revalidates everything on the server.
2. A member must have been selected from the currently authorized roster before connectivity is lost. Persist only that member's UUID.
3. Generate `operationId` and `clientCreatedAt` once. Never regenerate them for retries.
4. In one IndexedDB read/write transaction, check for an active target lock, insert the immutable operation and insert its target lock.
5. Only after the transaction commits may the UI say **“Saved on this device — not synced.”**
6. If IndexedDB is unavailable, blocked, quota-exceeded or the transaction fails, do not claim the action was saved offline. Keep the operation unsaved and explain that the device could not store it.
7. Do not create a second queued operation for the same owner/session/member while an earlier operation is queued, syncing or needs attention.

## Sync rules

- Sync only while the attendance page is open, visible and online, with a currently authenticated user matching `ownerUserId`.

- The browser-local queue owner check reads the persisted Supabase session with `auth.getSession()` so a network-dependent `getUser()` call does not block local offline saves. This is only a client-side queue partition/continuity check; it does not grant permission or authorize an attendance write.
- Before sync starts and again before each queued RPC is sent, require `auth.getUser()` to confirm the original account with the Auth server. The `attendance_sync_first_mark` RPC remains the final authority for user identity, church scope, session eligibility, and attendance permissions. If server verification is unavailable, leave the mark queued and do not send it.

- Never sync from the service worker or an unauthenticated background task. Do not rely on Background Sync availability.
- On page load, online event, visibility return or explicit retry, attempt sync after rechecking current authentication. Server-side authorization and membership remain authoritative.
- Use a short IndexedDB lease to coordinate tabs. An expired lease may be reclaimed. If two requests still race, P5.2 server idempotency remains the correctness boundary.
- Deliver operations in creation order per session. Keep concurrency conservative; do not use local queue order as a substitute for server locking.
- The request must use the exact operation UUID and immutable payload stored at enqueue time. Never alter payload fields during retry.
- Network failure, timeout or lost response leaves the record queued and retries with the same UUID and payload. Use bounded exponential backoff and a visible manual retry control.
- Map server outcomes: `applied` and `already_applied` => synced; `conflict` => conflict/needs attention; `rejected` => rejected/needs attention. Do not silently discard conflicts or create a replacement operation ID.
- Release the active-target lock only after a terminal server result or explicit owner-driven discard. Keep conflict/rejected records visible until the manager reviews them.

## Account switching and logout

- The queue is partitioned by `ownerUserId`; do not display or sync another account's records after an account switch.
- On sign-out, stop all sync attempts and release the in-memory sync lease. Do not delete pending operations automatically.
- If another user signs in, pause the first user's queue. Resume only after the original account signs in and is verified again.
- Server `auth.uid()` is always the actor identity. Local `ownerUserId` is a client-side guard only.
- Provide an explicit owner-scoped discard action for unsynced records. Do not delete another account's queue.

## Retention and UI truthfulness

The server candidate rejects stale client actions and limits sync to 24 hours and the session check-in window/grace period. Local client time is not authoritative. Keep an operation pending until the server returns a terminal result; show a warning when it appears old, but let the server decide acceptance. Do not tell users an attendance entry is recorded until the server reports `applied` or `already_applied`.

Pending local marks must not affect server counts, attendance reports, exports, billing, financial records or church-wide analytics.

## Service worker and caching

P5.1's service worker allow-list remains unchanged: static offline fallback page and public app icon only. Do not cache authenticated HTML pages, Supabase/API responses, profiles, member rosters, attendance records, private files, access tokens or queue contents. IndexedDB is the only proposed persistence layer for these minimal pending operations.

## Implemented behavior and acceptance tests

1. Enqueue succeeds; UI says saved locally only after transaction commit.
2. IndexedDB quota/block/transaction failure does not claim local save.
3. Reload/offline restart preserves an operation with identical UUID and payload.
4. Duplicate owner/session/member enqueue is blocked while an active item exists.
5. Two tabs cannot both claim a sync lease, or duplicate network requests remain safe through server idempotency.
6. Network loss before send, during request and after server commit preserves same-ID retry behavior.
7. `applied` and `already_applied` become synced; conflict/rejected stay visible.
8. Sign-out pauses the queue; a different account cannot view or sync it; original account can resume.
9. Owner-scoped discard clears only that owner's records and locks.
10. No names, contacts, roster snapshots, QR secrets, tokens, payment data or financial data are written to IndexedDB or Cache Storage.
11. Page reload, browser restart, multi-tab, private browsing/storage denial and storage quota scenarios are covered.
12. Server checks still reject expired, unauthorized, cross-church, blocked, ineligible or cancelled operations regardless of local state.

## Static validation evidence — 2026-12-17

- All 12 test callbacks in `tests/p5-3-offline-attendance-queue.static.test.cjs` passed in an isolated source-validation harness.
- JavaScript parse checks passed for `js/attendance.js`, `js/offline-attendance-queue.js` and the new test file.
- These are source/static checks, not a GitHub Actions CI run and not browser runtime acceptance.
- Browser tests remain outstanding for actual IndexedDB behavior, reload/restart, quota and storage denial, two-tab leases, account switching, interrupted requests and real server responses.
- The branch's Vercel status remains blocked by the deployment rate limit; no Preview URL or canonical general Preview alias has been changed.

## Release gates

1. P5.2 migration is applied to Staging; the full current authorization path still requires authenticated Staging integration tests with real test accounts.
2. P5.3 code remains feature-gated off by default.
3. Run the full repository static/syntax suite and review all results.
4. Browser offline/online acceptance must cover enqueue after a loaded roster, reload/restart, quota/storage failure, two tabs, account switch, request timeout after server commit, conflict/rejected results, retry and owner discard.
5. Browser/PWA acceptance must run on desktop and mobile and verify service-worker caches remain limited to public assets.
6. User-visible labels must distinguish local pending state from server-confirmed attendance.
7. Only after CI passes and a READY Preview deploy exists may the canonical general Preview link be updated.
8. Production remains excluded; no Production deployment or database change is part of P5.

## Current state

The P5.3 browser queue implementation candidate is present on this branch and is opt-in only; no default user has the feature enabled. The active P5.2 migration is `supabase/migrations/20261217164838_p5_2_offline_attendance_sync_idempotency.sql` and has been applied to BelieversMeet-Staging. There is no service-worker/background sync and no authenticated-data cache. Preview deployment and browser acceptance remain blocked/pending; Production is excluded. Static regression tests are added in `tests/p5-3-offline-attendance-queue.static.test.cjs`.
