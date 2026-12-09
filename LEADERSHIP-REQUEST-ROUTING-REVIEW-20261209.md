# Public Giving Navigation and Church Leadership Request Routing Review

**Review date:** 9 December 2026  
**Environment:** Staging Supabase and Vercel Preview only  
**Repository branch:** `work/staging-main-integration-public-church-20261209`  
**Pull request:** [#12 – Staging review: Public Church, giving, legal and navigation hardening](https://github.com/adon-cyber/believersmeet-app/pull/12)

> **Timeline note:** Sections 2–5 describe the baseline gaps discovered before the Pastor/Deacon routing implementation. They are historical findings, not the current live state. The implemented state and current Staging verification are recorded in “Implementation and Staging reconciliation” and “Final reconciliation” below.

## 1. Public donor checkout navigation

### Finding

The Public Church page sends donors to the shared `giving.html?church_id=<church UUID>` route. The shared Giving page loads `js/workspace-nav.js`, which renders the authenticated workspace topbar and left sidebar even when the donor has arrived from a public church profile.

### Change prepared on Staging

- A `church_id` query parameter now marks the route as a public donor checkout before the workspace navigation script initializes.
- The workspace navigation renderer exits without creating the workspace shell on that route.
- The donor sees a compact BelieversMeet header and a **Back to church** link pointing to the selected church profile.
- The left sidebar, workspace shortcuts, notification bell, finance chat shortcut and church giving-settings edit control are hidden in public donor mode.
- The existing internal Giving page route without a `church_id` remains in workspace mode for church staff who manage giving settings.
- The donor still uses the same server-side Pesapal checkout flow, destination selection and payment verification. This is a presentation change; it does not bypass authorization or payment checks.

## 2. Existing church leadership foundations

### A. Actual account roles

The Staging database already recognises `pastor` as a canonical profile role:
- `profiles.role` supports `pastor`.
- The Church Admin role-assignment RPC permits an active, unblocked Church Admin to appoint a profile in their own church as `pastor`.
- The RPC verifies the target profile belongs to the same church, prevents self-role changes and protects Church Admin / platform-admin roles.
- Role changes are recorded in `role_audit_log`.

The current Staging profile role counts show no profile currently assigned the `pastor` role. This is an aggregate count only; no member profile was changed during this review.

### B. Public leadership display is not an account assignment

The public `church_leaders` table contains:
- `id`
- `church_id`
- `name`
- `role`
- `bio`
- `image_url`
- `created_at`

At the time of this baseline review, it did not contain a `profile_id` or `user_id`; it was only a public display table. The subsequent Staging migration adds a `profile_id` foreign key to `profiles.id` and a unique index for `(church_id, profile_id)`. The current public renderer selects only display-safe fields, and anonymous users cannot read `profile_id`. A public card still does not grant request access; only the authenticated role and explicit route assignment do.

There is also a `church_document_leaders` assignment table, but it is scoped to important-document access; it is not a general pastoral request-routing mechanism.

### C. The existing permission boundary

The Staging `can_manage_church_content(church_id)` function currently returns true for:
- a platform Super Admin; or
- an active, unblocked Church Admin assigned to that approved church with the required subscription entitlement.

It does not include the `pastor` role. This is an important least-privilege boundary and should not be widened to grant pastors general church administration.

## 3. Existing incoming request types and gaps

| Request source | Current storage / routing | Current access observed |
|---|---|---|
| Public spiritual connection – Learn about Christ | `conversion_requests`, category `learn_about_christ` | Church-Admin content manager / platform admin queue |
| Public spiritual connection – Prayer & Spiritual Guidance | `conversion_requests`, category `prayer_guidance` | Church-Admin content manager / platform admin queue |
| Public spiritual connection – Church Membership | `conversion_requests`, category `church_membership` | Church-Admin content manager / platform admin queue |
| Public prayer submission | `prayer_requests`, `church_id`, privacy and status fields | Church-Admin content manager; member/public visibility is separately constrained |
| Authenticated counseling appointment | `counseling_appointments` | Requester and Church Admin; server RPC sends notifications only to active Church Admin accounts |
| General church inbox inquiry | `inbox` | Church Admin / platform admin; member insertion is scoped to their assigned church |
| Ministry requests | `ministry_requests` | No `church_id` column and no RLS policies in the inspected Staging schema; do not use this as a new pastor queue without a separate data/access review |

### Specific counseling mismatch

The `counseling.html` page is titled **Schedule Counseling with the Pastor**, but the `submit_counseling_appointment` server RPC currently:
1. derives the member's church from the authenticated profile;
2. inserts the appointment without persisting a `church_id` column on the appointment row; and
3. sends the notification only to active, unblocked `church_admin` profiles for that church.

This is a direct reason counseling requests do not currently reach pastors. A safe change must persist or securely derive the church scope for each appointment and add pastor-specific authorization before the pastoral queue can read it.

## 4. Recommended first routing policy

Church Admins retain church-level oversight. Assigned pastoral accounts receive and manage the request types that need pastoral response. If a church has not configured an eligible pastor for a request type, the request remains in the Church Admin queue and is clearly marked as **Awaiting pastoral assignment** rather than being lost.

| Request type | Default recipient | Church Admin oversight |
|---|---|---|
| Learn about Christ / new believer connection | Assigned Pastor(s) | Yes |
| Prayer & Spiritual Guidance | Assigned Pastor(s) | Yes |
| Public prayer requests | Pastor(s) explicitly assigned to prayer requests | Yes, subject to request privacy |
| Counseling appointments | Assigned Pastor(s) | Yes, with confidential-access controls |
| Church Membership / joining | Church Admin / membership team | Yes |
| General public church enquiry | Church Admin | Yes |
| Giving, receipts and payment questions | Finance role / designated finance user | Yes |

The routing implementation now supports these request categories. Routes are intentionally empty by default until a Church Admin explicitly selects eligible same-church recipients.

## 5. Proposed implementation design

### A. Keep account identity authoritative

Use the existing `profiles.id`, `profiles.church_id`, `profiles.role`, `profiles.status` and `profiles.is_blocked` fields to authenticate pastoral users. The current Church Admin UI appoints existing eligible member profiles as Pastor or Deacon through the protected role RPC and links published public leadership cards to that same profile ID. A card never grants inbox access. Demotion, blocking, deactivation or movement to another church removes public listing eligibility, disables invalid routes and closes outstanding assignments.

### B. Explicit route configuration

Add a church-scoped request-routing table managed only by an authorised Church Admin through a validated server-side RPC. It should map a request type to one or more active profile IDs in the same church and record who changed the route and when.

A route must validate that:
- the church is approved;
- the actor is an active, unblocked Church Admin for that church (or platform Super Admin);
- each recipient has an active, unblocked profile in the same church;
- recipients have an allowed role for that request type; and
- a disabled or removed route cannot continue granting access.

### C. Snapshot assignments and notifications

When a request is created, a server-side trigger or SECURITY DEFINER workflow should snapshot the selected recipients into a request-assignment table and create notifications for those users. This preserves who was responsible for a request if the church later changes its routing settings.

Public/anonymous request forms must never receive direct permission to insert into `notifications` or assignment tables. Recipient selection must happen in the trusted database path, not in browser-supplied user IDs.

### D. Separate pastor permissions from Church Admin permissions

Add dedicated helper functions such as `can_view_assigned_church_request(church_id, request_type, request_id)`. Do not add `pastor` to the broad `can_manage_church_content` function.

Pastors should be able to:
- view only the request categories assigned to them;
- view only requests in their own church;
- see sensitive prayer/counseling content only when explicitly assigned and permitted by the request privacy rules; and
- update only the limited pastoral workflow statuses permitted for that request type.

Pastors should not automatically gain access to billing, finance settings, church approvals, member role management, general content administration or unrelated church records. Church Admin oversight remains governed by the existing permission model.

### E. Pastor / Leadership Inbox UI

Create a dedicated Leadership Inbox for `pastor` accounts instead of sending pastors to the full Admin Panel. It should display separate queues for prayer/spiritual guidance, counseling and other explicitly assigned categories, with church identity and request status visible.

The Admin Panel should provide a Church Leadership & Request Routing section where Church Admins can appoint pastors and assign request categories to specific pastoral accounts. A change log should record assignments and route changes.

## 6. Migration and rollout sequence

1. Prepare a migration adding church-scoped request routing and request assignment history. Add `church_id` to `counseling_appointments` and backfill it from each appointment owner's profile, checking for orphaned or inconsistent rows before enforcing the relationship.
2. Add SECURITY DEFINER validation functions and narrowly scoped RLS policies for assigned pastors. Keep Church Admin policies intact.
3. Add trusted insert workflows for request assignment and recipient notification. Ensure requests without a route remain visible to the Church Admin fallback queue.
4. Add Church Admin routing controls and the dedicated Pastor Leadership Inbox.
5. Test role assignment, cross-church denial, unassigned requests, multiple pastors, route revocation, private prayer requests, counseling confidentiality and status changes on a disposable database.
6. Apply to Staging only after migration review, then use test church accounts before Production consideration.

## 7. Current safety status

- No Staging database rows, roles, grants, policies or migrations were changed during this leadership review.
- No actual user has been appointed as a Pastor.
- No request has been rerouted yet.
- The public donor navigation change is frontend-only and is covered by a new static regression test.
- Production remains untouched.


## Approved implementation direction: Pastors and Deacons

### Who appoints whom

1. **First Church Admin:** A person applying to register a church does not choose a role. While the application is pending, the applicant remains an ordinary member account and has no Church Admin powers. The existing Super Admin approval workflow promotes that applicant to the first `church_admin` account only when the church is approved. The registration UI now states this and no longer presents a position/role selector; its legacy position metadata is fixed to `Church Administrator` and is not an authority grant.
2. **Pastors and Deacons:** After approval, the active Church Admin appoints existing active, unblocked member accounts in the same church as `pastor` or `deacon`. The protected `assign_profile_role(uuid,text)` RPC enforces same-church scope, blocks self-role changes and blocks Church Admin/Super Admin appointment by a Church Admin. The assignment is audited in `role_audit_log`. Super Admin retains global administrative oversight.
3. **Request recipients:** Church Admin configures the individual routing categories. A person displayed in a public leadership card is not authorized to receive private requests unless their signed-in account is appointed and explicitly assigned.

### Role responsibilities and routing defaults

| Request type | Pastor | Deacon | Church Admin |
|---|---|---|---|
| Learn about Christ / New Believer | May receive assigned requests | May receive assigned requests | Oversight and fallback |
| Prayer & Spiritual Guidance | May receive assigned requests | May receive assigned requests | Oversight and fallback |
| Public, non-private Prayer Requests | May receive assigned requests | May receive assigned requests | Oversight and fallback |
| Private Prayer Requests | May receive assigned requests | No access | Oversight under existing church permission |
| Counseling Appointments | May receive assigned appointments and approve/decline their own assigned appointment | No access | May review and approve/decline any appointment for their church |
| Church Membership / general enquiries | No default assignment | No default assignment | Primary queue |
| Giving / payment issues | No default assignment | No default assignment | Church Admin oversight; Finance handles finance workflow |

If no eligible Pastor/Deacon is configured for a pastoral category, the new request falls back to the Church Admin queue/notification. Removing or revoking a leader's role prevents their account from accessing assignments. A Deacon never receives private prayer or counseling access by virtue of the role alone.

### Staging implementation in the release branch

- Removed the role/position selector from `register-church.html`; updated `signup.html` to explain automatic first Church Admin assignment.
- Added `deacon` to the protected role assignment function and Church Admin/Super Admin role controls. A privileged assignment requires the target account to be active and unblocked.
- Added migration `20261209080507_church_pastor_deacon_request_routing.sql` with church-scoped routing configuration, request-assignment snapshots, route audit history, request routing triggers, limited Pastor/Deacon inbox RPCs, counseling church scope, and narrowly scoped counseling decision permissions.
- Added `leadership-routing.html` for Church Admins and `leadership-inbox.html` for appointed Pastors/Deacons. Workspace navigation only presents each page to its intended role.
- The Pastor can approve/decline only counseling appointments explicitly assigned to that Pastor. Church Admin retains the existing ability to manage the church's counseling queue. Deacons cannot act on counseling appointments.
- No default recipient routes are configured by this migration, and no existing member is automatically promoted to Pastor or Deacon. A Church Admin must appoint eligible accounts and explicitly configure routes.

### Validation and release boundary

- GitHub Actions on the latest branch head: **61 tests passed, 0 failed**.
- Migration compiled on disposable Neon branch `bm-leadership-routing-validation-v3-20261209`; the compile copy omitted only the Supabase-specific database-owner guard and function ownership statements because Neon connects as its database owner. The committed Supabase migration remains unchanged and retains the `postgres` preflight.
- A subsequent rollback-only Staging integration transaction exercised temporary Pastor/Deacon assignments, request creation, route matching, inbox retrieval, request-status updates and counseling approval/denial. It was rolled back completely. Interactive browser verification with dedicated approved test accounts remains outstanding.
- The current Staging schema now includes `church_leaders.profile_id` and the leadership-profile eligibility sync trigger. Read-only permission checks confirmed anonymous users cannot select `profile_id`, while the public page can still read the display-safe columns. These are live Staging objects, not Neon-only replay objects.
- The routing and privacy migrations are already applied to Staging; this review did not apply them again. No real member was promoted, no permanent route was configured and no new synthetic request data was retained. Production remains untouched.


## Implementation and Staging reconciliation – 9 December 2026

### Appointment authority confirmed

- Church Registration has no role selector. The applicant remains a member while the church is pending.
- The existing protected Super Admin approval workflow provisions the applicant as the first Church Admin only after the church is approved.
- An active, unblocked Church Admin may appoint active, unblocked profiles in the same approved church as Pastor or Deacon. Only the Super Admin may appoint/change Church Admins.
- Deacon is included in the protected profile-role RPC and the Admin/Super Admin role controls.

### Request policy

| Request | Recipient | Restrictions |
|---|---|---|
| Learn about Christ / New Believer | Pastor and/or Deacon | Same-church active account, explicit route assignment |
| Prayer & Spiritual Guidance | Pastor and/or Deacon | Same-church active account, explicit route assignment |
| Public Prayer Request | Pastor and/or Deacon | Deacon only for non-private requests |
| Private Prayer Request | Pastor only | Explicit route assignment; Church Admin oversight remains |
| Counseling | Pastor only | Assigned Pastor or Church Admin may approve/decline; Deacons excluded |
| Church Membership | Church Admin | Existing Admin review queue |
| General church enquiry | Church Admin | Existing inbox path |
| Giving / payment issue | Finance workflow | Not part of pastoral inbox |

Church Admins receive oversight notices even when a pastoral route is configured. An empty route falls back to the Church Admin queue. Routing edits are audited. When a leader is demoted, blocked, deactivated or moved to another church, the public card is removed, invalid routes are disabled and open assignments are closed.

### UI delivered on the Staging work branch

- Church Admin member management offers Pastor and Deacon appointment.
- The Church Admin-only Leadership Routing page configures recipients for the request categories and independently publishes/hides verified appointed profiles on the public leadership board.
- The Pastor/Deacon Leadership Inbox calls only the assignment-scoped RPC. It does not query private request tables directly.
- Assigned Pastors have Approve/Decline actions for counseling. The protected counseling status RPC is shared with the existing Admin screen; a decision closes all Pastor assignments and notifies the requester.
- The counseling submission confirmation now states that the assigned pastoral team and Church Admin receive the request.

### Staging database state

The live Staging migration ledger contains version `20261209080507` named `church_pastor_deacon_request_routing`, and the current work branch contains the canonical source file `supabase/migrations/20261209080507_church_pastor_deacon_request_routing.sql`. The public-leader privacy migrations are aligned to ledger versions `20261209081434` and `20261209081535`. The earlier repository/database migration-history mismatch is resolved; do not reapply these versions to Staging.

Current Staging counts are zero for Pastor profiles, Deacon profiles, configured routes, request assignments, route audit rows and profile-linked public leadership cards. Therefore the new pages are ready for setup, but no real leader has been appointed and no request category is actively assigned. No Staging database migration was reapplied and no profile/request data was changed in this follow-up.

The expanded SQL compiled on a disposable Neon branch. Its disposable data exercise passed for Pastor/Deacon assignment, public/private prayer separation, routing fallback, assignment revocation and board cleanup. The counseling decision path is implemented and covered by static CI, but still needs a real disposable authenticated Pastor/Deacon flow test before a production release. Do not test with an actual member request or Production account.


## Final Staging application and rollback-only integration verification

**Staging migration ledger:** `20261209080507_church_pastor_deacon_request_routing` — applied successfully to Supabase Staging project `namosoubpvwbspuczzqj` on 9 December 2026. The repository migration filename is aligned to the exact ledger version so a later CLI push will not attempt to apply the same migration again.

Post-application checks:
- All 3 new request-routing tables exist with RLS enabled.
- 5 new routing/scope/notification triggers are installed.
- The protected request, routing, role and counseling functions are SECURITY DEFINER with empty search paths.
- Anonymous users cannot select route/assignment tables or execute the leadership inbox RPC.
- Authenticated route/assignment reads remain filtered by RLS.
- Existing counseling rows were church-scoped; the Staging row count after backfill showed zero counseling appointments with a missing church ID.
- Existing role state is unchanged: 0 Pastor profiles and 0 Deacon profiles.
- Routing remains unconfigured by default: 0 routes, 0 assignment rows and 0 routing-audit rows after tests.

### Rollback-only Staging integration test

A transaction used existing He Reigns Staging test profiles to temporarily appoint a test member as Pastor and a test Finance account as Deacon, set routes, submit synthetic new-believer, guidance, membership, public/private prayer and counseling requests, call both inboxes and execute the counseling decision. The entire transaction was rolled back.

Observed within that transaction:
- Pastor inbox contained 5 requests, including private prayer and counseling.
- Deacon inbox contained 3 requests: new believer, prayer guidance and public prayer. It contained no private prayer and no counseling.
- The Pastor successfully approved the assigned counseling appointment; the appointment status became `Approved`, that Pastor's counseling assignment closed, and the requester notification was present.
- The Deacon's attempt to approve counseling was denied by the database authorization path.
- The Deacon could mark an assigned new-believer request as contacted.
- 8 request-assignment notifications were created for the assigned Pastor/Deacon recipients during the test transaction.
- Church Admin oversight notifications were also created for conversion/prayer requests, including requests that were assigned to leaders. Membership requests therefore remain in the Admin oversight queue; Admin is not removed from the workflow.

After rollback, independent counts confirmed no new Pastor/Deacon roles, route rows, assignment rows, synthetic requests or test notifications were persisted. The three original He Reigns test profiles retained their original roles.

**Current leadership-card boundary:** Public leadership cards are linked to real appointed profiles through `church_leaders.profile_id`, but they still do not grant permissions. Public rendering uses only display-safe columns, and anonymous SELECT of `profile_id` is denied. Authenticated Church Admin management uses the protected roster/listing RPCs; request access continues to rely on explicit assignments. Current Staging has zero linked leader cards because no Pastor or Deacon has yet been appointed and published. Production was not modified.


### Preview deployment note – 9 December 2026

The current reviewed PR head is the latest head shown on [Staging integration PR #12](https://github.com/adon-cyber/believersmeet-app/pull/12). The latest READY Staging Preview is deployment `dpl_BgGQxhRsikNeWvqJTb9ahE6oJdXf`, commit `d7a2743c77abbaee00431be76b21020c1d19bd37`, at `https://believersmeet-app-git-work-70ed49-adoniakasango-3522s-projects.vercel.app`. Only documentation, migration-file alignment and regression-test changes were committed after that Preview; no HTML or JavaScript application files changed. The frontend in that Preview therefore matches the current PR head. Vercel's daily free deployment limit currently blocks a fresh deployment; the existing READY Preview remains usable for browser QA. Production has not been touched.


### Final release validation (9 December 2026)

- GitHub Actions run **#138** on the reviewed release branch completed successfully: **62 tests passed, 0 failed**.
- Staging schema and rollback-only request-routing verification were completed after the migration was applied.
- The latest Vercel Preview deployment is READY; registration, Leadership Routing, Leadership Inbox, Public Church and Public Giving returned HTTP 200 in preview checks.
- The PR remains a draft pending human browser review of the role appointment and routing screens. Production has not been changed.


### Public leadership ID privacy hardening – 9 December 2026

The live Staging `church_leaders` table originally granted anonymous table-wide SELECT, which also exposed the new internal `profile_id` link. This was corrected with applied Staging migrations `20261209081434_restrict_public_church_leader_profile_ids` and `20261209081535_restrict_public_church_leader_table_select`: anonymous table-wide SELECT is revoked and only the display-safe columns (`id, church_id, name, role, bio, image_url, created_at`) are granted. The internal `profile_id` remains selectable to authenticated Church Admin functions/accounts only. Read-only permission verification returned anonymous `profile_id` SELECT = false, anonymous `name` SELECT = true and authenticated `profile_id` SELECT = true.

The Public Church leadership query now explicitly selects only the display-safe columns, and a regression test enforces this. The latest GitHub Actions run #144 passed **63/63 tests**: https://github.com/adon-cyber/believersmeet-app/actions/runs/48259494597.

**Preview status:** the latest READY Preview already contains the current display-safe Public Church leadership query. The later commits contain no frontend source changes, so this Preview can be used to inspect the leadership board and other current frontend changes. A new deployment remains blocked by the daily Vercel free-plan quota.

## Final reconciliation – 9 December 2026

- Live Staging contains the matching migration versions `20261209080507`, `20261209081434` and `20261209081535`; the canonical source files are present on the integration branch.
- Verified Staging counts remain 0 Pastor profiles, 0 Deacon profiles, 0 configured routes, 0 request assignments and 0 linked public leadership cards. No leader assignment or route setup has been performed on a real account as part of this review.
- Anonymous users cannot select `church_leaders.profile_id`; the public view reads only display-safe columns. The role/assignment RPCs enforce authenticated, same-church eligibility and Pastor/Deacon inbox access remains assignment-scoped.
- The current PR-head GitHub Actions run is successful. The latest READY Preview is [the Staging integration Preview](https://believersmeet-app-git-work-70ed49-adoniakasango-3522s-projects.vercel.app); its frontend is the same as the current PR because later commits only changed documentation, migration-file alignment and tests.
- A Church Admin must still complete the real browser acceptance test using approved Staging test accounts. Do not use real private prayer/counseling submissions or Production accounts for this test.
- The main consolidated audit, including cross-system risks and remaining payment, event, browser and legal acceptance checks, is maintained in [SYSTEM-REVIEW-20261209.md](SYSTEM-REVIEW-20261209.md).

---

## Final Staging integration update — 9 December 2026

- Current protected Staging HEAD is `0190f995372ab89c659a16a9c7998c38fa98f77f`; Production `main` remains unchanged at `c582755f2c921d5d12001f829d71cf43c2916fa0`.
- PR #13 integrated the one-to-one and group video-call work; PR #15 integrated the Singles Corner page; PR #16 integrated Events Finance, private attendee photos, coupons and buyer-only ticket tracking; PR #17 added Free-event registration confirmation; PR #18 removed the two critical SECURITY DEFINER view findings; PR #20 pinned the shared `updated_at` trigger search_path.
- Leadership migrations `20261209080507`, `20261209081434` and `20261209081535` remain in the 48-version Staging ledger. The later PRs did not alter the Pastor/Deacon routing model.
- Staging still has 0 Pastor profiles, 0 Deacon profiles, 0 configured leadership routes, 0 request assignments and 0 linked public leadership cards. No real account roles or route rows were created during this review.
- The final full static/syntax suite passed 142/142. The latest shareable READY Preview was validated against the Staging Supabase project and returned HTTP 200 for the leadership routing/inbox and other core page routes. Use the Preview link in the main system review; it expires on 10 December 2026.
- The public leadership view continues to expose display-safe fields only. Anonymous SELECT of `church_leaders.profile_id` remains denied. Pastor/Deacon access stays same-church, active-account and assignment-scoped; counseling decisions remain Pastor-only.
- Browser acceptance with approved dummy accounts is still outstanding. In particular, verify Church Admin appointment, routing categories, Pastor/Deacon inbox boundaries, Admin oversight/fallback and Pastor-only counseling decisions. Do not use real private prayer/counseling submissions or Production accounts.
- The main system review now contains the consolidated release boundary, database/security status, Vercel Preview, migration-source mismatch and all remaining manual/legal gates.
