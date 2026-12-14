# BelieversMeet Staging Test Plan

This checklist is a release aid, not evidence that a test has passed. Mark an item complete only after performing it against the current Staging build and recording the result.

## 1. Pre-test safety

- [ ] Confirm the change is based on the latest `staging` branch.
- [ ] Confirm the Vercel deployment is a Preview deployment.
- [ ] Confirm Preview is connected to the Staging Supabase project.
- [ ] Confirm no Production credentials, service-role keys, or customer data are present in the change.
- [ ] Review `git diff --check`, the complete diff, and any database migration.
- [ ] Confirm a backup or rollback path exists for risky changes.

## 2. Authentication and permissions

- [ ] Sign in and sign out using Staging accounts.
- [ ] Verify a normal member cannot access administrator-only actions.
- [ ] Verify church administrators can access only the church-scoped features they are authorized to manage.
- [ ] Verify expired or missing sessions are handled safely.
- [ ] Check that navigation and page guards do not expose restricted controls.

## 3. Group chat and messaging

- [ ] Open a group with more than 40 messages and confirm the newest messages load first.
- [ ] Load older messages repeatedly and confirm the viewport does not jump to the bottom.
- [ ] Receive a new message from a second Staging account without a full history reload.
- [ ] While scrolled upward, confirm a new-message indicator appears and can return the reader to the latest message.
- [ ] Test long text, line breaks, and message content containing angle brackets, ampersands, quotes, and apostrophes; content must render as text.
- [ ] Confirm group membership and message access are enforced by the backend, not only by hidden UI controls.
- [ ] Confirm each approved member has one correct display name and avatar; a Church Admin appears through a private personal chat identity while church name and logo remain church-owned.
- [ ] Confirm incoming group messages show exactly one sender avatar on the left and the current user's messages show exactly one avatar on the right.
- [ ] Set a reply target in a group chat and a direct chat; verify the reply preview and sent message identify the original sender and quoted content.
- [ ] Test text, voice-message and file-attachment replies in both chat types; verify the reply remains in the selected conversation and department.
- [ ] Verify the database rejects replies to messages in another group or unrelated direct conversation.
- [ ] Verify private chat identity photos are available only to authorised group participants and do not replace the public member profile or church logo.
- [ ] Send a direct voice note as one participant and confirm the other participant can obtain playback and hear it; verify the recording remains in the private `chat-voice-messages` bucket.
- [ ] Confirm an unrelated account cannot obtain a signed URL for that recording, and confirm group voice messages and private group-chat identity photos still work after the Storage helper grants.

## 4. One-to-one and group video calls

- [ ] Start a one-to-one invitation from a member conversation and accept it from a second Staging account.
- [ ] Verify local and remote audio/video on separate browsers or devices over HTTPS.
- [ ] Test microphone and camera toggles, decline, caller cancellation, ending the call, invitation expiry, token renewal, and permission denial.
- [ ] Join a group call with at least two members and verify remote participant media appears.
- [ ] Test a participant leaving, host ending the session, and a late join attempt after the session ends.
- [ ] Confirm network and device errors are understandable and do not leave stale call UI behind.

## 5. Notifications

- [ ] Verify the unread count and dropdown on desktop and a narrow mobile viewport.
- [ ] Create a notification from a second Staging account and verify realtime arrival.
- [ ] Confirm a notification is marked read before navigation.
- [ ] Rapidly click the same notification twice and verify duplicate navigation does not race the mark-as-read request.
- [ ] Test Mark all as read, Escape-to-close, outside-click close, and incoming-call accept/decline.
- [ ] Publish and schedule Super Admin announcements for all active users, administrators, and one approved church; confirm only the intended audience can see each item in Feed → Official Announcements & Church Bulletins.
- [ ] Confirm scheduled announcements remain hidden before their start time and expired announcements disappear after their expiry time.
- [ ] Edit, expire and delete a platform announcement with an audit reason; verify the announcement history records the actor, action, date and reason.
- [ ] Verify a normal member and a Church Admin cannot call Super Admin announcement-management or audit RPCs.

### Signup attribution and Super Admin reporting

