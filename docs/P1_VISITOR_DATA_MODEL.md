# P1 Visitor Data Model and Access Contract

**Status:** implemented as a source-only candidate on PR #47; not applied to Staging or Production  
**Date:** 16 December 2026 (Africa/Kampala)  
**Repository:** `adon-cyber/believersmeet-app`  
**Working branch:** `work/p1-visitor-attendance-20261216`  
**Staging target:** BelieversMeet-Staging (`namosoubpvwbspuczzqj`) — read-only review only

## 1. Design decision

BelieversMeet already has three related but separate foundations:

1. Private service and small-group attendance with an anonymous visitor count.
2. Consent-based new-believer/prayer-guidance connection requests and assigned pastoral follow-up.
3. Public church discovery and event registration/ticket admission.

P1 must connect these experiences without merging their records or weakening their access rules.

**Recommended direction:** add a dedicated, private, church-scoped visitor journey for people who explicitly request welcome/follow-up. Keep anonymous attendance totals in the existing attendance session record. Keep event-ticket admission in its current private ticket-check-in ledger. Keep prayer, counselling and new-believer follow-up in their existing purpose-specific workflows.

A person who does not consent to follow-up must not have their name, phone or email stored in the visitor CRM. They may still be counted in the existing anonymous visitor total by an authorised attendance manager.

## 2. Proposed private data model

The following are logical entities and suggested fields. Names and exact data types are subject to SQL review and isolated runtime validation. Nothing in this document has been applied to Staging.

### 2.1 Visitor profile — `private.church_visitors`

| Field | Purpose |
|---|---|
| `id` | Random UUID primary key |
| `church_id` | Owning approved church; required for every record |
| `display_name` | Visitor-provided name; required only for a consented follow-up record |
| `email` | Optional contact email; collect only for the stated follow-up purpose |
| `phone` | Optional contact phone; collect only for the stated follow-up purpose |
| `preferred_contact_method` | Optional channel explicitly selected by the visitor |
| `follow_up_consent_at` | Timestamp of the visitor's affirmative consent |
| `consent_version` | Version or identifier of the consent text shown at submission |
| `consent_purpose` | Fixed, narrow purpose such as church welcome/follow-up; not general marketing |
| `consent_withdrawn_at` | Timestamp if permission is withdrawn |
| `capture_source` | Controlled values such as QR, staff-assisted, or event referral |
| `linked_profile_id` | Nullable canonical verified BelieversMeet profile after a separate human-confirmed linking step |
| `created_at`, `updated_at` | Server-controlled timestamps |

**Important constraints:**
- Only create an identifiable visitor profile after affirmative follow-up consent. Do not create a visitor profile with a false/default consent value just to store a name.
- Do not store date of birth, gender, home address, health data, counselling content, welfare details, children's details or unrelated notes in this table.
- Do not automatically merge two visitor records because their names, phone numbers or email addresses look similar. Families may share contact details and different people may share names.
- Keep duplicate candidates as separate records until an authorised human reviews them.
- Do not add browser-readable policies or direct grants on this private table.

### 2.2 Visit history — `private.church_visitor_visits`

| Field | Purpose |
|---|---|
| `id` | Random UUID primary key |
| `church_id` | Denormalised tenant key used in every scope check |
| `visitor_id` | Visitor profile reference |
| `attendance_session_id` | Optional reference to an existing church-service session |
| `source_event_id` | Optional event attribution; does not represent ticket admission |
| `visit_type` | Controlled values for service, event-originated visit or other church visit |
| `visited_at` | Actual visit timestamp |
| `recorded_by` | Optional authorised staff profile |
| `created_at` | Server timestamp |

- Each real return visit is a separate visit record.
- For a service session, the server validates that the session belongs to the same church and is a church-service session, not a small group owned by another church.
- Event attribution is informational. Event registration and ticket admission continue to use their existing records.
- If a visitor has not consented to identified follow-up, do not create a visit row tied to a person. Keep only the anonymous aggregate count already supported by Attendance.
- Add a transaction-safe duplicate guard for the same visitor and service session, while still allowing legitimate later visits and separate events.

### 2.3 Follow-up assignment — `private.church_visitor_assignments`

