# M2 organization and branch model

Status: M2.3 through M2.4-G3 candidate migrations are committed on `work/m2-organization-branch-foundation-20261229`. M2.3 through M2.4-G1 passed the combined disposable PostgreSQL 17 migration chain; M2.4-G2/G3 Visitor CRM, aggregate reports and export auditing passed the dedicated P1+G2+G3 PostgreSQL 17 runtime. All nine M2 feature/security workflows passed on commit `a560f56abe47373cb4e8b6ec7ecb0d48ee3aec86` on 30 December 2026. The shared branch selector serves Accounting, Attendance, Groups and Pastoral Care; Visitors uses dedicated Branch Admin and assigned-worker branch options. Church Dashboard, central Admin Console, browser acceptance and Staging release preflight remain open. **No M2 migration has been applied to Staging or Production.**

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

## Integrated candidate validation — 30 December 2026

The M2 core integration workflow passed on commit `61755c456f4c503119bd6c705e3c97bdd4f7abe6` in a disposable PostgreSQL 17.12 database. The run is recorded at https://github.com/adon-cyber/believersmeet-app/actions/runs/52800477951.

The workflow applies M2.3, M2.4-A, M2.4-B, M2.4-C, M2.4-D1 and M2.4-D2 in dependency order, running each read-only acceptance script immediately after its prerequisite migration. Its integrated fixture additionally verifies:
- Existing one-branch church backfill and the provisioning/primary-owner/subscription-mapping trigger path.
- An additional branch can be approved only when its organization already has an eligible active Owner; approving it does not create another Owner.
- An additional branch is rejected while its organization has no eligible active Owner, with its pending state preserved.
- Unique billable-member counting across two branches, branch entitlement, the immutable original bill-to branch, Owner-only billing-contact transfer and its audit row.
- Subscription status synchronization does not overwrite branch approval status.

All eight M2 workflows passed on the same branch head. This includes the integrated M2.3-D2 run and separate disposable-database/static checks for M2.4-E1/E2/E3, Groups/Attendance, Events/Volunteers and branch-selected event drafts/banner storage. E/F have not yet been combined with M2.3-D2 in one full migration-chain runtime. No live migration, deployment or browser acceptance was performed.

## M2.4-G compatibility audit — 30 December 2026

### Completed: single-branch organization navigation compatibility

The stacked P3.1/P3.2/P3.3/Reports candidate branches suppress new organization workspaces for organizations with fewer than two approved branches. Governance/Governance History, Collaboration and Network Intelligence options all require at least two approved branches. Existing single-branch dashboards and church navigation remain intact; no membership or primary-branch pointer is changed.

### Completed: M2.4-G1 shared active-branch context

Candidate migration: `20261230080000_m2_active_branch_context_options.sql`.

`public.list_my_active_branch_context_options()` returns only the caller's explicit, active, approved and entitled branch memberships and their own branch role codes. It never creates membership, modifies `profiles.church_id`, or grants feature access. The shared shell revalidates each selection, rejects stale/revoked choices and fails closed if the RPC exists but returns no eligible branch.

The generic selector is consumed by Accounting, Attendance, Groups and Pastoral Care Setup. Each feature uses the selected branch as a requested scope and repeats its own server-side permission checks. Events retains its stricter feature-specific `list_my_event_management_branches()` selector.

### Completed: M2.4-G2 Visitor CRM branch privacy

Candidate migration: `20261230130000_m2_visitor_branch_scope.sql`.

- Visitor CRM administration requires an active `branch_admin` role on the exact branch plus account and subscription eligibility. An organization-wide Owner/Administrator role is not sufficient.
- `public.get_my_visitor_admin_branch_options()` returns only branches where the caller has Visitor Branch Admin authority. The Visitors page has a dedicated Branch Admin-only selector; it does not use the broader generic branch selector.
- Branch-aware overloads cover visitor intake settings, consent configuration, follow-up worker/member directories, register listing and visitor creation. Visitor assignment/link operations validate explicit branch membership of the worker/member target.
- Assigned workers remain limited to their own active visitor assignments and must retain active membership in that visitor's branch. Revoked membership removes access; workers do not gain the full visitor register.
- Consent withdrawal and retention anonymization continue to suppress access. Visitor contact data remains private; no raw PII is returned by branch options.

### Completed: M2.4-G3 Visitor reporting and export audit

Candidate migration: `20261230140000_m2_visitor_branch_reporting.sql`.

