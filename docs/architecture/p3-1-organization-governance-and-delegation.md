# P3.1 — Organization Governance and Delegation

Status: P3.1-A read-only governance directory candidate on `work/p3-1-organization-governance-20261230`. It adds two SECURITY DEFINER read RPCs, a read-only workspace, navigation gating, and PostgreSQL 17/static acceptance tests. It has **not** been applied to Staging or Production and does not authorize a deployment.

## P3.1-A implementation status

Implemented in this candidate:
- `public.list_my_organization_governance_options()` returns only organizations where the caller is an active, eligible Owner or Administrator. It supplies the organization selector without allowing the client to enumerate organization IDs.
- `public.get_my_organization_governance_directory(uuid)` returns the selected organization, branch list, organization memberships, organization role assignments and explicit branch memberships/role assignments. The RPC derives the actor from `auth.uid()`, validates current profile state and M2.4 eligibility snapshots, and enforces the selected organization boundary.
- Both RPCs use SECURITY DEFINER with an empty search path, revoke direct execution from PUBLIC/anon, and grant only authenticated execution. The underlying M2 membership/role tables keep their direct client grants revoked.
- `organization-governance.html` loads its organization choices and directory through the secured RPCs. It does not query protected membership/role tables directly. Its management forms call only the P3.1-B role lifecycle RPCs, require a reason, confirm destructive actions, and do not expose branch-role or financial-role mutation.
- `js/workspace-nav.js` shows the Organization Governance link only when the options RPC confirms an eligible Owner/Administrator assignment. Missing migrations or permission errors fail closed, leaving the existing single-church workspace unchanged.
- The PostgreSQL 17 fixture covers Owner/Administrator access, branch-only/Auditor/Finance Viewer/member denial, cross-organization isolation, blocked/stale eligibility denial, selector restrictions, and no direct authenticated table SELECT. Static tests cover the RPC, UI and navigation boundary.

Validation: P3.1 Organization Governance PostgreSQL 17 workflow passed on the candidate commit `3ee8140840dd6b2c1e85810b2f0ed8acf681d8cf`. This is isolated disposable test data only; it is not a Staging database test.

## P3.1-E implementation status — permission-filtered Governance History

The candidate migration `20261230180000_p31_governance_audit_read_model.sql` introduces:
- `public.list_my_organization_audit_options()`, which returns only organizations where the signed-in person has an active, eligible Owner, Administrator or Auditor role.
- `public.get_my_organization_governance_audit(uuid, timestamptz, uuid, integer)`, a cursor-paginated, read-only history RPC limited to organization-role, Owner-handover and branch-role events.
- Owner/Administrator reason visibility is calculated separately from history authorization. Auditors may view governance activity but the RPC returns a null reason for every event. Finance Viewers and other roles are not authorized.
- The response is a safe projection: event type, actor and target display names, branch name, allow-listed role code and timestamp. It does not return raw audit JSON, email addresses, financial event payloads, donor information, Pastoral Care records or private messages.
- The history query filters out all non-governance audit actions and uses bounded page sizes (1–100), deterministic timestamp/ID ordering and a continuation cursor. A supporting partial index is added for the governance event stream.
- `governance-audit.html` is a separate read-only page. It uses only the audit-options and audit-history RPCs, displays timestamps in Kampala/EAT, and reveals the reason section only when the server sets `can_view_reasons` to true.
- `js/workspace-nav.js` exposes Governance History to eligible Owners, Administrators and Auditors through the separate audit-options permission gate. Auditor access does not reveal the Organization Governance membership directory or role-management controls.

Validation: candidate commit `f5bdb9aaea3686f75c33ecca38cfd286e9cf8f2d` passed the P3.1 PostgreSQL 17 workflow and Staging backup-helper static validation workflow. The PostgreSQL fixture verifies Owner reason visibility, Auditor reason redaction, Finance Viewer/ordinary member/blocked/stale/branch-only denial, cross-organization isolation, non-governance event exclusion, deterministic cursor pagination and empty-page behavior. Static tests compile the page script and validate that it uses only the secured audit RPCs.

## P3.1-F implementation status — member invitations and onboarding

The candidate migration `20261230190000_p31_organization_member_invitations.sql` adds a private, one-time invitation lifecycle:

- `private.organization_member_invitations` stores the target email, organization, optional branch, one-time token, expiry, inviter and accepted/revoked/expired state. It uses forced RLS, with all direct table privileges revoked from browser roles and service_role. A pending invitation token is returned only by its create RPC and never by the list RPC.
- `public.create_my_organization_member_invitation(...)` supports Owner-only organization-wide invitations. Branch invitations require an Owner or an Organization Administrator with an active, explicit Branch Admin assignment in that exact approved branch. Pending duplicate invitations for the same email and scope are rejected.
- `public.list_my_organization_member_invitations(...)` returns invitation metadata without tokens. Owners can see the organization scopes they govern; delegated Administrators see only invitations for branches where they hold the corresponding Branch Admin delegation.
- `public.revoke_my_organization_member_invitation(...)` revokes pending invitations only, requires a reason, and writes a private audit event. Expired or accepted invitations cannot be revoked.
- `public.check_organization_member_invitation_signup(uuid,text)` is a service_role-only preflight for the existing `member-signup` Edge Function. It checks a pending, unexpired token, matching normalized email, active organization and approved branch when present.
- `public.accept_my_organization_member_invitation(uuid)` accepts only for a signed-in Supabase Auth user with a verified email that exactly matches the invitation. Token consumption and membership/audit updates occur in the same transaction. Repeated acceptance by the same user is idempotent; another user cannot reuse an accepted token.
- An organization-wide invitation creates organization membership only. A branch invitation creates organization membership if needed plus one explicit active/approved branch membership for the named branch. An existing active membership is preserved; stale or non-active membership state fails closed. No organization role, Branch Admin role or financial role is granted.
- The branch membership's billable flag follows the existing profile role for billing. The invitation RPC does not update `profiles.church_id`; multi-branch membership remains represented by explicit M2 membership rows.
- `supabase/functions/member-signup/index.ts` accepts an optional invitation token and validates it through the service-role preflight. It reuses the existing server-side IP rate limiter with an empty join-code value, and remains a preflight only. Supabase Auth still handles account creation and email OTP verification.
- `join-church.html` retains the existing `join_church_by_code` route for normal church join-code users. Invitation links use the same email-OTP signup journey but, only after email verification (or for an already signed-in matching verified account), call the separate invitation-acceptance RPC.
- `organization-governance.html` lets authorized Owners create organization or branch invitations and delegated Administrators create only exact-branch invitations. The one-time link is shown once and copied/shared manually. Pending invitations can be reviewed and revoked. No automatic invitation-email delivery is claimed.
- `member-invitation-accepted.html` explains whether the person joined the organization or the specifically invited branch, and clarifies that membership does not itself grant leadership or financial permissions.
- Invitation-created, accepted, expired and revoked events are included in the safe governance audit projection. Auditor access remains reason-redacted.

Validation: candidate commit `e01de57599d621cf8d28140481de645245269be8` passed the P3.1 PostgreSQL 17 workflow, including the governance static contracts, invitation OTP/legacy join-code regression tests, and the disposable PostgreSQL fixture. Runtime coverage includes Owner/Admin invitation scope, exact-branch Branch Admin delegation, duplicate prevention, service-role signup preflight, email mismatch/unverified denial, expired/revoked token denial, organization-only vs branch-only membership creation, one-use acceptance, no role grants, and Auditor-safe invitation audit visibility. This is not a Staging database test.

## P3.1-D implementation status — explicit branch-role delegation

The candidate migration `20261230170000_p31_branch_role_lifecycle.sql` adds `public.manage_my_branch_role_assignment(uuid, uuid, uuid, text, text, text)` and reuses the existing M2 `branch_memberships` and `branch_role_assignments` records.

- An active, eligible Organization Owner may grant, suspend, reactivate or revoke branch roles in any approved branch mapped to that Owner's organization.
- An Organization Administrator may manage Pastor, Deacon, Group Leader and Event Manager assignments only in a branch where that Administrator has an active, explicit Branch Admin assignment and active, approved membership in that exact branch.
- Only an Organization Owner may grant, suspend, reactivate or revoke the Branch Admin role itself.
- The target must have an active, eligible organization membership and an explicit active, approved membership in the exact target branch. A role in one branch never authorizes actions in another branch.
- The branch must be mapped to the selected organization and have approved status. Cross-organization branches, blocked/inactive targets, missing branch memberships and self-targeting are rejected.
- Every mutation requires a 10–500 character reason, uses the existing assignment lifecycle, and writes a branch-specific metadata-only organization audit row in the same transaction. Direct client table writes remain unavailable.
- The Governance workspace now renders branch-level role controls only where the current Owner/Admin scope permits them. It routes those controls to the branch RPC, carries the exact branch ID, and requires a reason. The server remains authoritative even if a client alters the request.