| Field | Purpose |
|---|---|
| `id` | Random UUID primary key |
| `church_id`, `visitor_id` | Required owning scope |
| `assigned_profile_id` | Active same-church worker receiving this specific assignment |
| `assigned_by` | Authenticated administrator who created/reassigned the work |
| `assigned_at` | Server timestamp |
| `due_at` | Optional follow-up deadline |
| `status` | Controlled lifecycle: active, completed, declined, revoked |
| `closed_at`, `closed_by` | Closure metadata |

- Only an authorised church administrator may create, revoke or reassign visitor work.
- A worker receives access only to the visitor record explicitly assigned to them, not to the entire church visitor list.
- Assignment requires an active, unblocked profile in the same approved church. The server must recheck this when reading or updating the assignment.
- Revocation, worker blocking, deactivation or loss of church membership removes access.
- Do not introduce a new broad profile role in this first release. Explicit assignment is the access grant.

### 2.4 Follow-up activity — `private.church_visitor_followup_log`

Suggested append-only events:
- `assigned`, `reassigned`, `follow_up_scheduled`
- `contact_attempted`, `contacted`, `meeting_scheduled`
- `completed`, `declined`, `assignment_revoked`
- `consent_withdrawn`

Store only operational metadata: actor, visitor, assignment, contact method, controlled outcome, next due date, bounded operational note and server timestamp. The operational note must explicitly forbid counselling assessments, diagnosis, safeguarding reports, welfare case details and sensitive family information. Those belong in their separately governed workflows.

### 2.5 Audit history — `private.church_visitor_audit_log`

Append-only record of creation, assignment changes, contact-data changes, consent withdrawal, member linking, anonymisation/deletion and authorised corrections. Store actor, church, visitor reference, action, timestamp, reason and minimal before/after metadata. Avoid copying raw contact details into audit snapshots.

## 3. Consent and public intake contract

### Visitor-facing experience

A public church QR code or public church page can open a short, mobile-first welcome form. It should clearly state:
- which church will receive the details;
- that providing details is optional;
- that details are used only for the requested church welcome/follow-up;
- what contact methods are available;
- how to withdraw the request.

The form should separate two choices:
1. **Continue without follow-up:** no name or contact detail is sent or retained in the visitor CRM. The church may record an anonymous count using the existing Attendance workflow.
2. **Request a welcome/follow-up:** the visitor affirmatively consents, supplies a name and at least one chosen contact method, and submits the form.

Do not bundle consent with general BelieversMeet marketing, unrelated notices or a church's other ministry follow-up.

### Server-side intake

- Use a dedicated server-side endpoint/Edge Function; never expose a Supabase service-role key in browser code.
- No public read access and no direct `anon` table INSERT/UPDATE/DELETE privileges on visitor tables.
- Validate that the target church is approved and accepts visitor intake.
- Bound text lengths, contact formats, request size and submission frequency.
- Rate-limit by a privacy-preserving server-side IP fingerprint and use a generic response to avoid visitor enumeration.
- Verify the consent flag, exact consent version and required contact detail before saving.
- Return only a generic acknowledgement and non-sensitive status; never return the visitor row or a contact-list lookup result to an anonymous browser.
- Keep secrets and trusted writes within the server runtime. Log only safe diagnostic identifiers, not raw contact data.
- Do not depend on a paid CAPTCHA, SMS or WhatsApp provider for the first release.

## 4. Permission matrix

| Actor | Read | Create | Update/action |
|---|---|---|---|
| Anonymous visitor | No visitor records | Submit one consented intake through the rate-limited server endpoint | No access after submission; no lookup or enumeration |
| Unassigned member | No visitor PII or follow-up | No | No |
| Assigned worker | Only records assigned to their active profile in their own approved church | No new visitor identity record | Record limited follow-up activity and close their assigned work within the permitted lifecycle |
| Church Admin / authorised visitor supervisor | All visitor records for their own approved church | Staff-assisted consented record with evidence, or review of public intake | Assign/revoke/reassign, review, correct and perform audited membership linking |
| Member linked to a visitor record | Their own approved profile/member information, not the church's internal notes | No | Request correction/withdrawal through an authorised route; no self-promotion of access |
| Super Admin | No routine visitor PII access by default | No | Platform-level intervention only through a separately authorised, reasoned and audited support process |