- [ ] Choose a referral category on the homepage and complete both member registration and church registration; confirm the optional choice is carried through without making the answer mandatory.
- [ ] Complete registration with no referral answer; account creation must still succeed.
- [ ] Confirm Growth & Referral Insights returns aggregate counts by account type and source, not individual member records or user IDs.
- [ ] Verify role-change, moderation and announcement audit sections show the expected action and actor, and are inaccessible to non-Super-Admins.

## 6. Events, registration, and coupons

- [ ] On a Free event, select Register and then Cancel; confirm no registration is created.
- [ ] Confirm registration on a Free event and verify it is recorded exactly once.
- [ ] Confirm Paid events require an explicit valid positive fee and currency; no unspecified or silently-free pricing is accepted.
- [ ] Check event, registration, and paid-ticket dialogs on desktop and phone-sized screens, including internal scrolling.
- [ ] Search for multiple existing coupons and print them one at a time; each print preview must contain only the selected pass.
- [ ] Verify long attendee names, event titles, dates, and locations do not overlap or clip.
- [ ] Do not represent plain-text admission codes as QR or barcode scanning.

## 7. Payments and finance safeguards

- [ ] Use Pesapal Sandbox only for payment-flow verification.
- [ ] Verify pending, completed, failed, and reversed states using Staging records and server-side verification.
- [ ] Do not submit a real payment during UI-only testing.
- [ ] Confirm accounting entries and currency precision use the relevant Staging configuration.
- [ ] Do not apply migrations or run payment tests against Production.

## 8. Legal, billing and release readiness

- [ ] Open the Privacy Notice from the homepage, login, signup, church registration, member church-join, Public Church and Giving pages.
- [ ] Confirm the Privacy Notice shows “Effective 11 December 2026 · Version 1.0” and no stale draft label; do not claim legal approval until qualified counsel has reviewed it.
- [ ] Confirm the Terms of Use still describes itself as a general platform draft and that legal review remains pending.
- [ ] Confirm Church Admin trial expiry and Super Admin Trial Ends / Period Ends are rendered in Africa/Kampala time.
- [ ] Verify a trial with no billing period end is shown as “Not started (trial)” and an invalid trial expiry is flagged for review rather than shown as expired.
- [ ] Confirm the RLS policy tuning does not change policy roles, commands, USING predicates or WITH CHECK predicates beyond wrapping auth.uid()/auth.jwt() in scalar SELECTs.
- [ ] Confirm the duplicate journal-line constraint removal keeps the _uk key referenced by reconciliation, FX valuation and reversal foreign keys.
- [ ] Read the current release register and distinguish the latest source commit from the commit actually served by Vercel.
- [ ] Do not enable paid event-ticket checkout in Production until its explicit release gate, accounting mapping/rate/period checks, provider configuration and end-to-end acceptance are approved.

## 9. Responsive and regression checks

- [ ] Test a desktop-width viewport and a narrow mobile viewport.
- [ ] Check keyboard focus, labels, dialog close behavior, and visible error states.
- [ ] Confirm existing authentication, navigation, payments, and unrelated modules remain functional.
- [ ] Capture screenshots or logs for meaningful defects without including personal data or secrets.

## 10. Test record

For each tested change, record:

- Staging Preview URL and deployment identifier.
- Commit SHA tested.
- Accounts/roles used (use non-sensitive labels, never passwords or tokens).
- Browser/device and viewport.
- Checks performed, pass/fail result, and reproducible defects.
- Any migration applied to Staging and its verification result.
- Rollback approach.

A Staging release is ready for Production review only when required tests have actual recorded results, known defects are documented, and the owner explicitly approves the release. This checklist does not authorize Production deployment.

- [ ] Super Admin uses its dedicated horizontal Dashboard / Administration / Logout navigation; the global workspace topbar/sidebar is not duplicated on this page.
- [ ] Administration menu links to Billing, Church Approvals, Platform Users, Growth Insights, Official Announcements, Terms & Violation Reports and Audit History; Terms of Use and Privacy Notice open their published legal pages.
- [ ] Terms & Violation Reports renders the recent report triage list and full table from the same allowlist-protected RPC; confirm pending, reviewed, actioned and dismissed status changes refresh both views.
- [ ] Verify report proof links accept only HTTP(S) URLs, block/unblock actions require confirmation, and moderation actions appear in Super Admin Audit History.


