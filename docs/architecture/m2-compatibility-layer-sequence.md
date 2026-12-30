# M2.4 compatibility layer — implementation sequence

Status: M2.3 through M2.4-G1 passed in the combined disposable PostgreSQL 17 migration chain. M2.4-G2/G3 Visitor CRM, aggregate reporting and export-audit passed in the dedicated P1+G2+G3 PostgreSQL 17 runtime. All nine M2 feature/security workflows passed on branch head `a560f56abe47373cb4e8b6ec7ecb0d48ee3aec86` on 30 December 2026. The shared branch selector serves Accounting, Attendance, Groups and Pastoral Care; Visitors uses dedicated Branch Admin and assigned-worker branch options. Church Dashboard, central Admin Console, browser acceptance and Staging release preflight remain open. No M2.3/M2.4 SQL has been applied to Staging or Production.

## Goal

Move authorization from the assumption that `profiles.church_id` is the user's only church to explicit organization and branch membership, while keeping the existing application working throughout the transition.

M2.4 is not a global schema rewrite. It is a sequence of narrowly scoped database changes, with a feature-specific acceptance suite for each set of helpers.

## Existing application flows verified on Staging

| Flow | Current database behavior | M2.4 requirement |
|---|---|---|
| Submit new church application | `submit_church_application` inserts a pending `churches` row, then updates applicant `profiles.church_id` and `is_approved=false` | Provision one pending organization and primary branch after church insert; profile lifecycle sync creates the legacy branch/org membership |
| Approve application | `approve_church_application` calls `assign_profile_role(...,'church_admin')`, approves the church/profile, then inserts `church_subscriptions` without `organization_id` | Create the organization owner from the approved applicant and populate subscription `organization_id` transactionally |
| Join by church code | `join_church_by_code` changes `profiles.church_id` and `is_approved=true` through a transaction-bound authorization row | Continue to support the current primary-branch join while synchronizing explicit membership |
| Join a second branch | No current explicit second-branch join flow; legacy profile join rejects users who already have `church_id` | Add a separate branch invitation/acceptance RPC which inserts explicit membership and does **not** change `profiles.church_id` |
| Resubmit application | Church status returns to pending and applicant `is_approved=false` | Update organization/branch lifecycle state; keep assignments as history but deny operations until approved/entitled |
| Change profile role | `assign_profile_role` updates `profiles.role` through a one-use transaction authorization | Synchronize only the legacy-primary-branch mirror role; do not change explicit assignments in other branches |
| Delete profile | Existing finance/pastoral cleanup triggers run before foreign-key cascades | Revoke all account-dependent privileges, preserve the existing pastoral retention/audit behavior, and allow membership/role rows to cascade or be tombstoned safely |

## M2.4-A — Provision organizations for new churches

**Candidate implemented; not applied.** Migration: `20261229180000_m2_organization_provisioning_compatibility.sql`. Read-only acceptance script: `supabase/tests/m2_organization_provisioning_compatibility.sql`.

The candidate adds a private security-definer provisioning function and an `AFTER INSERT ON public.churches` trigger. Within the church-insert transaction it creates the organization, primary branch and initial billing account, then pre-provisions the applicant's organization and branch memberships with `legacy_profile_link` provenance. It does not change `profiles.church_id` or any profile field; the existing transaction-bound profile-link authorization remains responsible for that later update.

An `AFTER UPDATE OF churches.status` trigger keeps the affected branch status synchronized and derives organization status from all branches. Any approved branch keeps a branch-derived organization active. An explicit organization-wide status override is protected by `church_organizations.status_control='administrator'`; future organization-management RPCs must set that mode when intentionally suspending or closing the entire organization.

The same lifecycle trigger assigns the initial Organization Owner only when the existing approval sequence has already promoted the applicant to an active, unblocked `church_admin` on that exact branch, and both organization and branch membership rows exist. A pending application does not receive an Owner role.