All permissions must be enforced by Postgres RLS and scoped SECURITY DEFINER RPCs/Edge Functions. UI navigation and hidden controls are not security boundaries.

### Use existing permission helpers — with an explicit platform-admin exclusion

A fresh read-only inspection of the live Staging definition showed that `public.can_manage_church_content(p_church_id)` returns true for either the same-church Church Admin **or** `public.is_super_admin()`. It also checks approved church state and subscription entitlement.

That helper must **not** be called alone to authorise access to visitor contact details, because it would grant Super Admin the same visitor PII access as a Church Admin. Instead, add a narrowly scoped visitor-specific helper, for example `private.can_manage_church_visitors(p_church_id)`, which checks all of the following explicitly:

- `auth.uid()` is not null;
- the current profile ID equals `auth.uid()`;
- `profiles.church_id = p_church_id`;
- `profiles.role = 'church_admin'` (no `is_super_admin()` alternative);
- profile status is `active` and `is_blocked IS FALSE`;
- the owning church status is `approved`;
- the existing private subscription-entitlement helper returns true.

The helper is `SECURITY DEFINER`, owned by the database owner, uses an empty search path, and is executable only by the required database functions/owner. Do not grant it directly to browser roles. This intentionally keeps platform governance separate from church visitor-contact administration.

Assigned-worker access remains a separate visitor-specific check. Do not reuse `public.can_view_assigned_church_request` because it is explicitly limited to Pastors/Deacons and request categories for new-believer/prayer-guidance, prayer requests and counselling.

Do not use the financial role/permission catalogue for non-financial visitor access. No direct table grants are needed for browser roles; private tables should remain reachable only through controlled functions/Edge Functions.

## 5. Membership linking

- Creating a visitor record never creates a Supabase Auth user or a public member profile.
- Membership registration and church joining continue through the existing verified-email/OTP process.
- Linking is a separate audited operation after the person has a verified account and the church confirms the match. The Church Admin records a short identity-confirmation reason; the operation does not create an Auth user or alter membership.
- Exact same-email matching can propose a candidate for human review, but similarity alone cannot link or merge records. Phone numbers may be shared by family members.
- The Church Admin-only picker and link RPC expose only active, verified, email-confirmed, unblocked member profiles in the same church; Church Admin profiles and all platform-admin allowlist IDs are excluded. The server rechecks these conditions during linking.
- Keep the visit history and a traceable link/unlink audit. Do not silently discard the visitor record or create a duplicate Auth identity.

## 6. Retention, withdrawal and sensitive-data safeguards

- The church must explicitly approve a retention period between 30 and 3,650 days before public intake can be enabled. The database does not choose a church's retention period.
- A PostgreSQL `pg_cron` job named `believersmeet-church-visitor-retention` runs daily at **23:15 GMT / 02:15 Africa/Kampala**. It calls the service-owned retention runner, which anonymises expired contact records, clears operational notes and revokes active assignments.
- The migration performs one initial retention sweep after registering the daily job. It records a database heartbeat in `private.church_visitor_retention_control`.
- Public and staff-assisted identifiable intake, and the Church Admin opt-in action, require a successful retention heartbeat within the last **36 hours**. If the scheduled job fails or goes stale, new visitor contact capture is blocked and the public opt-in configuration is hidden. Existing records remain available only through the authorised Church Admin / assigned-worker permissions so administrators can resolve the operational issue.
- The Church Admin workspace displays the last successful run and the 02:15 Kampala schedule. It must not claim intake is ready when the heartbeat is missing or stale.
- A visitor can withdraw follow-up consent. The operational response stops further contact, clears contact details and free-text operational notes, revokes active assignments, and records a non-PII audit event. Minimal action metadata remains for accountability. This happens immediately; it does not wait for the retention job.
- Keep minimal non-identifying attendance aggregates if appropriate and approved; do not keep contact details in the audit trail.
- Do not store or expose children's records, counselling notes, pastoral case assessments, prayer content, welfare/benevolence details or medical information in the visitor CRM.
- Reports must use aggregate counts and appropriate role scope. Exporting names, phone numbers or emails requires a defined business purpose, permission and audit event.
- No third-party marketing use or cross-church sharing.

## 7. Core state transitions