## Public discovery and product roadmap — continuation

### Public-facing guidance and church discovery
- [x] Refresh How It Works to reflect current visitor, member, church-team, leadership-routing, messaging, video-call, event, giving, accounting and platform-announcement workflows.
- [x] Make Find a Church directly accessible from the homepage navigation and hero, not only from the lower Discover feature card.
- [x] Explain the public church path: homepage → Find a Church → search by church name/location/address → View Church → Location & Map → Get Directions when public address or coordinates are available.
- [ ] Browser acceptance: test the public directory anonymously, search by name and location, open approved church profiles, and confirm map/directions appear only when a church has published valid location information.

### Next product work, in priority order
1. **Church service and small-group attendance:** the module and cross-church scope hardening are implemented in source and applied to BelieversMeet-Staging. Remaining work is browser acceptance for real Church Admin, Pastor, Deacon/group leader and member accounts, including time zones, QR expiry, duplicate check-in, correction audit, visitor totals and mobile layout. Event ticket check-in remains separate.
2. **Visitor and member-care lifecycle:** the consent-aware follow-up extension is implemented in source and applied to BelieversMeet-Staging. Remaining work is two-account role-boundary acceptance, consent capture, assigned-owner visibility, contact attempts, outcomes, archive behavior and the privacy boundary around prayer/counselling content. Do not create another prayer/counselling inbox or bypass existing confidential routing.
3. **Notification delivery expansion (next implementation):** retain the existing in-app notification bell as the one canonical inbox. First repair and test server-side event creation for direct and group messages. Then add user-controlled email/browser-push preferences, private device subscriptions, a delivery outbox with idempotency and retry history, scheduled digests, and provider-backed dispatch. No second inbox; no push/email until the relevant channel is explicitly enabled by the user.
4. **Accounting workflow completion:** finish end-to-end acceptance for journals, budgets, multicurrency, reconciliation and FX valuation; resolve workflow issues rather than introducing a second accounting foundation.
5. **Release acceptance:** complete the pending two-account/device browser checks, payment sandbox verification, leadership role tests, billing date checks, public directory/location tests and legal review. Reconcile the Staging migration ledger before any migration is applied.

Attendance and visitor/member-care are now implemented in source and Staging, but are not considered accepted or ready for public feature claims until the outstanding browser and role-boundary checks have recorded results.


## Attendance module — Staging acceptance

- [ ] Verify migration `20261213182044_church_service_and_group_attendance` is present in the BelieversMeet-Staging migration ledger and no attendance tables are exposed through direct browser table grants.
- [ ] Church Admin can create recurring church-service and small-group schedules; test weekly, fortnightly and other supported multi-week intervals.
- [ ] Negative scope test: even a Church Admin or Super Admin must be denied when a small-group session references a group from another church, or when the service/group type and group_id pairing is invalid.
- [ ] Verify schedules are generated using the selected church local time zone, including a church whose time zone differs from the operator’s device.
- [ ] Pastor can manage church-service attendance; assigned group leaders/Deacons can manage only their assigned group. A leader from another church or unrelated group must be denied.
- [ ] Member roster contains only active, unblocked members of the church/service or approved group; group creator/leader/admin are included where eligible.
- [ ] Record Present, Late, Excused and Absent. First marking should not require a correction reason; changing an existing status must require a reason and write an audit entry.
- [ ] Visitor numbers are aggregate-only and require a reason. No visitor names, email addresses or phone numbers are stored by the attendance module.
- [ ] Open a session, issue a QR-linked code, check in as a valid member, then test wrong code, expired/out-of-window code, unapproved group member, blocked/inactive user and duplicate check-in. The duplicate must not create a second record.
- [ ] Closing or cancelling a session invalidates its current check-in code. Reissuing a code invalidates the prior one.
- [ ] Confirm members can view only their own attendance history; managers can view only sessions within their church/group authority.
- [ ] Confirm Attendance & Check-In remains separate from Events, event registration and ticket admission. Do not write to event_attendees or event ticket tables during regular service check-in.
- [ ] Check mobile layout, QR open-from-camera link, browser login state, correction prompts and accessible error messages.

