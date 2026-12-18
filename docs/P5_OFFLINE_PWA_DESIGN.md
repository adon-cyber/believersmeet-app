# P5 — Mobile-first and Offline BelieversMeet

**Status:** P5.1 public-shell PWA foundation implemented on a review branch; attendance offline capture remains gated.
**Date:** 17 December 2026 (Africa/Kampala)
**Base:** `preview/chat-profile-superadmin-integration-20261216`
**Branch:** `work/p5-offline-pwa-foundation-20261217`

## Purpose

Make BelieversMeet installable and resilient on common Android devices and variable connectivity without turning browser storage into an alternate database or weakening Supabase authorization.

## P5.1 — Installable public-shell foundation

This slice adds a web app manifest, a scalable app icon, service-worker registration and a minimal offline navigation fallback.

The service worker is intentionally conservative:

- It caches only the static offline fallback page and the non-sensitive app icon.
- It uses network-first navigation. If the network is unavailable, it displays the static offline page.
- It does not cache authenticated HTML pages, member profiles, church workspaces, API responses, Supabase requests, attendance records, visitor details, giving history, payment responses or private files.
- It does not intercept non-GET requests.
- It does not claim that check-in, payment or other business actions can be completed offline.

The offline page explicitly warns users that attendance and financial actions have not been saved offline. This prevents an offline screen from implying that a write succeeded.

## P5.2 — Attendance offline capture (not yet implemented)

Attendance is the first candidate for offline work, but it must not queue the current RPC calls blindly.

The existing attendance page sends privileged changes through server RPCs, including:

- `attendance_self_checkin`
- `attendance_mark_member`
- `attendance_set_visitor_count`
- `attendance_set_session_status`

Before any offline write is enabled, inspect the live Staging signatures, constraints, unique keys, authorization checks and audit behavior for each operation. Add an explicit client-generated idempotency key and a server-side deduplication contract for the permitted operation(s), with church/session/actor binding and replay-safe results. The server must revalidate current membership, session status, role, church scope and time window when synchronization occurs.

Initial offline scope should be limited to a tightly controlled, role-authorized attendance workflow. Do not cache full member rosters or sensitive profile fields. Prefer minimal opaque identifiers and short retention; encrypting browser storage is not a substitute for server authorization.

## Sync queue contract

A future queue item must include a random operation ID, operation type, minimal payload, creation time, authenticated actor binding and the expected church/session scope. It must never contain access tokens, service-role credentials, payment credentials or unnecessary personal data.

Required behavior:

1. Persist locally only after the user receives a clear “saved on this device; not yet synced” state.
2. Use a unique operation ID enforced by the server, not merely by IndexedDB.
3. Retry with bounded backoff and preserve the same operation ID across retries.
4. Treat an already-applied operation as success without creating a duplicate.
5. Revalidate actor, role, membership, church scope, session status and expiry at sync time.
6. Surface rejected, expired and conflicting items for explicit human resolution; never silently overwrite server state.
7. Keep an auditable server record of accepted/rejected operation IDs and outcomes.
8. Never queue giving, Pesapal, event-ticket purchases, journal posting, approvals or other financial mutations.

## Delivery slices

- P5.1 Installable PWA and safe offline navigation fallback.
- P5.2 Staging schema/RPC idempotency design and isolated PostgreSQL runtime tests.
- P5.3 Minimal IndexedDB attendance queue behind a server-enforced idempotency contract.
- P5.4 Explicit sync status, retry and conflict resolution UI.
- P5.5 Android low-bandwidth and offline/online transition acceptance.
- P5.6 Expand offline support only after each workflow has a separate threat model and acceptance.

## Acceptance gates

- Manifest and service worker are served from the application origin and pass browser installability checks.
- Offline navigation shows only the static fallback; private pages and data are never served from Cache Storage.
- A fresh browser and an existing signed-in browser both behave safely when connectivity drops.
- No attendance or payment action is reported as complete while offline.
- Queue replay tests prove exactly-once effects under repeated delivery, concurrent retries, expired sessions, role changes, membership loss and cross-church tampering.
- Mobile tests cover low-end Android, storage pressure, browser restart, clock skew and interrupted synchronization.

## Release boundaries

This is source work on an isolated review branch. It does not apply migrations, deploy Edge Functions, alter Staging/Production data, change Vercel project settings, change aliases, or merge into `staging`. Preview deployment is allowed only after exact-head CI passes and the Vercel deployment limit permits it. The general Preview alias must be updated only after a READY Preview deployment and explicit release authorization. Production remains excluded.