Suggested profile journey:
- `submitted` → `unassigned` → `assigned` → `contact_attempted` → `contacted` → `follow_up_scheduled` → `completed`
- A visitor may return at any point; each return adds a visit event without creating a new identity.
- `declined`, `consent_withdrawn` or `assignment_revoked` stop the relevant follow-up path.
- Membership linking is an independent audited milestone, not an automatic status change based on attendance count.

Use controlled server-side transitions; the browser cannot set arbitrary statuses or forge actors/timestamps.

## 8. Acceptance tests before Staging rollout

1. Anonymous intake accepts only an approved church, valid bounded input and current affirmative consent.
2. Invalid or absent consent causes no identifiable visitor record to be stored.
3. Anonymous clients cannot read, enumerate, modify or delete visitor records.
4. Rate-limited/replayed submissions do not create duplicate visitor profiles or visit records.
5. Church A administrators and workers cannot read or change Church B records.
6. Unassigned same-church workers cannot read visitor contact details.
7. Assigned worker can see only assigned records and cannot reassign or reveal the church-wide register.
8. Removing the assignment or deactivating/blocking the worker immediately prevents further reads/actions.
9. Follow-up events record the authenticated actor and server timestamp; arbitrary statuses and excessive notes are rejected.
10. Consent withdrawal stops future contact and follows the approved anonymisation/deletion rules.
11. A visitor's second or later visit adds history without creating another identity.
12. A verified member can be linked only after human confirmation; wrong-church, inactive, unverified or duplicate links are rejected and audited.
13. Visitor intake cannot alter attendance counts, event tickets, Pesapal transactions, prayer requests or counselling records.
14. Logs and reports do not expose raw contact data to unauthorised roles.
15. Mobile form works on a slower connection and safely handles retries.

## 9. Recommended implementation defaults and remaining policy gates

The following are the safest practical defaults for the first release:

1. **Church intake is opt-in.** Public visitor intake is disabled for each church until a Church Admin explicitly enables it, the church's consent text is approved and a retention period/process is configured. Approved status alone does not turn on intake.
2. **Assignment is explicit and narrow.** A Church Admin may assign a specific consented visitor record to an active, unblocked member of the same approved church. The assignee sees only that visitor while the assignment is active. This does not add a new profile role or grant a visitor-directory view.
3. **Entry points start church-specific.** The first release supports a church QR code and a public-church page welcome link. An event page may open the same church intake form and pass an event-origin reference for attribution only; the server verifies that event belongs to the church. It does not create an event registration, ticket, or event admission check-in.
4. **Attendance time is inherited from the session.** When the visit is linked to a service session, use the existing validated session timestamp and church timezone. Do not infer a missing church timezone from the visitor's device or from a nearby church.
5. **Church-approved retention with an enforced health gate.** Each church chooses a retention period in the supported 30–3,650 day range and approves its withdrawal/deletion procedure. The visitor retention job runs daily at 02:15 Africa/Kampala. Public and staff-assisted intake remain blocked unless a successful retention heartbeat is no older than 36 hours.

### Draft visitor consent text for review

> **Request a church welcome**
>
> By selecting “Request a church welcome”, I agree that **{Church Name}** may use the contact details I provide to contact me about my visit and ways to connect with this church. This is optional and is not permission for general marketing. I can withdraw my request by contacting the church through its published contact details.

The final text and consent version owner should be approved by the church before the form is enabled. The form must make the anonymous/no-follow-up option equally clear.

### Remaining approval gates

- Approve the final consent wording and who owns/version-controls it.
- Each church approves its own retention duration and withdrawal/deletion procedure.
- The Church Admin explicitly enables intake only after the above settings are complete.
- Complete the final live schema/ledger and role-permission comparison against the migration baseline immediately before a separately authorised Staging rollout.

## 10. Non-deployment statement

The visitor data model, private-table migration, consent-bound RPCs, retention schedule, server intake Edge Function, and Church Admin/assigned-worker/public welcome UI now exist as candidate source on `work/p1-visitor-attendance-20261216` / PR #47. They have **not** been applied or deployed to BelieversMeet-Staging, the general Preview alias or Production. The existing Staging attendance tables and workflows have not been modified. A fresh Preview/browser acceptance and separately authorised Staging schema, migration-history, permission and backup review are still required before rollout. Production remains excluded.