Attendance does not require any Production migration. The Staging migration is additive; do not apply it to Production as part of this acceptance.


## Visitor / member connection follow-up — Staging acceptance

- [x] Verify the follow-up migration is recorded in the BelieversMeet-Staging migration ledger (Supabase version `20261213183519`) and its activity table is private with RLS enabled and no direct browser-role grants. Runtime metadata and RPC smoke checks passed.
- [ ] Submit an approved public-church connection form with the required informed-consent checkbox; verify that eligible new-believer and prayer-guidance requests follow the existing route to appointed Pastors/Deacons and retain Church Admin oversight.
- [ ] Confirm the follow-up overview only returns the signed-in Pastor/Deacon's own assignments, in the same approved church, while the source request still has `consent_given = true`.
- [ ] Verify a leader cannot view or update another leader's assignment, a different church's assignment, an unassigned request, a closed assignment or an unauthorised request category.
- [ ] Schedule a next follow-up date, log a phone/email/in-person/message contact attempt, record no-answer/contacted/meeting outcomes, refer to another leader, and complete or close a request when the person declines further contact.
- [ ] Check date validation (future only, maximum 365 days), note length (500 chars), and required contact-method/outcome fields.
- [ ] Verify follow-up notes contain operational outcomes only. Do not copy prayer content, pastoral counselling information, or the person's original connection message into the follow-up log.
- [ ] Verify private prayer requests and counselling appointments receive no follow-up form and retain the existing Pastor-only/confidential access rules.
- [ ] Verify Church Admin's existing Public Join Church Requests / connection queue remains the route for church-membership requests; the leadership follow-up extension does not change that process.
- [ ] Confirm completed/declined follow-ups are archived, the private log retains a timeline for the assigned leader, and no extra inbox has been added.

This follow-up feature extends existing consented connection assignments. It is not a replacement for the Leadership Inbox or the Church Admin membership request queue.


## Notification delivery expansion — baseline audit and Staging acceptance

### Verified baseline before the notification foundation repair (13 December 2026)
- The current notification bell is an **in-app-only** experience backed by `public.notifications` and Supabase Realtime. The table is included in the `supabase_realtime` publication.
- Staging currently allows authenticated members to read only their own notification rows and update only the `is_read` column on their own rows. Browser roles have no direct INSERT permission. Keep that boundary; clients must not be able to create notifications for arbitrary users.
- The legacy `window.sendNotification(targetUserId, title, message)` helper attempts a direct browser INSERT, which the Staging grants reject. Do not use it as a delivery API; replace it with trusted server-side event creation or remove it after call-site verification.
- Before the notification repair, `create_notification_trigger()` ran as invoker, omitted the required non-null `title`, and swallowed insert errors. This was repaired in migration `20261213193645_repair_message_notification_triggers` and verified under the authenticated Staging role.
- The group-message notification trigger is a separate SECURITY DEFINER trigger. Verify its recipient set against approved group membership, group creators/leaders/admins and the sender exclusion before reusing it as the event source for delivery channels.
- The 13 December Staging migrations now include private preferences/device storage, an idempotent outbox and attempt history, service-role-only worker claim/settle controls, and an ACTIVE `notification-dispatch` Edge Function (version 1). Provider secrets/sender verification, browser push consent and VAPID public-key configuration, scheduling and live two-account delivery acceptance remain outstanding.

