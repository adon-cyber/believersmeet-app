# M2 organization and branch model

Status: M2.3 and M2.4-A through M2.4-D2 additive migration candidates are committed on `work/m2-organization-branch-foundation-20261229`. **None has been applied to Staging or Production.**

## Non-negotiable identity rules

- `public.churches` remains the branch/tenant identity. Every existing church keeps its existing UUID.
- Every existing or newly registered independent church receives one organization and one primary branch.
- Additional branches are optional. Single-branch churches keep the familiar dashboard and do not need organization-management UI.
- Every branch belongs to exactly one organization.
- Organization membership is separate from branch membership. Being an organization owner or administrator does not make a user a member of every branch.
- `profiles.church_id` remains the legacy primary-branch pointer during the compatibility period. M2.3 does not rewrite it.

## M2.3 table responsibilities

| Table | Scope | Purpose |
|---|---|---|
| `church_organizations` | Organization | Organization identity, primary church, billing currency and lifecycle |
| `church_organization_branches` | Organization + branch | Maps existing church rows to one organization |
| `organization_memberships` | Organization + user | Organization-level membership independent of branch access |
| `branch_memberships` | Branch + user | Explicit branch membership, membership provenance, legacy approval snapshot and billable-member snapshot |
| `organization_role_assignments` | Organization + user | Owner, Administrator, Auditor and Finance Viewer |
| `branch_role_assignments` | Branch + user | Branch Admin, Pastor, Deacon, Group Leader and Event Manager |
| `organization_billing_accounts` | Organization | One billing account with a primary-branch bill-to anchor |
| `private.organization_audit_log` | Private | Future audited organization and branch administration |

M2.3 creates the structures and backfills the existing one-branch model. It deliberately creates no client-facing RLS policies or grants. New organization/branch access is inert until M2.4 introduces narrowly scoped security-definer RPCs and policies.

## Backfill rules

1. Each existing church creates one organization and one primary branch, including non-approved church applications. Church names, IDs and approval status remain on their original records.
2. Each profile with a non-null `profiles.church_id` receives one organization membership and one explicit branch membership for that existing church.
3. The branch membership copies `profiles.status` and `profiles.is_approved`; it records `is_billable_member = (profiles.role = 'member')`.
4. A Church Admin profile role is backfilled as `branch_admin`; Pastor and Deacon are mapped to their equivalent branch roles. Branch-role assignment state is separate from church approval: active, unblocked profile roles remain assigned while a church is pending, but M2.4 authorization helpers must deny branch operations until the branch is approved and entitled. Inactive/blocked profile roles are suspended. Role assignments carry an `assignment_source` so M2.4 lifecycle triggers can update only legacy profile-role mirrors and never revoke explicit branch/organization grants.
5. An Organization Owner is assigned only for an approved church when `churches.applicant_user_id` resolves to an active, unblocked `church_admin` profile belonging to that same church. The profile's `is_approved` value is not changed or treated as interchangeable with `status`.
6. Existing financial role assignments remain solely in `church_financial_user_roles`. Finance is not copied into organization or branch roles.
7. Existing subscriptions receive an `organization_id`, but retain their original `church_id` as the bill-to/primary branch. A unique organization index enforces one subscription per organization. Existing invoices, payments, provider references, pricing snapshots and settlement relationships remain unchanged.

## Billing policy

The automated invoice scheduler currently bills active, unblocked profiles whose legacy role is `member`. M2.3 preserves that rule in the initial `is_billable_member` snapshot. M2.4 must add synchronization when a member is approved, deactivated, blocked, unblocked or changes role.
The M2.4-B candidate also adds `profile_status_snapshot` and `profile_is_blocked_snapshot` to organization and branch memberships. These capture global account eligibility separately from each organization's or branch's own membership state. Future authorization and billing queries must require an eligible account snapshot and the relevant non-revoked branch membership; a block must not overwrite an invitation's independent approval state.


For a multi-branch organization, the authoritative count must be the number of distinct users with an eligible active billable branch membership across all of the organization's branches. A person in multiple branches is counted once. Do not switch invoice generation to this new count until the synchronization trigger/RPC and acceptance tests are in place.

The M2.4-D1 candidate implements this rule. The scheduler counts distinct users only where the branch membership is active, `is_billable_member=true` (profile role mirror is `member`), global profile status snapshot is active and the block snapshot is false. The branch-level `is_approved` snapshot remains separate; it is not used as a substitute for global account eligibility. The existing `get_billable_member_count` helper retains its previous all-active-profile semantics, but now deduplicates users across the organization; the scheduler uses the stricter member-only count.

Invoices continue to be issued against the subscription's original `church_id`, which must match `organization_billing_accounts.bill_to_church_id`. The D1 candidate tightens the subscription-write guard so the subscription cannot be reassigned to another branch, even within the same organization. Invoice/payment composite foreign keys, pricing snapshots, currency, Pesapal references and settlement history remain unchanged.