The disposable PostgreSQL 17 fixture now includes two branches, an Administrator delegated as Branch Admin in only the East branch, a Branch Admin with no organization governance role, an ordinary member, an explicit target member in both branches, a blocked target, and an organization in another tenant. It verifies:
- Administrator access denied in the non-delegated branch.
- Administrator cannot grant Branch Admin.
- Administrator can manage ministry roles in the delegated branch only.
- Branch Admin without an Organization Owner/Administrator role cannot invoke P3.1 governance management.
- Owner can manage roles in both approved branches, including a branch where the Owner has no branch membership.
- Cross-organization branch, blocked target and target without explicit branch membership are rejected.
- Exactly seven branch-specific audit entries and expected final branch-role states.

Validation: latest candidate commit `d24ed52de672b267ecde735fe1635ccb2fd84b64` passed the P3.1 PostgreSQL 17 workflow and the backup-helper static validation workflow. Both static/UI security contracts and the disposable PostgreSQL 17 runtime fixture passed. This is not a Staging database test.

## P3.1-C implementation status — organization governance workspace

The first interactive workspace slice is now implemented in `organization-governance.html` and `js/workspace-nav.js`:

- Owners can grant, suspend, reactivate and revoke Administrator, Auditor and Finance Viewer assignments, subject to the server-side authority matrix.
- Administrators can manage Auditor and Finance Viewer roles only; the UI does not offer Administrator assignment controls to them.
- The role dialog requires a 10–500 character reason. Suspend/revoke actions and Owner transfer require an explicit confirmation.
- Owner transfer is shown only to an active Owner and only when another active, eligible organization member is available. The server RPC remains the final authority and performs the atomic handover.
- After a successful action, the directory is refreshed through the authorized read RPC. A successful handover that removes the caller's governance access shows a completion message instead of trying to keep the old workspace open.
- A current eligibility flag is returned by the read model so the UI does not offer grants or handovers to inactive, blocked or stale-snapshot accounts. Server-side checks remain authoritative.
- Branch-role delegation and financial-role changes remain intentionally outside this workspace; those controls must use separate branch-scoped permissions and acceptance tests.

Validation: the static suite parses the inline workspace script and asserts its RPC-only data access, role-action controls, reason requirements, confirmation behavior and server-scope gates. The P3.1 PostgreSQL 17 workflow passed on commit `fd4101f3660c041ee54d66b554d6aeeb6114a589` for both static contracts and the M2/P3.1 disposable runtime fixture.

## P3.1-B implementation status — secure organization role lifecycle

The following candidate functions are now implemented in `20261230220000_p31_organization_role_lifecycle.sql`:

- `public.manage_my_organization_role_assignment(uuid, uuid, text, text, text)` supports grant, suspend, reactivate and revoke for Administrator, Auditor and Finance Viewer roles.
- `public.transfer_my_organization_ownership(uuid, uuid, text)` performs Owner handover as one transaction. The incoming eligible Owner is activated before the outgoing Owner is revoked; the transaction checks that at least one eligible active Owner remains.
- All changes derive the actor from `auth.uid()`, lock the organization row, check current account status and membership eligibility, reject self-targeting, reject unapproved role transitions, and require a reason.
- Only an Owner can grant or change an Administrator assignment. An Administrator can manage the lower-privilege Auditor and Finance Viewer assignments only. Branch and financial roles remain outside these RPCs.
- Every successful mutation writes a metadata-only row to `private.organization_audit_log` in the same transaction. Idempotent repeated grants do not write duplicate audit entries. Failed actions do not create success audit rows.
- Owner assignments are intentionally excluded from the generic role lifecycle. Multiple active Owners remain supported; the migration does not add an exactly-one-Owner constraint.

Validation: the latest P3.1 PostgreSQL 17 workflow passed on commit `c9172e8b23f71badad0b3c1aa772316566c71062`. Its disposable fixture now exercises role grant, duplicate-grant idempotency, suspend/reactivate/revoke, Owner/Admin authority differences, self-escalation denial, cross-organization target denial, blocked-target Owner handover denial, atomic ownership transfer, organization selector visibility after transfer, final assignment state, and audit-row counts. Static contracts and PostgreSQL 17 runtime tests both passed.

Still not included in P3.1-A/B/C/D/E/F: billing-contact transfer and organization Owner recovery after every Owner becomes ineligible. Those require separate acceptance contracts and implementation slices.