The candidate also installs a private `BEFORE INSERT OR UPDATE OF church_id, organization_id` subscription mapper. It fills the new `organization_id` for the existing approval RPC's old insert shape and rejects a bill-to branch/organization mismatch. Its trigger name is ordered before `trg_snapshot_church_subscription_pricing_version`, so the existing pricing snapshot runs after the organization ID is resolved. The approval RPC and its 60-day trial calculation are not rewritten in this phase.

The existing church application status-history, moderation, currency and identity triggers remain in place. Candidate review has only been static; PostgreSQL execution and the full application flow are not yet verified. M2.4-B is still required to synchronize the applicant's membership approval and billable snapshots after the approval function updates the profile.

## M2.4-B — Synchronize legacy profile membership

**Candidate implemented; not applied.** Migration: `20261229190000_m2_profile_membership_lifecycle.sql`. Read-only acceptance script: `supabase/tests/m2_profile_membership_lifecycle.sql`.

The candidate adds global account-eligibility snapshots to both organization and branch memberships: `profile_status_snapshot` and `profile_is_blocked_snapshot`. These are deliberately distinct from organization/branch `membership_status`, so a global account block can deny access without overwriting a separate invitation's branch state. It backfills the snapshots from existing profiles before installing the profile lifecycle trigger.

All future authorization and billing queries must require an eligible account snapshot (`profile_status_snapshot='active'` and `profile_is_blocked_snapshot=false`) in addition to the branch/organization membership state. The trigger does not automatically change explicit branch membership status to suspended, and it must not re-enable `revoked` or `removed` memberships. `is_billable_member` remains the profile-role marker; account eligibility and an active/non-retired branch membership are separate billing filters.

The private `AFTER INSERT OR UPDATE OF church_id, role, status, is_blocked, is_approved` trigger:

- Ensures a profile's non-null legacy `church_id` has its organization and branch membership rows, using `legacy_profile_link` provenance.
- When the legacy pointer changes, retires only the old `legacy_profile_link` branch membership. A separate `branch_invitation` or `administrator_assignment` row is preserved.
- Synchronizes `is_approved` only on the legacy primary-branch mirror. Explicitly invited branch approvals remain branch-specific.
- Synchronizes `is_billable_member` from the current legacy profile role and account-level status/block snapshots across all memberships.
- Preserves `left`, `revoked`, and `removed` branch membership states on ordinary profile updates; an authorized legacy primary-branch pointer change can re-establish only the corresponding legacy mirror.
- Retires a branch-derived organization membership only when the user has no remaining non-retired branch memberships and no active organization role assignment.

The trigger does not change `profiles.church_id` or any profile field. It runs after the existing profile-link authorization guard. It does not yet change branch role assignments, financial roles, Pastoral Care routes, or feature authorization helpers.

## M2.4-C — Synchronize legacy profile-role mirrors

**Candidate implemented; not applied.** Migration: `20261229200000_m2_profile_branch_role_mirror.sql`. Read-only acceptance script: `supabase/tests/m2_profile_branch_role_mirror.sql`.

The private profile-role synchronizer runs after the M2.4-B membership trigger (the trigger names are intentionally ordered alphabetically). It mirrors only:
- `profiles.role='church_admin'` → `branch_admin`;
- `profiles.role='pastor'` → `pastor`;
- `profiles.role='deacon'` → `deacon`.

It only writes `branch_role_assignments` rows with provenance `legacy_profile_role`. A change to the primary `church_id` retires only the prior legacy role mirror. A profile role change retires the old mirror and creates the new role mirror. Non-active/blocked accounts or non-active branch membership suspend the mirror; reactivation may restore a suspended legacy mirror, but it will not restore a revoked role grant. A fresh grant after a previous revocation requires a profile-role change event.

Explicit `branch_invitation` / `administrator_assignment` roles are not updated or revoked by this trigger. Finance remains exclusively in `church_financial_user_roles`; the global `finance` profile role never maps into the branch-role catalogue. Organization Owner is a separate organization role provisioned by the approved-applicant lifecycle, not by this profile role mirror.