The current `private.church_has_subscription_entitlement()` helper resolves subscriptions by branch `church_id`. M2.4 must update this helper to resolve the organization's subscription for every branch. Until that compatibility change is deployed, no additional branch should be enabled for live operations.

## Permission boundaries

- Organization Owner: organization identity, branch setup, organization membership, owner/admin assignments and billing contact.
- Organization billing: only the configured billing contact or an active Organization Owner can view invoices, change billing frequency or start subscription checkout. Branch Admin and branch finance roles do not grant organization billing authority. An Owner may transfer the billing contact to an active organization member, with an audit entry.
- Organization Administrator: organization setup and only explicitly delegated branch operations.
- Organization Auditor: explicitly authorized consolidated aggregate reporting, read-only.
- Organization Finance Viewer: explicitly authorized aggregate financial reporting only; no raw journals, posting, approvals or payment actions.
- Branch roles: access stays within the explicit branch membership and branch permission.
- Financial roles: remain branch-scoped and separate from organization roles.
- Pastoral Care: remains branch- and assigned-caregiver-scoped. Organization membership never grants access to confidential case notes.
- Giving, event ticket payments, refunds and merchant settlement remain receiving-branch-specific.
- Platform Super Admin remains governed by the private platform administrator allowlist.

### Deployment dependency — do not apply M2.3 alone

The live `public.approve_church_application(p_church_id)` function inserts a `church_subscriptions` row without an `organization_id`. M2.3 makes that column non-null, so the existing approval function would fail when approving a new church unless M2.4 updates the function or installs a trusted subscription trigger first.

New church records also do not yet automatically create a corresponding organization and primary-branch mapping. M2.4 must provide this before a new application can be approved. It must also synchronize profile-to-branch membership changes and the role/approval lifecycle, without granting cross-branch membership implicitly.

Therefore, M2.3 schema and backfill must be released together with the compatible church-application/subscription path, or remain unapplied. The existing application flow must pass acceptance tests before any Staging application.

## Required M2.4 compatibility work

- Synchronize `branch_memberships.is_approved`, `membership_status` and `is_billable_member` from profile lifecycle changes without overwriting legacy profile fields.
- Update profile role, group membership, church leadership, group approval, event creation/management, attendance, visitor management and Pastoral Care helpers to use explicit branch memberships.
- Preserve existing invitation privacy rules for events and groups.
- Update subscription entitlement and billing-count functions to resolve organization scope and deduplicate users.
- Keep existing profile self-service and church-admin ownership protections.
- Add explicit tests proving that organization membership alone cannot read another branch's finance, attendance, visitor or pastoral records.

## M2.5 acceptance gates

- One existing church maps to one organization and one primary branch; no church UUID changes.
- A new multi-branch organization cannot add a branch already belonging to another organization.
- A member assigned to Branch A cannot read Branch B records unless explicitly added to Branch B.
- Organization Auditor sees authorized aggregates only and cannot access raw transactions.
- Organization Finance Viewer cannot post, approve, reconcile or refund.
- Financial Approver and Accountant remain distinct branch-level roles with maker-checker separation.
- Organization Owner and Administrator cannot read confidential Pastoral Care notes unless also an explicitly assigned caregiver with the correct branch permissions.
- A person belonging to several branches is billed once at organization level.
- Existing subscriptions, invoices, payments and merchant settlement remain tied to their original church/branch and currency.
- Single-branch UI remains unchanged; organization/branch management appears only for multi-branch organizations and authorized roles.

## Migration baseline and release gate

The work branch is based on `preview/user-guide-pastoral-care-p2-2-20261226` at `95bfb550b1ca08bb4bb67e99f283ae87c151d7da`, not the stale protected `staging` branch or the unreviewed December 28 feature batch.

The live Staging ledger contains 146 migration records through `20261229072418`. The selected Preview base contains 216 SQL migration files, so a full replay must not be assumed safe. Complete and preserve the exact Staging-applied migration-source manifest before any migration replay or Staging application.

The historical `20261209104148_optimize_rls_initplans_and_remove_duplicate_journal_line_key` discrepancy was resolved against the original December 9 source commit `a16aef56ec93d73ebdc29959e7f65fec85b1d5c2`: the applied SQL and original source have the same 930 SQL tokens. The later December 23 replay-safety edit is a subsequent source change and must not be substituted into the historical migration.

No M2.3 DDL has been applied to Staging or Production.

## M2.4 candidate status — December 29, 2026