### Implementation sequence and controls
1. [x] Repair trusted notification creation for direct/group message events. Keep event generation server-side, preserve conversation/group authorization and exclude the sender. Applied in migration `20261213193645_repair_message_notification_triggers`.
2. [x] Add private per-user email/push preference storage and authenticated read/update RPCs. The Settings page now saves immediate, daily-digest, weekly-digest or off email preferences and an IANA time zone. The in-app inbox remains canonical. The browser-push preference field is reserved but the user-facing opt-in stays unavailable until the VAPID/browser flow is ready.
3. [x] Add private device subscription storage with owner-scoped register/list/revoke RPCs. The endpoint is stored with a SHA-256 identifier and push encryption keys; list RPCs return only safe device metadata. A maximum of 10 active devices is enforced per account.
4. [x] Add a private idempotent delivery outbox and attempt-history table. Notification/channel pairs are unique; queue states include queued, processing, sent, retry, failed and skipped; retry metadata is bounded. A notification trigger queues only for explicit preferences. A worker must re-check current preferences and provider availability before dispatch.
5. [x] Deploy the server-side notification dispatcher to BelieversMeet-Staging. `notification-dispatch` is ACTIVE, version 1, and checks provider configuration before claiming only provider-ready channels. It is deployed but not scheduled.
6. [ ] Verify/configure the Staging Edge Function secrets and sender identity (Resend API key/from address/app origin; VAPID key pair and subject). Add an authenticated path for the VAPID public key, then implement explicit browser permission, service-worker subscription and device-management UX. Never expose the VAPID private key or Supabase secret API key to browser code.
7. [ ] Schedule the Staging dispatcher using `pg_cron`/`pg_net` and a Vault-backed Supabase secret API key. Confirm missing provider channels remain queued and the schedule targets only Staging.
8. [ ] Run two-account/device acceptance for opt-in, opt-out, permission denial/revocation, expired device subscriptions, duplicate event prevention, daily/weekly digest timing, provider failure/retry, unsubscribe and delivery audit. Do not promote to Production until Staging evidence is recorded.

### Staging acceptance checklist
- [ ] A direct text message creates one recipient notification; the sender receives none.
- [ ] Direct voice and attachment messages create one recipient notification without exposing file paths or signed URLs in the notification text.
- [ ] Group messages notify only eligible members/authorized group participants, including approved group creators/leaders/admins where applicable; exclude the sender and unrelated users.
- [ ] Same notification event is not duplicated by retries, Realtime reconnects or repeated dispatch.
- [ ] Members can read and mark read only their own notification rows; arbitrary notification INSERT and cross-user UPDATE remain denied.
- [ ] Push and email are off until the user explicitly opts in; disabling a channel revokes its future delivery while preserving the in-app record.
- [ ] Push permission denial, revoked permission, stale subscriptions and invalid endpoints are handled without breaking the in-app inbox.
- [ ] Email unsubscribe and digest preferences are respected; digests use the user's saved timezone and do not include confidential prayer/counselling content.
- [ ] Provider failures are recorded with bounded retries; successful attempts are not resent after an idempotent retry.
- [ ] Delivery status and attempts are visible only to authorized administrators/operators and the affected user where appropriate; no provider secret or raw subscription material is exposed.

This work is not complete until a provider and sender domain are configured, Staging dispatch is verified, and all applicable acceptance items above have recorded results.


### Notification trigger foundation delivered — 13 December 2026
- [x] Applied migration `20261213193645_repair_message_notification_triggers` to BelieversMeet-Staging; its matching file is `supabase/migrations/20261213193645_repair_message_notification_triggers.sql`.
- [x] Direct-message trigger now runs as `SECURITY DEFINER` with an empty search path, writes the required title and minimal message, validates an active/unblocked recipient, and links to the correct direct conversation (including Finance department routing).
- [x] Group-message trigger now notifies approved group members plus the designated creator, leader and group admin from the same approved church; it excludes the sender and links to `group-chat.html?groupId=…`.
- [x] Rollback-only Staging transaction test under the `authenticated` role confirmed one direct-recipient notification and the expected group-recipient notifications. The sender received none; the direct and group conversation links were correct.
- [x] Follow-up query confirmed no test messages were retained. Authenticated/anon still cannot INSERT into `public.notifications`; authenticated can still update only its own `is_read` column.
- [x] Legacy browser `window.sendNotification` no longer attempts a direct notification-table INSERT. Church approval/rejection notifications remain generated inside their existing protected server-side application-review RPCs.
- [x] GitHub Actions run **#613** passed on commit `747ad1165c6545dad79907c2ca508603468d6663`: **325 tests passed, 0 failed**.
- [ ] Two-account browser acceptance: send direct text, voice and attachment messages; verify the recipient sees one notification and can open the correct conversation.
- [ ] Group browser acceptance: verify ordinary approved members and designated group creator/leader/admin see the notification, the sender does not, and unrelated users receive nothing.
- [ ] Verify no duplicate notification after Realtime reconnect, client refresh or message retry. This remains outside the rollback-only trigger smoke test.

