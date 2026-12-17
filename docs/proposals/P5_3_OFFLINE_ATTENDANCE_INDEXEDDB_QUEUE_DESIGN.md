# P5.3 — offline attendance IndexedDB queue design

**Status:** design-only. No browser queue or synchronization runtime is enabled by this document. P5.2 server candidate PR #50 remains a prerequisite for implementation and Staging integration.

## Purpose and first supported action

Provide a crash-safe local queue for the single operation defined in P5.2: a manager's first-time manual attendance mark for an eligible member in a session. The queue must not make local data authoritative and must never replay an operation under a different signed-in account.

No offline self-check-in/QR, corrections, visitor totals, session lifecycle changes, schedules, invitations, giving, payments, journals, budgets or other financial actions are in scope.

## Storage boundary

Use IndexedDB, not localStorage, Cache Storage or service-worker caches. Proposed database: `believersmeet-offline`, version 1.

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

## Required implementation and acceptance tests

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

## Release gates

1. P5.2 migration candidate is reviewed and explicitly approved for Staging application.
2. Staging RPC tests pass with full current authorization helpers and real authenticated test users.
3. The P5.3 implementation is built behind a feature flag defaulting off.
4. IndexedDB tests and security-boundary tests pass.
5. Browser offline/online acceptance passes on desktop and mobile.
6. User-visible labels clearly distinguish local pending state from server-confirmed attendance.
7. Only after CI passes and a READY Preview deploy exists may the canonical general Preview link be updated.
8. Production remains excluded; no Production deployment or database change is part of P5.

## Current state

This is a queue design, not an implementation. P5.2 SQL remains source-only under `docs/proposals`. There is no client IndexedDB queue, no offline sync worker, and no authenticated-data cache. Supabase Staging remains unchanged.