Branch-role assignments may remain active while a church is pending, matching the M2.3 separation between role assignment and operational authorization. Feature helpers must still enforce that the specific branch is approved, entitled, and explicitly accessible before allowing an operation. This candidate does not replace the existing branch finance or Pastoral Care cleanup triggers; those remain M2.4-E work.


**Important:** a second-branch invitation workflow must insert its explicit branch membership without changing the user's legacy primary `profiles.church_id`. All branch feature helpers must later check the account snapshots as well as branch membership, approval, branch status, entitlement and permission.

## M2.4-C — Synchronize only legacy role mirrors

The M2.3 migration now distinguishes assignment provenance:

- `legacy_profile_role`: non-financial branch role mirrored from the legacy profile role.
- `legacy_applicant_owner`: initial organization owner mapped from the approved same-branch applicant.
- `branch_invitation` / `organization_invitation`: explicit invitation grants.
- `administrator_assignment`: explicit administrator grants.

The profile-role synchronizer may revoke or replace only `legacy_profile_role` rows for the legacy primary branch. It must not delete or revoke role assignments whose provenance is an invitation or explicit administrator action.

Mapping:
- `profiles.role='church_admin'` → `branch_admin` only in the profile's legacy primary branch.
- `profiles.role='pastor'` → `pastor` only in the legacy primary branch.
- `profiles.role='deacon'` → `deacon` only in the legacy primary branch.
- `profiles.role='member'` does not create a management role.
- `profiles.role='finance'` remains excluded from non-financial role assignments. Financial access continues through `church_financial_user_roles`.

Multi-branch role changes must use explicit branch-role assignment RPCs. Do not set a user's global `profiles.role='church_admin'` to grant branch admin in multiple branches.

## M2.4-D — Make subscription and entitlement paths organization-aware

**Candidate implemented in two slices; not applied or PostgreSQL-executed.**