- M2.4-A provisions new church organization/primary-branch identity, initial billing account and applicant membership in the church-insert transaction; it derives organization lifecycle from all branches and maps legacy subscription writes to the correct organization.
- M2.4-B backfills and synchronizes global profile account-eligibility snapshots across organization/branch memberships. It retires only the old legacy primary-branch mirror and preserves explicit invitations and revoked/removed branch membership states.
- M2.4-C mirrors only legacy `church_admin`, `pastor` and `deacon` profile roles to the user's current primary branch. It never copies finance roles and does not alter explicit invitation/administrator branch-role grants. A suspended legacy role may resume after account reactivation; a revoked grant is not silently restored.
- M2.4-D1 makes subscription entitlement and invoice generation organization-aware, deduplicates active billable member users across branches, and preserves the original bill-to branch/currency for all invoices and payments.
- M2.4-D2 adds billing-contact/Owner authorization, organization-scoped billing overview/interval/checkout endpoints, compatibility wrappers for the existing RPC names, audited billing-contact transfer, and shared legacy subscription-status display synchronization.
- Read-only acceptance scripts are committed for M2.3 and M2.4-A through M2.4-D2. None has been executed against PostgreSQL.
- M2.4-E finance/Pastoral Care cleanup and M2.4-F feature helper updates remain release gates.
- The selected branch still uses the Preview integration base. Complete the exact 146-entry Staging migration-source manifest before migration replay or Staging application.


## M2.4-A candidate implementation — December 29, 2026

Candidate migration: `20261229180000_m2_organization_provisioning_compatibility.sql`.

- Adds `church_organizations.status_control`. The default `branch_derived` mode follows all mapped branch statuses: any approved branch keeps the organization active; all rejected/closed branches close it; otherwise suspension/pending is derived from the remaining branch states.
- An explicit organization-wide suspension/override must set `status_control='administrator'`. Branch updates cannot silently reactivate or replace an administrator-controlled organization status.
- A private `AFTER INSERT ON churches` trigger provisions one organization, its primary branch and billing account for each newly inserted church. It pre-provisions only the applicant's organization/branch membership rows, using `legacy_profile_link` provenance, so the existing guarded profile-link flow can complete in the same transaction.
- The church status trigger updates that branch's lifecycle and recomputes the organization aggregate. When approval transitions to `approved`, it assigns the initial `owner` role only after confirming the applicant is an active, unblocked `church_admin` linked to that same branch and that both membership rows exist.
- A private `BEFORE INSERT OR UPDATE OF church_id, organization_id` subscription trigger fills the organization's ID from the bill-to branch, or rejects a mismatch. Its name sorts before the existing pricing-version snapshot trigger. This preserves the current approval RPC's subscription insert and its 60-day trial dates without rewriting that RPC in this phase.
- All four functions live in the private schema, use `SECURITY DEFINER` with an empty search path, and have direct client execution revoked.

Acceptance script: `supabase/tests/m2_organization_provisioning_compatibility.sql`.

M2.4-A is a candidate, not a release-ready migration. It has not been executed against PostgreSQL. The full new-church approval path still needs the M2.4-B profile lifecycle synchronizer to keep membership approval/billable snapshots current after the approval function's profile updates. Feature-specific branch authorization, finance/pastoral compatibility, and organization billing-count/entitlement changes remain later gates.

## Staging migration-source reconciliation — 30 December 2026

The read-only snapshot in `docs/STAGING_MIGRATION_SOURCE_MANIFEST_20261230.md` records all 146 versions in BelieversMeet-Staging through `20261229072418`. Each ledger version now maps to exactly one version-prefixed migration source file on this branch. Twenty-three missing one-statement source files were restored from the SQL retained in the Staging migration ledger.

The manifest records exact Git-blob matches, raw-byte differences and canonical SQL-token comparisons. All 37 multi-statement sources have been compared against the ordered Staging statement arrays and now have token-identical source files. Of the 51 remaining single-statement raw-byte differences, 48 are token-equivalent after formatting/comment/transaction-wrapper normalization; the other three are individually documented (a PostgreSQL type alias and two ownership/ACL provenance differences whose live Staging state was checked read-only).

Twenty-three missing single-statement migrations were reconstructed from the Staging ledger. Two more existing single-statement sources (chat-voice storage and private-chat identity/replies) were restored exactly from the ledger after identifying missing policy drops and a regex-escape mismatch. The multi-statement Singles Foundation migration was reconstructed from its 142 ordered Staging statements after finding that the old repository source omitted consent-document non-whitespace checks, a resolved-report-note constraint and restrictive photo-visibility safeguards. A regression test now protects those controls.

Do not replay historical migrations or repair migration history based only on source recovery. The manifest is a provenance reconciliation record, not an instruction to reapply anything.

This recovery changed repository files only. It did not change Staging schema/data/migration history and did not access or change Production. All M2 and P3.1 migrations remain candidates, not applied migrations.
