# M2 organization and branch model

Status: M2.3 additive schema candidate. **Do not apply this migration alone.** It has not been applied to Staging or Production.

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

For a multi-branch organization, the authoritative count must be the number of distinct users with an eligible active billable branch membership across all of the organization's branches. A person in multiple branches is counted once. Do not switch invoice generation to this new count until the synchronization trigger/RPC and acceptance tests are in place.

The current `private.church_has_subscription_entitlement()` helper resolves subscriptions by branch `church_id`. M2.4 must update this helper to resolve the organization's subscription for every branch. Until that compatibility change is deployed, no additional branch should be enabled for live operations.

## Permission boundaries

- Organization Owner: organization identity, branch setup, organization membership, owner/admin assignments and billing contact.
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