- D1 migration: \`20261229210000_m2_organization_billing_entitlement.sql\`
- D1 read-only acceptance: \`supabase/tests/m2_organization_billing_entitlement.sql\`
- D2 migration: \`20261229220000_m2_organization_billing_access.sql\`
- D2 read-only acceptance: \`supabase/tests/m2_organization_billing_access.sql\`

### D1 — Organization entitlement and billing count

\`private.church_has_subscription_entitlement(p_church_id,p_as_of)\` now resolves a branch through \`church_organization_branches\`, then loads the single organization subscription. It returns false if the organization is not active or there is no subscription. The branch-specific approval check remains in the authenticated member entitlement RPC / feature helpers.

For \`past_due\`, the grace-period query matches invoices and completed payments against \`church_subscriptions.church_id\`, the subscription's original bill-to branch, not the requesting secondary branch. Subscription currency and invoice/payment composite foreign keys remain unchanged.

\`public.get_billable_member_count(p_church_id)\` now returns a distinct organization-wide active account count across branch memberships. It preserves the helper's prior all-active-profile semantics (including its existing restricted execution grants). The invoice scheduler deliberately uses the stricter billing rule: count distinct users whose branch membership is active, \`is_billable_member=true\` (the legacy \`profiles.role='member'\` mirror), account status snapshot is active, and block snapshot is false. \`is_approved\` remains a separate snapshot and is not silently conflated with global account status.

The scheduler locks and processes one organization subscription, uses the deduplicated member count across all branches, and issues one invoice. It preserves:
- original \`church_subscriptions.church_id\` as the invoice bill-to branch;
- invoice currency, pricing version, billing interval and existing 20% annual discount;
- the composite church/subscription/currency invoice FK and invoice/payment settlement FK;
- checkout attempts, payment records, Pesapal provider references and historic settlement records.

Before and during invoice issuance, the subscription's bill-to ID must equal \`organization_billing_accounts.bill_to_church_id\`. The D1 replacement for the M2.4-A subscription guard rejects a write that tries to move the subscription to another branch, even if that branch belongs to the same organization.

Invoice alerts continue to go to platform administrators and now go to the configured organization billing contact plus active Organization Owners. Duplicate recipient notices are removed. Branch Admin or \`profiles.role='church_admin'\` alone does not authorize or receive organization billing notifications.

### D2 — Organization billing-contact and Owner authorization

The private billing authorization helper grants subscription management only when the user is active and unblocked, has an active eligible organization membership, and is either:
- the configured \`organization_billing_accounts.billing_contact_user_id\`; or
- an active, non-revoked \`organization_role_assignments.role_code='owner'\`.

Branch Admin, \`profiles.role='church_admin'\`, Treasurer, Accountant, Financial Approver and other branch-scoped financial roles do not confer organization billing authority. No organization-level financial role bypass has been introduced.

New organization-scoped RPCs:
- \`get_my_organization_subscription_overview(p_organization_id)\`
- \`set_my_organization_subscription_billing_interval(p_organization_id,p_billing_interval)\`
- \`begin_organization_subscription_checkout(p_organization_id,p_request_id,p_billing_interval,p_invoice_id)\`
- \`set_my_organization_billing_contact(p_organization_id,p_billing_contact_user_id)\`

The billing-contact transfer is Owner-only, requires the new contact to be an active eligible member of that organization, and records the change in \`private.organization_audit_log\`. It does not change the original bill-to branch, subscription, invoice, currency or payment history.

The existing no-organization-ID billing RPCs remain as compatibility wrappers. They resolve to the caller's current primary-branch organization if the caller has billing authority there. Otherwise, they resolve a single billing association; when the caller manages multiple organizations with no unambiguous primary context, the wrapper fails and the explicit organization-ID RPC must be used.

The new checkout path preserves the existing idempotency/reconciliation safeguards. It selects invoices, payments and checkout attempts only under the subscription's original \`church_id\`, and retains the invoice currency, exact amount, request ID and provider tracking references. A Branch Admin cannot create a subscription payment solely because they administer a branch.

\`get_my_subscription_entitlement()\` continues to verify that the caller's current branch is approved, then reads the organization's subscription and checks grace against the original bill-to invoice. \`get_my_church_subscription()\` keeps returning the caller's branch identity while reading subscription status/trial dates from the organization subscription.

An after-write subscription trigger synchronizes the legacy \`churches.subscription_status\` and trial-end display snapshot for all organization branches when the shared subscription is inserted or changes status/trial end. It does not change \`churches.status\` (the branch application/approval state).

### D1/D2 release gates

- The D1/D2 SQL remains candidate-only. Static lexical/source checks are not a PostgreSQL execution result.
- Run both read-only acceptance scripts after all prerequisites on an isolated Staging/Preview database.
- Add an isolated integration fixture with at least two branches and one member in both branches; confirm the invoice member count deduplicates that user.
- Confirm a past-due invoice on the original bill-to branch keeps the secondary approved branch entitled during grace, while an expired/paid grace invoice does not.
- Confirm Branch Admin without billing-contact/Owner status cannot view invoices, change billing interval or start checkout.
- Confirm an active billing contact and active Organization Owner can use the new organization-scoped RPCs, but an inactive/blocked member cannot.
- Confirm Owner contact transfer is audited, only targets an active organization member, and never changes the bill-to church.
- Confirm a multi-organization billing Owner must choose an explicit organization when the legacy wrapper cannot resolve one.
- Confirm successful Pesapal settlement updates the shared subscription status display across branches without reassigning invoice/payment/checkout records.
- Do not enable consolidated billing until these integration checks pass. Complete the exact 146-entry Staging migration-source manifest before any Staging migration application.

## M2.4-E — Preserve branch-specific financial and pastoral cleanup

Implementation status: M2.4-E1 (Finance), E2 (Pastoral Care) and E3 (preserve explicit branch access) are committed candidate migrations. Their static security contracts and the two-branch Finance/Pastoral Care PostgreSQL 17 runtime passed in separate CI workflows on M2 branch head `61755c456f4c503119bd6c705e3c97bdd4f7abe6`. These feature fixtures are not yet part of one combined M2.3-E runtime chain, and no E migration has been applied to Staging or Production.

### Financial roles

The current trigger `accounting_revoke_financial_roles_on_eligibility_change` revokes a user's financial roles when `profiles.church_id` changes. That is incompatible with explicit multi-branch memberships.

Replace the primary-pointer behavior:
- A change to `profiles.church_id` alone must not revoke all of the user's financial roles.
- An explicit branch membership leave/revocation must revoke financial roles in that branch only, through a dedicated branch membership workflow.
- A global profile deactivation or block may revoke the user's active financial roles across all branches.
- A church leaving approved status may revoke financial roles for that church branch.
- The existing financial role audit rows and maker-checker permissions must be preserved.

Update `assign_church_financial_role`, `revoke_church_financial_role`, `can_manage_church_financial_roles`, and `has_church_financial_permission` to require explicit active branch membership and branch authorization while leaving the finance role catalogue separate from organization roles.

### Pastoral Care

The current `sync_pastoral_care_profile_eligibility` and route/assignment checks treat a primary `church_id` change as loss of every pastoral relationship. M2.4 must retire only the affected branch/caregiver relationship when branch membership or the required branch role is revoked.

Preserve:
- requester consent and retention snapshots;
- active caregiver assignment scope;
- route and assignment audit rows;
- the existing deletion cleanup that closes/anonymizes affected requests and preserves retention controls.

Organization Owner, Administrator, Auditor or Finance Viewer must not gain pastoral-care note access through organization membership.

## M2.4-F — Feature-by-feature branch authorization helpers

Implementation status: M2.4-F1 (Groups/Attendance), F2A (Events/Volunteers), F2B (branch-selected event creation/drafts) and F2C (branch-scoped banner storage) are committed candidate migrations. Their separate PostgreSQL 17/static CI workflows passed on M2 branch head `61755c456f4c503119bd6c705e3c97bdd4f7abe6`. A combined M2.3-F migration-chain runtime and real Staging/browser acceptance are still required before multi-branch operations are enabled.

M2.4 should update helpers in small, testable groups, not one global rewrite.

| Feature group | Existing helpers/paths | Required branch authorization |
|---|---|---|
| Church content and roster | `can_manage_church_content`, `get_church_members_for_admin` | Explicit branch membership + `branch_admin` assignment + approved branch + entitlement |
| Events and tickets | `can_create_event`, `can_manage_event`, `can_view_event` | Branch membership/role or explicit event invitation; host/receiving branch settlement unchanged |
| Groups | `is_approved_group_member`, group leader/admin RPCs | Approved group membership plus explicit membership in the group's branch |
| Attendance | `can_manage_attendance`, `attendance_profile_in_session` | Branch-scoped membership or authorized branch role; preserve group-specific membership checks |
| Visitors | `can_manage_church_visitors`, `can_access_assigned_church_visitor` | Explicit branch admin or assigned visitor worker in that branch |
| Finance | Financial helper set and `church_financial_user_roles` | Branch membership plus branch financial permission; no organization-role bypass |
| Pastoral Care | Request, route, appointment and assignment functions | Assigned caregiver + explicit branch eligibility; confidential content remains branch-scoped |

The public event directory must preserve the current exclusion of invite-only events. Organization-wide invitation access must not expose event registration/payment data or other branches' ticket settlement.

## M2.4-G — UI and API compatibility

**Completed single-branch compatibility.** P3.1 Governance/Governance History, P3.2 Collaboration and P3.3 Network Intelligence options require at least two approved branches. Existing single-branch dashboards and church navigation remain unchanged.

**Completed M2.4-G1 shared active-branch context.** `list_my_active_branch_context_options()` returns only explicit active/approved memberships and caller-owned branch roles; it creates no membership, does not alter `profiles.church_id`, and is not an authorization substitute. The shared selector revalidates choices and fails closed on stale or revoked membership. Initial consumers: Accounting, Attendance, Groups and Pastoral Care Setup. Events retains its stricter feature-specific event-manager selector.

**Completed M2.4-G2/G3 Visitor branch scope and reporting.** The Visitors page uses a dedicated selector containing only branches where the caller is a Visitor Branch Admin; assigned workers receive their own eligible assigned-branch options. The server requires exact-branch `branch_admin` for register/settings/directory/create operations. Worker access requires an active explicit membership and a live assignment to that branch. Branch Admin aggregate reports, assigned-worker workload reports and CSV export audits all take the selected branch ID; worker reports remain caller-assignment scoped and exports record branch/report metadata without storing visitor PII. The full P1 + G2 + G3 runtime passed in PostgreSQL 17.

Visitors does not use the generic branch selector because its Branch Admin/assigned-worker scopes are narrower than general branch membership. Church Dashboard and central Admin Console are not opted in yet; their APIs/data paths still need branch-aware authorization before a selector can be exposed. Organization Auditor/Finance Viewer endpoints remain aggregate-only, and organization roles never imply platform Super Admin privilege.

**Still open.** Complete branch-aware API/UI adoption for Church Dashboard and central Admin Console; perform browser acceptance for single-branch and multi-branch users, explicit membership, branch-role boundaries, assigned-worker isolation and stale/revoked selections; verify per-workspace read/write isolation before Staging release.
## M2.4 acceptance gates

1. Submit a new church application: exactly one pending organization, primary branch and billing account are created; profile remains on the guarded legacy application path.
2. Approve it: the application succeeds, the same organization remains, initial owner is assigned, subscription receives the correct organization ID and the 60-day trial remains unchanged.
3. Resubmit: branch/organization lifecycle is pending, `is_approved=false` is preserved, and previous audit history remains.
4. Join by existing code: legacy primary branch membership is synchronized and the existing join-code flow remains functional.
5. Accept a second-branch invitation: explicit branch membership is created while `profiles.church_id` remains unchanged.
6. Change the legacy profile role: only legacy-mirrored role assignment changes; explicit branch/organization role grants remain.
7. Transfer the legacy primary pointer: only the legacy membership mirror is retired; explicitly invited memberships remain; financial roles in other branches are not revoked.
8. Deactivate/block a user: all active branch authorization is suspended and security-sensitive roles are revoked according to policy.
9. Remove a user from one branch: only that branch's financial, visitor, event and pastoral assignments are revoked; other branch memberships remain.
10. Test two branches with distinct finance and pastoral users: no cross-branch access, no raw record leakage, no cross-branch settlement.
11. Test organization aggregate billing with one person in two branches: the user is counted once.
12. Confirm a single-branch church sees no new organization-management UI.

## Release gates

- M2.3 through M2.4-D2 passed together in disposable PostgreSQL 17, with a checkpoint after each migration stage. Apply them only as one reviewed, ordered Staging release sequence; do not apply M2.3 alone.
- M2.4-E/F feature slices passed their individual PostgreSQL/static workflows, but the full migration chain including E/F and real cross-branch Staging/browser acceptance remain required before enabling multi-branch operations.
- Complete branch-aware Church Dashboard and central Admin Console APIs/UI, then perform browser acceptance for single-branch and multi-branch users, role boundaries, assigned-worker scope, stale/revoked selections and per-workspace row isolation. M2.4-G1 shared context and M2.4-G2/G3 Visitor branch scope/reporting are implemented and pass CI.
- Preserve the 146-entry Staging migration-source manifest and complete the migration replay preflight before any Staging migration application.
- Keep Production untouched throughout the Staging/Preview acceptance cycle.

The successful M2.3-D2 integrated run is recorded at https://github.com/adon-cyber/believersmeet-app/actions/runs/52800477951. All eight M2 workflows passed on branch head `61755c456f4c503119bd6c705e3c97bdd4f7abe6`.
