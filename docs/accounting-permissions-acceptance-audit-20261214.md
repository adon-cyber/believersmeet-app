# BelieversMeet Accounting Permissions & Workflow Acceptance Audit

**Audit date:** 14 December 2026  
**Review branch:** `work/accounting-permissions-acceptance-audit-20261214`  
**Reviewed baseline:** Accounting recovery branch at `0f052e9a6fa1ff7f60c9292d38ad644bb50e8fe1` (PR #35 draft)  
**Status:** Source audit and GitHub CI pass; disposable-child behavior test passes with owner substitution; canonical migration replay and Preview/browser acceptance remain open.

## 1. Scope and safety

The Vercel project lookup confirmed the linked project is on the Hobby plan. The latest recorded deployment for this `work/*` audit branch was canceled by the Ignored Build Step, while the GitHub Vercel status reports the account build-rate limit. No eligible `preview/*` branch has been created from this audit work yet.

**Latest CI evidence:** GitHub Actions run #799 on the current head `ca0ead965774fcea3cc41dfc5bed4033c72d4c17` passed. All tracked JavaScript files passed `node --check`, and the full `node --test tests/*.test.cjs` suite passed **381/381 (0 failed)**, including all 14 new Accounting acceptance checks.

**Disposable database behavior test:** A child branch `bm-permissions-audit-acceptance-20261214` was created from the separate Neon clean replay branch. A test-only copy of both migration files was applied there with only the execution-role preflight/owner target adapted from `postgres` to `neondb_owner` (the committed migration files were not changed). The trigger behavior test then confirmed that creator and submitter were each denied for `approved`, `returned` and `rejected` transitions, while an independent reviewer completed all three transitions. Synthetic auth users, church and budgets were removed within the test block. Follow-up inspection confirmed the child has the guard function/trigger and corrected role description, zero synthetic test rows remain, and the parent `bm-accounting-final-replay` still has no guard function/trigger or role-description change.

**Replay limitation:** This is behavioral validation of the guard logic on a disposable child, not canonical migration replay. The migrations deliberately require execution as `postgres`; the connected Neon execution role is `neondb_owner`, and the Neon connector cannot authenticate as the existing `postgres` role because its password is unavailable. A canonical PostgreSQL replay under the required migration owner remains a gate before rollout.

This audit checks the relationship between the financial role catalogue, church-scoped permission evaluation, page/workspace visibility, workflow action guards and the database RPCs that enforce financial transitions.

The source review is not evidence that the latest code has been accepted in a browser or applied to Supabase Staging. No database migration was applied by this audit. No Staging or Production data, Auth settings, financial records, feature gates, deployment, merge or Production resource was changed. The new budget guard is a forward-only migration candidate on this review branch and requires its own disposable clean replay plus separately approved Staging rollout.

The existing PR #35 recovery work remains a separate draft. This audit branch was created from its code-bearing recovery head so that acceptance work and any follow-up correction remain isolated.

## 2. Authorization model verified in source

The role check in `20261120110000_church_financial_roles_permissions.sql` is an `EXISTS` query over the user's active church-scoped assignments. A permission is effective only when the profile is active and unblocked, the church is approved, the assignment has not been revoked, the role is active, and the role grants the requested permission. The query is tied to the user's own `auth.uid()` profile and the supplied church ID.

Consequences for acceptance:

- A user with multiple active roles receives the union of the permissions granted by those roles.
- Revoking one role removes only the permissions no longer supplied by any remaining active role.
- Legacy `profiles.role = 'finance'` does not itself grant the Accounting permission catalogue.
- A church context in the URL is not sufficient authorization. The user must still pass the church-scoped permission check.
- Super Admin status is not a substitute for an assigned church financial permission in the Accounting dashboard.

The Finance Team management boundary is separate from operational Finance permissions. Migration `20261127190000_church_admin_managed_financial_roles.sql` changes the management predicate to require the active, unblocked Church Admin of the same approved church, removes `accounting.roles.manage` from Finance Administrator, and protects the roster RPC with the same check. This matches the Finance Team page's Church Admin-only wording.

## 3. Role-to-responsibility baseline

The table below summarizes the current migration-defined role grants. It is a source-derived baseline, not a substitute for checking the live Staging catalogue before rollout.

| Role | Current operational scope | Important boundary |
|---|---|---|
| Finance Administrator | Accounting setup and controls, chart/funds/departments, periods, settings, journal creation/posting/reversal, budgets, reconciliation preparation/management, FX configuration and valuation management, fiscal-year close authority | Does not have journal-approval or reconciliation-approval permission; does not assign/revoke financial staff roles |
| Accountant | Journal creation, posting and reversal; account maintenance; expense and bill work; fiscal-year preparation; FX valuation management; reports | Does not have journal-approval, reconciliation-approval or FX-valuation-approval permission |
| Treasurer | Treasury/reconciliation management, financial oversight, and delegated bill/expense/budget approval; FX valuation management | Does not have reconciliation-approval or FX-valuation-approval permission |
| Budget Manager | Create/revise budgets, maintain lines and allocations, monitor budget-versus-actual, submit budgets | Does not have budget-approval permission |
| Financial Approver | Journal, budget, reconciliation, exchange-rate and FX-valuation approval, plus delegated expense and bill approvals | Must be independent of the creator/preparer and submitter; period-reopening grant needs policy confirmation below |
| Financial Viewer | Read access to permitted accounting settings, ledger structures, journals, budgets, reconciliations, currency/rate and reporting information | No create, manage, submit, approve, post, reverse or period-reopen grant in the current role catalogue |

### Notable role-catalogue decisions

1. **Church Admin owns financial staff access.** The Finance Administrator's legacy `accounting.roles.manage` grant is removed in the Church Admin management migration and again in the recovered native-workflow permission reconciliation. Role assignment/revocation must remain Church Admin-only.
2. **Finance role descriptions did not fully match their grants; metadata-only corrections are now on this branch.** The forward-only migration `20261214201500_accounting_financial_approver_role_description.sql` now updates both descriptions. Financial Approver's description discloses journal, budget, reconciliation, exchange-rate, FX-valuation, expense and bill approvals, creator/preparer/submitter separation and its existing period-reopen authority. Finance Administrator's description explicitly limits it to Accounting configuration and oversight and states it cannot assign or revoke staff financial roles. The migration changes no permission rows or assignments. A disposable database query confirmed both roles lack `accounting.roles.manage`.
3. **Period reopening remains an explicit policy decision.** The recovered permission catalogue grants `accounting.periods.reopen` to both Finance Administrator and Financial Approver. The database RPC also requires a 10–500 character reason, rejects reopening by the user who closed the period, enforces reverse-chronological order, blocks covered fiscal-year close runs, and records an audit event. The current grant is left unchanged in this audit. Decide whether Financial Approver should retain this high-impact control or whether reopening should be limited to a narrower controller role.

## 4. Workflow source review

| Workflow | Source-level safeguards found | Acceptance still required |
|---|---|---|
| Journal create / submit / approve / post | Journal submit is creator-bound; approval requires `accounting.journals.approve` and rejects the creator; posting requires `accounting.journals.post`, a valid balanced journal and independent approval whenever `approval_required` is true | Verify threshold cases, user-visible queues, role-specific buttons, and rejection of direct unauthorized RPC calls |
| Budget prepare / submit / approve | Budget Manager has manage/submit but not approve; Financial Approver has approve. Existing approval code checked the submitter but did not also check the original creator | **Correction added on this branch:** database trigger checks both creator and submitter for approve/return/reject transitions; UI now hides and rejects review actions for either person. Validate by migration replay and negative tests |
| Bank / cash reconciliation | V2 approval requires `accounting.reconciliation.approve` and rejects both the preparer and submitter; completion is a separate state transition | Verify maker, submitter and approver combinations, native-currency balances, matching completeness and completion authority |
| Exchange rates | UI and RPC approval require an independent approver; corrected rates preserve revision history | Verify rate creator cannot approve either initial or correction draft and that history remains append-only |
| Period-end FX valuation | RPC approval requires `accounting.fx_valuation.approve` and rejects both preparer and submitter; posting the generated journal requires journal-post permission | Verify gate-off behavior, preparer/submitter/approver combinations, no-adjustment completion, cancellation and reversal |
| Fiscal-year close | Preparation requires the dedicated prepare permission; finalization requires close permission, a different user from the preparer, an audited reason and a posted independently approved closing journal | Verify annual period readiness and all denied/allowed role combinations on a disposable database |
| Monthly period close / reopen | UI distinguishes `accounting.periods.manage` from `accounting.periods.reopen`; both require a reason and go through server RPCs | Confirm the live RPC implementation and obtain the policy decision on Financial Approver reopening |

## 5. Findings register

### BM-ACCT-PERM-001 — Budget creator could be bypassed by an alternate submitter

**Severity:** High  
**Status:** Corrective change added on this branch; source CI and disposable-child behavior test passed. Canonical `postgres`-owner replay remains pending.

The previous budget approval function compared the reviewer with `submitted_by` but did not compare the reviewer with `created_by`. The UI made the same submitter-only comparison. A second user with submit permission could therefore submit a budget created by a user who also held approval permission, allowing the original creator to approve or return/reject their own work.

**Correction on this branch:**
- New forward-only migration `20261214191500_accounting_budget_creator_checker_guard.sql` adds a row-level guard for submitted-to-approved/returned/rejected transitions.
- The guard rejects a reviewer who is either the original creator or the submitter, and fails closed when the actor or creator identity is unavailable.
- `js/accounting-budgets.js` now applies the same creator-and-submitter rule when rendering review actions and immediately before invoking the review RPC.
- `tests/accounting-permissions-acceptance.static.test.cjs` adds source-contract checks.

The database trigger is defense in depth; existing budget RPC permission, status and audit checks remain required. This migration has not been applied to Staging or Production.

### BM-ACCT-PERM-002 — Financial role descriptions did not match their grants and management boundaries

**Severity:** Medium  
**Status:** Metadata correction added and applied successfully on the disposable acceptance child; canonical `postgres`-owner preflight still needs confirmation.

The Finance Administrator description still said it managed financial roles even though the actual role grant had been removed, and the Financial Approver description omitted its expanded approval powers and period-reopen grant. The updated `20261214201500_accounting_financial_approver_role_description.sql` corrects both descriptions without changing permission rows or assignments. A disposable branch query confirmed that neither Finance Administrator nor Financial Approver has `accounting.roles.manage`.

### BM-ACCT-PERM-003 — Financial Approver can reopen accounting periods

**Severity:** Medium  
**Status:** Policy decision required; no permission change made.

The role catalogue grants `accounting.periods.reopen` to Financial Approver. The interface exposes the reopen action when that permission exists. Confirm whether this role should be able to reopen a closed period, or whether that action belongs exclusively to Finance Administrator / a dedicated financial controller. Test that reopening remains reasoned, audited, ordered and independently authorized regardless of the decision.

### BM-ACCT-PERM-004 — Permission state could remain stale in an open session

**Severity:** Medium  
**Status:** Corrected on this branch; browser revocation test still pending.

Feature modules copy their permission snapshot during initialization, so a role revoked while the page remained open could leave stale controls visible until a reload. Database RPCs continued to reauthorize every financial action, so the stale UI did not itself grant access. The dashboard now rechecks the full permission map when the user presses Refresh and when the browser tab becomes visible again. If any permission changed, it reloads the page so every module initializes with the new server-authorized map. If verification fails, the dashboard hides its content and fails closed. Browser acceptance must still revoke a role in a second session and prove the stale controls disappear on tab return or Refresh.

### BM-ACCT-PERM-006 — Dashboard did not request all permissions used by Accounting modules

**Severity:** Medium  
**Status:** Corrected on this branch; GitHub Actions and browser verification pending.

The dashboard's `FINANCIAL_PERMISSION_KEYS` list omitted seven keys that the loaded Accounting administration modules directly check: `accounting.periods.reopen`, `accounting.fiscal_year.read`, `accounting.fiscal_year.configure`, `accounting.fiscal_year.prepare`, `accounting.fiscal_year.close`, `accounting.fx_accounts.manage`, and `accounting.approvals.rules.manage`. Since the dashboard only populates `state.permissions` for keys in this list, the affected `can(...)` checks always returned false even when those grants existed in the database. This hid or disabled period reopening, fiscal-year workflows, FX mapping and approval-threshold configuration for authorized roles.

The role catalogue on the disposable Accounting replay confirms that these grants exist for Finance Administrator, Accountant, Financial Approver and other roles according to their responsibilities. The dashboard now requests all seven missing keys. A new regression test scans the Accounting JavaScript modules and fails whenever a literal permission check is absent from the dashboard verification list.

### BM-ACCT-PERM-005 — Browser and live Staging acceptance are still outstanding

**Severity:** Release gate  
**Status:** Blocked on eligible Vercel Preview deployment and separately approved Staging rollout.

Static checks, migration replay and SQL behavior tests do not prove that a real user sees the correct screens or that responsive navigation, disabled states, queues and denial messages work in the browser. The Vercel deployment-rate limit currently prevents a fresh eligible Preview build. No merge or rollout is authorized by this audit.

## 6. Acceptance test matrix

Use dedicated disposable users and a disposable church/database copy. Do not use real donations, live bank balances or production financial data.

| Test | Setup | Expected result |
|---|---|---|
| Role visibility | Sign in separately as each of the six standard roles | Only sections and actions granted to that role are displayed |
| Permission union | Assign two roles to one test user | Effective permissions equal the union; removing one role preserves only grants from remaining roles |
| Church isolation | User assigned to Church A requests Church B context and RPCs | No Church B financial records or actions are authorized |
| Finance staff management | Finance Administrator and Super Admin try to open roster/assign/revoke | Denied; active Church Admin of the same approved church can manage with reason/audit |
| Journal maker-checker | Accountant creates/submits; approver reviews; poster posts | Creator cannot approve; posting fails before required approval; independent approval and authorized posting succeed |
| Budget maker-checker | Budget Manager creates; another user submits; test creator also has Financial Approver | Original creator cannot approve/return/reject; independent reviewer can decide; submitter cannot decide |
| Reconciliation maker-checker | One user prepares/submits; another approves; authorized actor completes | Preparer and submitter cannot approve; incomplete matching cannot be approved; completion is separate |
| Exchange-rate approval | Creator creates/corrects; another approver reviews | Creator cannot approve own draft/correction; approved revision is immutable and auditable |
| FX valuation | Separate preparer, submitter and approver; gate controlled only in disposable environment | Creator/submitter cannot approve; generated journal posting is separately permissioned |
| Fiscal-year close | Accountant prepares; Finance Administrator finalizes after close-journal approval | Preparer cannot finalize; unresolved readiness conditions block close |
| Period close/reopen | Compare Finance Administrator and Financial Approver accounts | Each action follows the approved policy, reason requirement, audit trail and chronological constraints |
| Role revocation | Revoke a user's only grant for a capability while they have an open browser session | Subsequent RPC is denied; after permission refresh/reload the associated screen/actions disappear |

## 7. Disposable database acceptance completed

A child branch `bm-permissions-audit-acceptance-20261214` was created from the dedicated clean Accounting replay branch `bm-accounting-final-replay` in the separate Neon test project. The following source migrations were exercised there:

- `20261214191500_accounting_budget_creator_checker_guard.sql`
- `20261214201500_accounting_financial_approver_role_description.sql`

Neon supplied the database connection as `neondb_owner`, while the committed migrations deliberately require `current_user = 'postgres'`. The canonical migration files were not weakened. For this isolated test only, the ownership preflight and the trigger-function owner target were substituted for the Neon child database's `neondb_owner` role; the DDL, trigger, permission revocations and role-description UPDATE statements were otherwise the migration contents. This proves the SQL behavior on the replay schema but is not evidence that the strict PostgreSQL-owner preflight itself has run under the `postgres` credential.

**Runtime results: 10/10 passed.** Synthetic users, church and budgets were created only in the disposable child, then deleted after the tests. The creator was denied approve/return/reject; the submitter was denied approve/return/reject; an anonymous actor was denied approval; and a separate reviewer was able to approve, return and reject. Each denied attempt left the budget in `submitted`.

A role catalogue query after the metadata migration showed Finance Administrator (45 grants) and Financial Approver (22 grants) both have `accounting.periods.reopen` but neither has `accounting.roles.manage`. Budget Manager has 10 grants and neither period-reopen nor staff-role management. No role permission rows or live user assignments were changed by these tests.

## 8. Required evidence before Staging rollout

- New GitHub Actions run passes JavaScript syntax and the full repository test suite.
- Disposable PostgreSQL replay applies the new budget guard after the current Accounting baseline.
- Negative database tests attempt budget approval, return and rejection by the creator and submitter; all must fail without changing budget status or approval history.
- Positive test confirms an independent reviewer can decide and the audit event is recorded.
- Browser evidence covers each role on desktop and mobile, including disabled/hidden actions, approval queues, no-access states and role revocation.
- Church isolation is verified with at least two disposable approved churches.
- The Financial Approver period-reopen policy and corrected role description are decided and reflected in the catalogue.
- Backup, migration rollout, post-deploy verification and rollback steps are reviewed before a separately approved Staging rollout.

## 9. Current branch changes

- `js/accounting-budgets.js`: creator and submitter checks added to budget review action visibility and handlers.
- `js/accounting.js`: all seven module-referenced permission keys now load into the dashboard permission map; Refresh and tab-return events revalidate permissions and reload every feature module when a grant changes.
- `supabase/migrations/20261214191500_accounting_budget_creator_checker_guard.sql`: forward-only database guard for budget review transitions.
- `supabase/migrations/20261214201500_accounting_financial_approver_role_description.sql`: metadata-only corrections for both Finance Administrator and Financial Approver descriptions.
- `tests/accounting-permissions-acceptance.static.test.cjs`: 14 source-contract and syntax tests covering permission boundaries, module-to-dashboard permission completeness, permission revalidation after role changes, maker-checker workflows, role-description consistency and period controls.
- `docs/accounting-permissions-acceptance-audit-20261214.md`: this audit register and acceptance plan.