User preferences, private device storage, delivery outbox, attempt history, worker claim/retry controls, the Staging dispatcher and the authenticated push configuration endpoint are implemented. Settings and the service worker now provide click-to-consent and device management. External email and push delivery remain inactive until provider secrets, VAPID configuration, scheduling and end-to-end acceptance are completed.


### Notification preferences and delivery queue foundation — 13 December 2026
- [x] Applied BelieversMeet-Staging migration `20261213194559_notification_preferences_push_devices_delivery_outbox`; matching SQL is checked into the branch.
- [x] Created private `notification_preferences`, `notification_push_subscriptions`, `notification_delivery_outbox` and `notification_delivery_attempts` tables. RLS is enabled and there are no direct anon/authenticated table policies or grants.
- [x] Added authenticated owner-scoped RPCs to read/update preferences, register a device, list safe device metadata and revoke only the caller's own device. The push endpoint is hashed with SHA-256 for lookup; endpoint and encryption-key material are never returned by the list function.
- [x] Added per-notification enqueue trigger. Immediate email, digest email and push are only queued when a user has explicitly opted in. The outbox is idempotent by notification/channel pair and stores bounded retry/error metadata. The Staging dispatcher is deployed; it only claims channels that pass its provider-configuration check, and no schedule currently invokes it.
- [x] Settings has the Email Notifications selector and digest time-zone input, plus explicit browser push enable/disable controls, registered-device listing and owner-scoped device removal. Permission is requested only after the user presses Enable; push remains disabled if the VAPID public key is not configured.
- [x] Rollback-only authenticated Staging test saved a daily digest preference and Africa/Kampala time zone, registered one test device, listed its safe metadata, verified a second account could neither see nor revoke it, and confirmed the outbox queued one `email_digest` and one `push` row. All test data was rolled back.
- [x] Read-only verification confirmed all four private tables have RLS enabled and zero policies; authenticated/anon cannot access the subscription/outbox tables directly. The five public RPC wrappers are executable by authenticated users, not anon, and each validates `auth.uid()`.
- [x] GitHub Actions run **#622** passed: **330 tests passed, 0 failed**.
- [ ] Verify/configure Staging provider secrets and sender domain; confirm the VAPID public key is available to the authenticated config endpoint and private key/subject stay server-side; schedule the Staging dispatcher; implement email unsubscribe and verify digest windows, provider failures/retries and delivery attempts.
- [ ] Live two-account/device browser test is still required; rollback-only SQL verification does not replace browser acceptance.

**External delivery is not active.** The dispatcher is deployed but has no scheduled invocation, and provider-secret presence in the Supabase Edge Function secret store still needs direct dashboard verification. No email or push request has been sent. Do not claim delivery until configuration, browser consent, scheduling and two-account acceptance all pass.


### Notification worker claim and retry controls — 13 December 2026
- [x] Applied migration `20261213195405_notification_delivery_worker_claim_and_retry_controls` to BelieversMeet-Staging; the matching SQL file is checked into the branch.
- [x] Added `claim_notification_delivery_batch(p_limit, p_lock_token)`, with EXECUTE granted to `service_role` only. It validates batch size, uses `FOR UPDATE SKIP LOCKED`, creates a five-minute lease, increments attempt count and returns private push subscription details only to the trusted worker. A follow-up compatibility migration removed the `auth.jwt()` check so the newer non-JWT Supabase secret-key flow can call it safely through its service-role database permission.
- [x] Before claiming, the function recovers stale processing leases and skips queued work whose opt-in preference, confirmed email destination or active push device is no longer valid.
- [x] Immediate email jobs are eligible immediately. Daily digests are eligible in the user's 08:00–09:00 local window; weekly digests in that window on Monday. Retry jobs are eligible outside the digest window.
- [x] Added `complete_notification_delivery`, also granted to `service_role` only. It requires the active lock token, writes one safe attempt record, settles sent/skipped/failed results, and schedules transient retries with bounded exponential backoff capped at six hours. A duplicate completion with the old lock token is rejected.
- [x] Rollback-only Staging smoke test claimed one immediate email and one push job; the email settled as sent, the push settled as retry, two attempt rows were written, and replayed completion was rejected. `authenticated` and `anon` cannot execute the claim function; `service_role` can. The transaction was rolled back.
- [x] Applied migration `20261213195851_notification_worker_secret_key_compatibility` to align the worker RPC grants with Supabase's new non-JWT secret API key model.
- [x] Applied migration `20261213200009_notification_worker_channel_selection_and_push_cleanup`; the new channel-aware claim function leaves channels queued when their provider is not configured and a worker-only RPC permanently revokes push endpoints that return 404/410.
- [x] Rollback-only channel-selection smoke test opted into both email and push, claimed email only, settled it as sent, and confirmed the push job remained queued. `anon` and `authenticated` cannot execute the new worker RPCs.
- [x] Deployed Staging Edge Function `notification-dispatch` version 1, `verify_jwt=false`, protected by `@supabase/server` `auth: 'secret'`. It checks provider configuration before claiming; it cannot consume queue rows when no configured channel is available.
- [x] GitHub Actions run **#637** passed: **340 tests passed, 0 failed**.
- [ ] Configure and verify the Staging Resend sender/API key, VAPID public/private key pair and subject, and app origin. The signed-in Settings flow now retrieves only the public key from `notification-push-config`; no provider credentials or VAPID keys were added during this work.
- [ ] Configure and schedule the function through `pg_cron`/`pg_net` using the Staging secret API key from Vault. No cron job has been created.
- [ ] Browser acceptance for the click-to-consent prompt, device registration/removal, account-wide disable, email preference/unsubscribe, digest schedule and actual delivery/retry must be recorded before enabling a channel.

