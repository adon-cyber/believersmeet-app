# M2.4 compatibility layer — implementation sequence

Status: M2.4-A, M2.4-B and M2.4-C candidate migrations and read-only acceptance scripts committed on `work/m2-organization-branch-foundation-20261229`. No M2.4 SQL has been applied to Staging or Production; M2.4-D onward remains pending.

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

### Subscription creation

Add a protected `BEFORE INSERT OR UPDATE OF church_id, organization_id` subscription guard that:

- Resolves the church's existing organization/branch mapping.
- Populates `organization_id` when an old caller inserts a subscription without that column.
- Rejects a supplied `organization_id` that does not own the `church_id` bill-to branch.
- Does not change currency, pricing snapshots, billing interval, historic invoices or payment references.

The `approve_church_application` function must also be updated or tested with the guard. PostgreSQL runs BEFORE row triggers before NOT NULL checks, but the approval path still needs an explicit regression test for both the first insert and its existing `ON CONFLICT (church_id) DO UPDATE` behavior. Confirm trigger ordering alongside the existing `trg_snapshot_church_subscription_pricing_version` trigger.


**M2.4-A candidate dependency:** the subscription mapping guard described above is already included in the M2.4-A candidate migration. It has not been applied or PostgreSQL-executed. Keep the approval-path regression in the release gate, including the existing `ON CONFLICT (church_id) DO UPDATE` behavior.

### Entitlement

Update `private.church_has_subscription_entitlement(p_church_id,p_as_of)` so a branch resolves its owning organization and then the unique organization subscription. For `past_due`, grace-period invoices must still match the unchanged bill-to `church_id` stored on the organization subscription, subscription ID and currency—not the requesting secondary branch ID. A branch must not inherit entitlement from an unrelated organization.

Keep entitlement separate from authorization:
- An active subscription does not make a user a branch member.
- Branch membership does not make an organization subscription active.
- Organization-wide reports must still apply an explicit report permission and aggregation boundary.

### Billing count

Keep the current invoice rule initially: eligible `member` profiles only, active and unblocked. M2.4 must maintain `branch_memberships.is_billable_member` and compute `count(DISTINCT user_id)` across all active billable branch memberships in the organization. The automated scheduler must invoice once per organization, preserve the primary-branch bill-to anchor, and notify the configured billing contact/authorized organization billing roles. Checkout and billing-interval changes must authorize the organization billing contact/Owner, not assume that every branch Church Admin may pay the organization's invoice. Do not enable consolidated network invoices until the new count and membership lifecycle are transactionally synchronized.

### Organization vs branch lifecycle

The organization and each branch have separate lifecycle states. In a multi-branch organization, resubmitting or suspending one branch must not automatically suspend other approved branches or the organization-wide subscription. Organization-level billing entitlement is resolved once per organization; operational authorization always checks the selected branch's own approval state, explicit membership and permission. An owner can still manage the organization and resolve a branch application while that branch is blocked from operational features.

## M2.4-E — Preserve branch-specific financial and pastoral cleanup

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

- Single-branch organizations continue to use the existing dashboard and church-specific navigation.
- New organization navigation appears only when the user belongs to a multi-branch organization and has the relevant organization role.
- A branch selector changes the active branch context but does not silently change the user's underlying branch memberships.
- Branch-specific admin workspaces list only rows from the active branch unless an explicitly authorized organization aggregate endpoint is used.
- Organization Auditor and Finance Viewer endpoints return aggregate results only, never raw branch transaction or pastoral rows.
- Keep Super Admin authorization in `private.platform_admins`; organization roles never imply platform privileges.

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

- Do not apply M2.3 before M2.4-A and M2.4-D make new-church approval and subscription insertion compatible.
- Do not enable multi-branch operations until the relevant M2.4-F helper group is deployed and passes cross-branch tests.
- Complete the 146-entry Staging migration-source manifest before any migration replay.
- Keep Production untouched throughout the Staging/Preview acceptance cycle.