- Branch Admin aggregate reporting accepts an explicit branch ID and rechecks Visitor Branch Admin authorization for that branch.
- Assigned-worker aggregate reporting accepts an explicit branch ID and is limited to the caller's own assigned workload on a branch where they remain an active member.
- Worker branch options come only from that user's active, consent-valid Visitor assignments plus explicit active branch membership. They do not expose other workers or visitor identities.
- CSV export auditing records the explicit branch ID and report type. Export does not store visitor names, email addresses, phone numbers or notes.
- Attendance aggregate reporting now follows the shared active branch rather than always using the legacy `profiles.church_id`.

Legacy primary-branch wrappers remain for older installations where the branch-aware RPCs are unavailable. Once the branch-aware RPCs are deployed, an empty authorized branch list does not fall back to `profiles.church_id`.

### Verified candidate CI

All nine M2 feature/security workflows passed on the same branch head `a560f56abe47373cb4e8b6ec7ecb0d48ee3aec86` on 30 December 2026:
- [Integrated M2.3 through M2.4-G1 PostgreSQL 17 migration chain](https://github.com/adon-cyber/believersmeet-app/actions/runs/52814538218).
- [Visitor CRM, assigned-worker privacy, aggregate reports and export-audit PostgreSQL 17 runtime](https://github.com/adon-cyber/believersmeet-app/actions/runs/52814538097).
- [Groups and Attendance two-branch runtime](https://github.com/adon-cyber/believersmeet-app/actions/runs/52814538106).
- [Events and Volunteers two-branch runtime](https://github.com/adon-cyber/believersmeet-app/actions/runs/52814538113).
- [Finance and Pastoral Care two-branch runtime](https://github.com/adon-cyber/believersmeet-app/actions/runs/52814538116).
- [Branch-selected Event creation and drafts](https://github.com/adon-cyber/believersmeet-app/actions/runs/52814538201).
- [Pastoral Care branch-scope security contract](https://github.com/adon-cyber/believersmeet-app/actions/runs/52814538176).
- [Finance branch-scope security contract](https://github.com/adon-cyber/believersmeet-app/actions/runs/52814538080).
- [Explicit branch-access preservation](https://github.com/adon-cyber/believersmeet-app/actions/runs/52814538178).

### Remaining M2.4-G and release gates

- Complete branch-aware API/data-scope work for the Church Dashboard and central Admin Console before exposing branch switching on those pages.
- Keep Events on its feature-specific event-manager branch picker unless event-role options are safely unified with the shared contract.
- Perform browser acceptance across single-branch and multi-branch accounts, Owner-without-secondary-membership, Branch Admin versus ordinary member, assigned worker versus unassigned worker, and branch-membership revocation. Verify row isolation in Accounting, Attendance, Groups, Pastoral Care and Visitors.
- Complete the 146-entry Staging migration-source replay preflight and ordered migration review before any Staging application.
- Keep Production untouched. No M2 migration or UI deployment has been applied to Staging or Production.
## M2.4 candidate status — December 29, 2026

- M2.4-A provisions new church organization/primary-branch identity, initial billing account and applicant membership in the church-insert transaction; it derives organization lifecycle from all branches and maps legacy subscription writes to the correct organization.
- M2.4-B backfills and synchronizes global profile account-eligibility snapshots across organization/branch memberships. It retires only the old legacy primary-branch mirror and preserves explicit invitations and revoked/removed branch membership states.
- M2.4-C mirrors only legacy `church_admin`, `pastor` and `deacon` profile roles to the user's current primary branch. It never copies finance roles and does not alter explicit invitation/administrator branch-role grants. A suspended legacy role may resume after account reactivation; a revoked grant is not silently restored.
- M2.4-D1 makes subscription entitlement and invoice generation organization-aware, deduplicates active billable member users across branches, and preserves the original bill-to branch/currency for all invoices and payments.
- M2.4-D2 adds billing-contact/Owner authorization, organization-scoped billing overview/interval/checkout endpoints, compatibility wrappers for the existing RPC names, audited billing-contact transfer, and shared legacy subscription-status display synchronization.
- The six M2.3-D2 read-only acceptance scripts have now passed stage-by-stage in the combined disposable PostgreSQL 17 workflow linked above.
- M2.4-E1/E2/E3 and M2.4-F1/F2A/F2B/F2C candidate migrations are committed, and their corresponding feature-level CI checks passed separately. They still require integrated release sequencing and real Staging cross-branch acceptance before multi-branch operations are enabled.
- M2.4-G is partially validated: P3.1 Governance/Governance History, P3.2 Collaboration and P3.3 Network Intelligence navigation options now require at least two approved branches. Their PostgreSQL 17/static tests passed on the latest stacked P3.1/P3.2/P3.3/Reports candidate branches. A shared active-branch selector/context is not implemented; existing feature workspaces still rely on legacy profiles.church_id unless their own feature-specific branch RPC is used. Full M2.4-G browser acceptance and migration-wide branch-context integration remain open.
- The selected branch still uses the Preview integration base. Preserve the exact 146-entry Staging migration-source manifest and complete the migration replay preflight before any Staging application.


## M2.4-A candidate implementation — December 29, 2026

Candidate migration: `20261229180000_m2_organization_provisioning_compatibility.sql`.

- Adds `church_organizations.status_control`. The default `branch_derived` mode follows all mapped branch statuses: any approved branch keeps the organization active; all rejected/closed branches close it; otherwise suspension/pending is derived from the remaining branch states.
- An explicit organization-wide suspension/override must set `status_control='administrator'`. Branch updates cannot silently reactivate or replace an administrator-controlled organization status.
- A private `AFTER INSERT ON churches` trigger provisions one organization, its primary branch and billing account for each newly inserted church. It pre-provisions only the applicant's organization/branch membership rows, using `legacy_profile_link` provenance, so the existing guarded profile-link flow can complete in the same transaction.
- The church status trigger updates that branch's lifecycle and recomputes the organization aggregate. Initial `owner` assignment is limited to approval of the organization's primary branch, after confirming the applicant is an active, unblocked `church_admin` linked to that same branch and that both membership rows exist. Approval of an additional branch requires an existing active, eligible Organization Owner and never grants another Owner to the branch applicant.
- A private `BEFORE INSERT OR UPDATE OF church_id, organization_id` subscription trigger fills the organization's ID from the bill-to branch, or rejects a mismatch. Its name sorts before the existing pricing-version snapshot trigger. This preserves the current approval RPC's subscription insert and its 60-day trial dates without rewriting that RPC in this phase.
- All four functions live in the private schema, use `SECURITY DEFINER` with an empty search path, and have direct client execution revoked.

Acceptance script: `supabase/tests/m2_organization_provisioning_compatibility.sql`.

M2.4-A remains a candidate and has not been applied to Staging or Production. Its migration and trigger behavior passed within the combined disposable PostgreSQL 17 M2.3-D2 run, including primary-branch Owner creation and secondary-branch Owner safeguards. The full live church-application approval RPC and browser flow still require Staging acceptance after the complete M2 sequence is separately authorized.

## Staging migration-source reconciliation — 30 December 2026

The read-only snapshot in `docs/STAGING_MIGRATION_SOURCE_MANIFEST_20261230.md` records all 146 versions in BelieversMeet-Staging through `20261229072418`. Each ledger version now maps to exactly one version-prefixed migration source file on this branch. Twenty-three missing one-statement source files were restored from the SQL retained in the Staging migration ledger.

The manifest records exact Git-blob matches, raw-byte differences and canonical SQL-token comparisons. All 37 multi-statement sources have been compared against the ordered Staging statement arrays and now have token-identical source files. Of the 51 remaining single-statement raw-byte differences, 48 are token-equivalent after formatting/comment/transaction-wrapper normalization; the other three are individually documented (a PostgreSQL type alias and two ownership/ACL provenance differences whose live Staging state was checked read-only).

Twenty-three missing single-statement migrations were reconstructed from the Staging ledger. Two more existing single-statement sources (chat-voice storage and private-chat identity/replies) were restored exactly from the ledger after identifying missing policy drops and a regex-escape mismatch. The multi-statement Singles Foundation migration was reconstructed from its 142 ordered Staging statements after finding that the old repository source omitted consent-document non-whitespace checks, a resolved-report-note constraint and restrictive photo-visibility safeguards. A regression test now protects those controls.

Do not replay historical migrations or repair migration history based only on source recovery. The manifest is a provenance reconciliation record, not an instruction to reapply anything.

This recovery changed repository files only. It did not change Staging schema/data/migration history and did not access or change Production. All M2 and P3.1 migrations remain candidates, not applied migrations.