**Important:** The database worker controls, dispatcher and authenticated public-key endpoint are deployed, and the Settings/service-worker consent and device-management flow is implemented. No notification cron job exists yet. The current outbox is empty; rollback-only tests left no retained test rows. External delivery remains disabled until provider secrets are verified/configured, a VAPID key is set, the Staging schedule is installed, and two-account browser/provider acceptance passes.


### Latest Staging notification verification — 13 December 2026 (late review)
- [x] Confirmed the five notification migrations from message-trigger repair through channel-aware worker selection are recorded in the BelieversMeet-Staging migration ledger.
- [x] Confirmed the deployed `notification-dispatch` Edge Function is ACTIVE version 1 and its deployed `index.ts` is byte-identical to the checked-in branch source.
- [x] Deployed `notification-push-config` to BelieversMeet-Staging as ACTIVE version 1 with `verify_jwt=true`; its deployed `index.ts` matches the branch source. It validates the signed-in user and active/unblocked profile and returns only the public VAPID key. The endpoint returns `available=false` until a valid public key is configured.
- [x] Settings calls the push-config Edge Function using the signed-in session. The **Enable** button triggers `Notification.requestPermission()` only inside its user-click handler; a page load never opens the permission prompt. Device registration, safe device listing, per-device removal and account-wide disable use the existing owner-scoped RPCs.
- [x] The new `service-worker.js` displays generic notification text, suppresses message contents and validates click-through paths as same-origin before focusing/navigating a tab.
- [ ] No real browser permission, push subscription or provider delivery was exercised during this source/deployment pass. The Edge Function secret store could not be inspected using the connector; verify `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY` and `VAPID_SUBJECT` in the Staging Dashboard before activating push.
- [x] Confirmed browser roles cannot directly read the private preference, push-subscription or outbox tables; authenticated users can call only their own preference/device RPCs, and worker claim/settle RPCs are executable by `service_role` only.
- [x] Ran a rollback-only preference/queue test: an opted-in daily-digest notification created the email-digest work item; a push-only claim did not consume it. Follow-up checks confirmed zero retained test notifications, preferences or outbox rows.
- [x] Confirmed there is no notification job in `cron.job`; the dispatcher has no scheduled invocation and no external provider request was made.
- [ ] Verify the actual Supabase Edge Function secret names/values in the Staging Dashboard. The available connector does not expose that secret store; a query of Vault names alone is not proof that Edge Function secrets are present or absent.
- [x] Added `service-worker.js` with generic lock-screen content and same-origin-only notification navigation. Settings requests browser permission only from the explicit Enable button and provides device list/removal plus account-wide disable.
- [x] GitHub Actions run **#654** passed on code commit `aff629a837523285d36ec1649909fd9712b0e939`: **344 tests passed, 0 failed**.
- [ ] Complete authenticated browser and provider acceptance before enabling or promoting any external channel.
- [x] GitHub Actions run **#654** (run ID `49159399039`) passed on push-consent code commit `aff629a837523285d36ec1649909fd9712b0e939`: **344 tests passed, 0 failed**. The subsequent changes in this section are documentation-only.
- [ ] A fresh Vercel app Preview is still blocked by `api-deployments-free-per-day`; the existing READY deployment is older than this commit and cannot be used for current browser acceptance.