Release dependency remains unchanged: M2.3/M2.4 must first pass their full release gates, and the exact Staging-applied migration-source manifest must be reconciled before any migration replay/application. Do not apply the P3.1-A migration to Staging by itself.

Baseline: M2 organization/branch foundation candidate at `0261bfdfef2539a9ea6464413b3cc6ae27e9f5df`. The M2 migrations remain candidate work and must pass their release gates before deployment. Do not replay the full Preview migration directory against Staging; reconcile the exact Staging-applied migration-source manifest first.

## 1. Outcome

Give an organisation's authorised leaders a clear, auditable way to manage organisation membership, assign organisation roles, and delegate explicitly scoped branch responsibilities.

An independent single-branch church must retain its familiar church workspace. An approved parent-organisation applicant may open its organization governance workspace from its first approved branch; other organizations become eligible for the multi-branch governance experience once they have at least two approved branches.

The governing rule is:

**Organisation authority manages the organisation. Branch authority manages only the explicitly assigned branch. Neither automatically grants access to another branch's restricted records.**

## 2. Reuse the M2 identity and role model

P3.1 must extend the existing M2 structures rather than create a second role system:

- `public.church_organizations` — organisation identity and lifecycle.
- `public.church_organization_branches` — the one-to-many organisation-to-church/branch mapping. Existing church UUIDs remain unchanged.
- `public.organization_memberships` — organisation membership and global account-eligibility snapshots.
- `public.branch_memberships` — explicit membership of an individual branch.
- `public.organization_role_assignments` — organisation-scoped role grants.
- `public.branch_role_assignments` — branch-scoped role grants.
- `private.organization_audit_log` — private, organisation-scoped administrative history.

The initial role catalog is the M2 catalog:

| Scope | Role | Intended authority |
|---|---|---|
| Organisation | Owner | Organisation identity, branch structure, owner/administrator assignments, organisation membership governance and billing-contact control. |
| Organisation | Administrator | Routine organisation administration and only the branch operations explicitly delegated to them. Cannot grant themselves Owner or take over billing authority. |
| Organisation | Auditor | Approved consolidated, read-only reporting and governance history; no unrestricted raw transaction or confidential ministry access. |
| Organisation | Finance Viewer | Approved aggregate financial reporting only; no raw journals, posting, approvals, reconciliation, refunds or payment actions. |
| Branch | Branch Admin | Administrative operations within the specifically assigned branch and permitted functions. |
| Branch | Pastor | Pastoral/ministry responsibilities in the specifically assigned branch; confidential case notes remain assigned-caregiver-only. |
| Branch | Deacon | Branch-scoped ministry responsibilities. |
| Branch | Group Leader | Branch-scoped group responsibilities. |
| Branch | Event Manager | Branch-scoped event and volunteer responsibilities. |

Existing financial roles (including Accountant, Finance Admin and Financial Approver) remain in the separate branch-level Finance role model. They must not be copied into organisation roles or implied by an organisation role.

Platform Super Admin remains separately controlled by the private platform-admin allowlist. It is not an organisation role.

## 3. Membership and delegation rules

1. Organisation membership does not create branch membership.
2. An organisation role does not by itself permit a person to read or edit branch attendance, member, visitor, event, finance, storage or pastoral records.
3. A branch role grant must name one branch and a user with an eligible organisation membership and an explicit membership in that same branch.
4. The branch must belong to the selected organisation. A role assignment cannot be attached to a branch from another organisation.
5. Existing `branch_role_assignments` are the first-line explicit branch-delegation records. Use their `granted_by`, `grant_reason`, assignment status, grant source and revocation metadata. Do not introduce a generic arbitrary-permission table unless an acceptance case proves that the existing branch-role model cannot express the required delegation.
6. Organisation Administrators may not create or modify Owner, Administrator, billing-contact or financial-role grants. Owner-only controls must be protected by server-side checks.
7. Branch Admin authority never extends to another branch. A person serving in two branches requires separate active branch memberships and role assignments in both.
8. Revoking or suspending a role in one branch must not silently remove a separately granted role in another branch.
9. A global account block or deactivation must suspend effective access everywhere through the M2 eligibility lifecycle. Re-activation must not silently resurrect a revoked grant.
10. Role and membership changes must be auditable and transactional: either the authorised change and its audit record both commit, or neither does.

## 4. Owner continuity and non-escalation

- An organisation must never be left without an eligible active Owner through an ordinary self-service operation.
- Owner transfer must verify the incoming Owner is an active, unblocked organisation member with current eligibility snapshots.
- The transfer must grant the incoming Owner and retire or demote the outgoing Owner in one transaction, with an immutable audit event.
- A user cannot grant themselves a higher role, approve their own elevation, or bypass the organisation scope check by changing a client-supplied organisation or church ID.
- An Administrator cannot assign Owner or Administrator, change the billing contact, or alter platform Super Admin status.
- A Branch Admin cannot assign themselves into another branch or into a financial role.
- If no eligible Owner remains because an account is deleted or globally blocked, recovery must use a separate privileged recovery process with explicit audit evidence. Do not create an implicit automatic Owner.

The implementation must decide whether an organisation may have multiple simultaneous Owners. Until that decision is approved in the acceptance fixtures, do not add a database constraint that assumes exactly one Owner.

## 5. Privacy and separation boundaries

- Organisation Auditor receives only documented aggregates and a limited, purpose-appropriate governance audit view. No direct access to raw financial journals, payment credentials, donor-level private information or pastoral records.
- Organisation Finance Viewer receives permitted aggregate financial views only. It cannot create, edit, submit, approve, post, reconcile, reverse or refund.
- Finance maker-checker separation remains branch-level. The preparer cannot approve their own journal, reconciliation or budget decision.
- Pastoral Care notes remain visible only to the assigned, active caregiver with the correct branch permission. Owner, Administrator, Auditor and Finance Viewer roles do not bypass that boundary.
- Beneficiary/welfare, counselling, child-protection, private message and sensitive member information are excluded from general organisation dashboards and audit payloads.
- Audit details must record administrative facts (actor, target, organisation, branch, action, reason, timestamp and safe before/after role metadata) but must not copy case notes, credentials, authentication tokens or private message contents.
- Every exposed table remains RLS-enabled. Client UI visibility is supplementary; RPC, RLS and Storage controls enforce access server-side.

## 6. Governance actions to design

The first implementation slice should provide secure, auditable actions for:

1. Read the organisation directory and current organisation/branch membership status.
2. Add or remove eligible organisation members using the approved invitation/onboarding path.
3. Assign, suspend, reactivate and revoke organisation roles within the actor's authority.
4. Assign, suspend and revoke branch roles for a selected branch without changing the user's membership in other branches.
5. Transfer organisation ownership without a zero-owner interval.
6. Review a permission-filtered organisation governance history.
7. Show the actor the exact organisation and branch scope before confirming a sensitive change.

Do not build a broad permission editor in the first slice. Start with the fixed role catalog above and explicitly tested role transitions. New permission codes require a documented use case, security review and tests before implementation.

## 6A. P3.1-A read-only directory boundary

The first implementation slice adds `public.get_my_organization_governance_directory(uuid)` as a read-only server-side entry point.

- Only an active, unblocked user with an active organization membership, current M2.4 account-eligibility snapshots, and an active Owner or Administrator assignment may call it.
- Organization membership alone, Branch Admin, Pastor, Deacon, Group Leader, Event Manager, Auditor and Finance Viewer do not receive this people-management directory.
- The caller's identity is derived from `auth.uid()`; the requested organization ID is always checked against that actor's own active organization membership and role.
- The response contains organization metadata, the organization's branches, organization membership status, and explicit branch membership/role status. It is not a grant of access to underlying tables.
- Member identity fields are limited to display name and email for the Owner/Administrator directory. Phone, private profile content, financial data, payments, donor records, pastoral cases/notes, child-protection/welfare data and private messages are not returned.
- The function uses SECURITY DEFINER with an empty search_path, schema-qualified objects, execution granted only to authenticated callers, and no direct client SELECT grants on M2 governance tables.
- Audit-history access is intentionally not bundled into this directory. A separate Auditor/Owner/Admin read surface will expose only allow-listed administrative metadata after the audit payload contract is implemented.
- P3.1-A is read-only: it does not invite/remove members, grant/suspend/revoke roles, change billing contacts or transfer ownership.

The M2 schema currently permits more than one active Owner assignment. P3.1-A preserves that model and adds no single-owner constraint. P3.1-B must enforce that ordinary owner removal/transfer never leaves an organization without at least one active, eligible Owner, and must perform transfer plus audit atomically.

## 7. Server-side implementation requirements

Every mutating action must be implemented by a narrowly scoped server-side RPC or trusted service. Required controls:

- Derive the actor from `auth.uid()`; never trust a client-supplied actor ID.
- Check active, unblocked profile state and organisation-membership eligibility.
- Check the actor's active organisation role and, for branch operations, exact branch membership and role/delegation.
- Verify the selected branch is mapped to the selected organisation.
- Validate the target user's organisation and branch memberships independently.
- Use fixed role allowlists; reject unknown or higher-privilege role transitions.
- Require a meaningful reason for privileged grant, revocation and ownership-transfer actions.
- Write `private.organization_audit_log` in the same transaction as the change.
- Use function-level empty `search_path` on SECURITY DEFINER routines and schema-qualify object references.
- Revoke execution from PUBLIC and anon; grant only the exact authenticated/trusted caller roles required.
- Do not grant direct client writes to membership, role-assignment or audit tables.
- Keep role assignment, revocation and audit history idempotent and safe under retry.
- Return human-readable outcome messages to the UI; never expose raw SQL errors, role internals or RPC names.

## 8. Acceptance scenarios before implementation is considered complete

### Organisation scope
- A member of Organisation X cannot enumerate or read Organisation Y.
- Organisation membership alone cannot read a branch's private attendance, visitors, events, member details, files or Finance records.
- A branch role granted in Branch A does not work in Branch B.
- A target branch from another organisation is rejected even if the actor is an Owner or Administrator.

### Role administration
- An Owner can perform approved Owner-level governance actions.
- An Administrator can perform only the documented routine actions and cannot grant Owner, Administrator or billing-contact control.
- An Auditor has only permitted aggregate and audit views.
- A Finance Viewer cannot access raw journals or perform financial mutations.
- Unknown role codes, self-elevation, unauthorised escalation and duplicate active grants are rejected.
- Suspending or revoking one branch role leaves a separately granted role in another branch unchanged.

### Ownership and audit
- Owner transfer is atomic, checks the target's current eligibility and leaves at least one active Owner.
- An unauthorised user cannot transfer ownership or remove the last active Owner.
- Each successful governance change has exactly one corresponding audit record with actor, target, organisation, branch (when relevant), reason and timestamp.
- A failed change leaves no audit record that falsely implies success.
- Audit records cannot be edited or deleted by client roles.

### Finance and Pastoral Care
- Organisation roles never grant branch financial roles.
- Finance maker-checker separation remains enforced.
- Organisation Owner/Administrator/Auditor/Finance Viewer cannot read confidential Pastoral Care follow-up notes unless the user independently qualifies as the assigned active caregiver.
- General governance reports and audit details exclude confidential pastoral, welfare, child-protection and private-message contents.

### Compatibility
- Existing single-branch churches retain their current UI and workflows.
- Existing church UUIDs, branch membership provenance, subscription bill-to branch, invoices, payments, currency and merchant settlement are unchanged.
- A person in multiple branches is still counted once for organisation billing.
- Existing explicit invitations and revoked/removed membership states are preserved.

## 9. Delivery sequence

**P3.1-A — Governance contracts and read model**
- Confirm the role-transition matrix and the precise Owner/Admin authority.
- Define read-only organisation and branch membership views.
- Add disposable PostgreSQL 17 fixtures for positive and negative access cases.

**P3.1-B — Secure role lifecycle**
- Implement audited grant, suspend, reactivate, revoke and ownership-transfer RPCs.
- Add tests for non-escalation, owner continuity, cross-branch isolation, eligibility snapshots and atomic audit.

**P3.1-C — Governance workspace**
- Add the organisation governance interface for authorised roles.
- Make the selected organisation and branch explicit in every management screen.
- Preserve the existing single-church experience.

**P3.1-D — Acceptance and release evidence**
- Run static, PostgreSQL 17 runtime, role/account browser and mobile acceptance.
- Reconcile the Staging migration-source manifest before any Staging migration replay.
- Do not apply any candidate migration to Staging without separate explicit authorisation. Production remains untouched.

## 10. Current dependencies and non-goals

- Depends on the M2.3 organization/branch identity, membership and role-assignment foundation and the M2.4 lifecycle/security compatibility work.
- M2 candidate migrations are not a release. Their complete acceptance, the Staging migration-source manifest and the applicable browser checks remain release gates.
- This phase does not redesign branch Finance roles, Pastoral Care assignment rules, billing/settlement ownership, platform Super Admin permissions or the existing church UUID model.
- This phase does not deploy or apply migrations. It first establishes the authority contract and executable acceptance cases.