### Accounting end-to-end baseline and native multicurrency gate — 13 December 2026
- [x] Reviewed the live BelieversMeet-Staging Accounting schema, grants, role assignments, currencies, journals, budgets, reconciliations, exchange rates and FX tables for the approved test church.
- [x] Finance Administrator permission checks passed for account read, journal create/post, budget manage/approve, reconciliation manage, accounting settings manage, currency account configuration, FX account mappings and FX valuation management.
- [x] Role boundary checks confirmed Pastor has financial approval/treasurer authority but cannot post journals or manage the Accounting feature gate; Deacon and Church Admin do not inherit journal posting, budget approval or FX-management permissions by default.
- [x] 2026 trial-balance RPC under the authenticated Finance Administrator returned 25 rows, all balanced, with total debits and credits both **UGX 110,000**.
- [x] Posted/reversed journal checks confirmed journal header totals equal journal-line totals, debits equal credits and native-currency snapshot fields are populated.
- [x] Three completed Staging reconciliations were reviewed. Two tie exactly; the third has a UGX 5,000 deposit-in-transit difference documented in the approved reconciliation detail and independently validated by the approval workflow. This is an explained outstanding item, not an unsubstantiated imbalance.
- [x] An approved FY budget exists. Budget-vs-actual reporting is callable by the Finance Administrator; additional live budget/expense workflow acceptance remains required.
- [x] Confirmed the church has UGX functional currency and UGX/USD enabled, but no active USD monetary account, no approved USD-to-UGX closing rate as of the latest open period end, no FX account/fund gain-loss mappings and no FX valuation runs.
- [x] Added migration `20261213202455_accounting_native_multicurrency_feature_gate` with Finance-Administrator-only readiness and audited enable/disable RPCs. It rechecks foreign currency accounts, independently approved closing rates, valid fund gain/loss mappings and non-zero FX positions/unfinished valuation runs. No direct UPDATE grant on `accounting_settings` was added.
- [x] Added an Accounting Settings readiness card. It displays functional/foreign currencies, active foreign monetary-account count, FX-mapped fund count, latest open period end and exact server-returned blockers. Enabling/disabling requires a 10–500 character reason and writes an accounting audit entry.
- [x] Current Staging feature flag remains **disabled**. The Finance Administrator readiness RPC reports these blockers: configure an active USD monetary asset account, add an independently approved USD-to-UGX closing rate, and configure valid realized/unrealized gain/loss account mappings for every active fund. A Pastor account cannot access the Finance Administrator readiness RPC.
- [x] Regression suite passed GitHub Actions run **#648**: **348 tests passed, 0 failed**.
- [ ] Complete a supported USD monetary account configuration using the existing accounting RPC. Do not insert or update ledger accounts directly.
- [ ] Create and separately approve a USD-to-UGX closing rate using the existing exchange-rate workflow. A spot rate is not a substitute for a closing rate.
- [ ] Configure each active fund's realized gain, realized loss, unrealized gain and unrealized loss accounts using the protected FX account configuration RPC.
- [ ] Re-run readiness. Only then should the Finance Administrator enable native multicurrency with an audited reason.
- [ ] After enablement in a rollback-only Staging transaction, test a USD journal with native account-currency snapshots, cross-currency totals, trial balance, FX position calculation, closing-rate valuation, approval/posting, and a subsequent disabling safeguard check. Do not leave diagnostic journals or positions behind.
- [ ] Finish two-account acceptance for journal approval separation, budget approval, native-currency reconciliation, FX rate approval and valuation role boundaries.

The live native-multicurrency switch was **not** enabled by this review. The next Accounting implementation must complete the missing FX setup and transactional tests before the feature can be activated.
