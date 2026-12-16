# BelieversMeet Accounting Permissions & Workflow Acceptance Audit

**Audit date:** 14 December 2026  
**Review branch:** `work/accounting-permissions-acceptance-audit-20261214`  
**Reviewed baseline:** Accounting recovery branch at `0f052e9a6fa1ff7f60c9292d38ad644bb50e8fe1` (PR #35 draft)  
**Status:** Source audit, canonical Neon replay, verified Staging logical backup, the three approved Staging migrations and post-rollout database verification are complete. A further review-branch correction now adds immediate notification and permission refresh when financial roles change; its migration is not applied to Staging. Current CI passes 384/384 tests, including 17 Accounting acceptance tests. A READY Vercel Preview and browser role acceptance remain open.

## 1. Scope and safety

The linked Vercel project is on the Hobby plan. The current project-level Ignored Build Step was confirmed in the deployment log: `case "$VERCEL_GIT_COMMIT_REF" in work/*) exit 0 ;; *) exit 1 ;; esac`. It deliberately skips every `work/*` branch; the latest deployment was therefore canceled before build. A separate earlier attempt also hit the account's `api-deployments-free-per-day` limit (more than 100 deployments in 24 hours). A `preview/*` ref is eligible under the ignore rule, but no such branch has been created yet and a fresh build must first be confirmed available.

**Latest recorded CI evidence before this documentation refresh:** GitHub Actions runs #866 (push) and #867 (pull request) on head `17c629d8e5c593daab89d07edd3bc5a7f26680ca` both passed JavaScript syntax checks and the full repository suite: **383/383 (0 failed)** in each run, including all 16 Accounting acceptance tests. This documentation-only commit should receive its own CI result.

**Canonical migration replay and database behavior test:** A separate child branch `bm-permissions-audit-canonical-replay-20261214` was created from the clean Neon Accounting replay branch. Both committed migration bodies were applied without owner substitutions under `SET LOCAL ROLE postgres`; their `current_user = 'postgres'` preflights passed. The trigger function owner is `postgres`, it remains `SECURITY DEFINER` with an empty `search_path`, and direct execution is revoked from `anon` and `authenticated`. The role-description migration updated all four targeted Finance role descriptions and changed no permission grants or assignments. A follow-up source/schema cross-check also removed expense and supplier-bill approvals from the Financial Approver description because those permission keys currently have no corresponding tables, approval RPCs or shipped Accounting source modules in this release baseline; the catalogue keys themselves remain untouched.

**Canonical runtime results: 10/10 passed.** The original creator was denied approve/return/reject; the submitter was denied approve/return/reject; an unauthenticated actor was denied approval; and a distinct reviewer could approve, return and reject. All denied attempts left the budget submitted. The synthetic auth users, church and budgets were removed, and follow-up inspection found zero synthetic test users/budgets remaining. The source migrations were not weakened or edited for this replay. The parent `bm-accounting-final-replay` remains unchanged.

This audit checks the relationship between the financial role catalogue, church-scoped permission evaluation, page/workspace visibility, workflow action guards and the database RPCs that enforce financial transitions.

The source review and Neon replay are not substitutes for browser acceptance. The approved Staging-only rollout has now been completed after a verified logical backup and exact migration-history reconciliation: the parent PR #35 FX reversal fix and both PR #36 migrations were applied individually to BelieversMeet-Staging and verified under their exact source versions. No Production schema, data, Auth setting, feature gate, deployment or resource was changed. PRs #34, #35 and #36 remain draft and unmerged.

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
| Finance Administrator | Accounting setup and controls, chart/funds/departments, periods, settings, journal creation/posting/reversal, budgets, reconciliation preparation/management, FX configuration and valuation management, fiscal-year close authority | Does not have journal-approval or reconciliation-approval permission; does not assign/revoke financial staff roles; expense/bill grants are reserved because those workflows are not shipped in this release |
| Accountant | Journal creation, posting and reversal; account maintenance; fiscal-year preparation; FX valuation management; reports | Does not have journal-approval, reconciliation-approval or FX-valuation-approval permission; bill/expense permissions are reserved because those workflows are not shipped in this release |
| Treasurer | Treasury/reconciliation management, financial oversight, delegated budget approval and FX valuation management | Does not have reconciliation-approval or FX-valuation-approval permission; expense/bill approval keys are reserved because those workflows are not shipped in this release |
| Budget Manager | Create/revise budgets, maintain lines and allocations, monitor budget-versus-actual, submit budgets | Does not have budget-approval permission |
| Financial Approver | Journal, budget, reconciliation, exchange-rate and FX-valuation approval; period reopening under the reasoned/audited controls | Must be independent of the creator/preparer and submitter; expense/bill approval keys are reserved for future workflows |
| Financial Viewer | Read access to permitted accounting settings, ledger structures, journals, budgets, reconciliations, currency/rate and reporting information | No create, manage, submit, approve, post, reverse or period-reopen grant in the current role catalogue |

### Browser visibility and action expectations

These expectations are derived from the canonical disposable role catalogue and the current Accounting module permission checks. They are the role-by-role reference for browser acceptance.

| Role | Expected visible workspaces and actions | Actions that must remain unavailable |
|---|---|---|
| Finance Administrator | Accounting setup/configuration; accounts, funds, currencies and FX mappings; journal create/post/reverse; budget create/manage/submit/approve; reconciliation preparation/management; exchange-rate management; FX valuation read/manage (new runs remain feature-gated); period read/close/reopen; fiscal-year read/prepare/finalize; reports | Journal approval, reconciliation approval, exchange-rate approval, FX-valuation approval and Financial Team assignment/revocation |
| Accountant | Journals read/create/post/reverse; account maintenance; budgets read; periods and fiscal years read; fiscal-year preparation; FX valuation read/manage (new runs remain feature-gated); reports | Journal approval, budget manage/submit/approve, reconciliation manage/approve, rate manage/approve, period close/reopen and fiscal-year finalization |
| Treasurer | Journals read; budgets read/approve; reconciliation read/manage; rates read; FX valuation read/manage (new runs remain feature-gated); periods and fiscal years read; reports | Journal create/approve/post/reverse, reconciliation approval, rate approval/management, FX-valuation approval, period close/reopen and fiscal-year close |
| Budget Manager | Budgets read/manage/submit; department and fund lookups; periods and fiscal years read; reports | Budget approval, journals, reconciliation, exchange-rate and FX-valuation workflows; period close/reopen |
| Financial Approver | Journal read/approve; budget read/approve; reconciliation read/approve; rate read/approve; FX-valuation read/approve; period read/reopen; fiscal-year read; reports | Journal creation/posting, budget editing/submission, reconciliation preparation/management, rate creation/correction, FX-valuation preparation/posting and fiscal-year finalization |
| Financial Viewer | Read-only journals, budgets, reconciliation, rates, FX valuations, periods, fiscal years and reports | All create, edit, submit, approve, post, reverse, manage, close and reopen actions |

Expense and supplier-bill permission keys are deliberately excluded from the expected UI actions above because those workflows are not implemented in the audited release baseline. New FX valuation preparation is also unavailable while the church's native-multicurrency feature gate remains disabled; permitted users may still review or complete existing runs according to their permissions.

### Notable role-catalogue decisions

1. **Church Admin owns financial staff access.** The Finance Administrator's legacy `accounting.roles.manage` grant is removed in the Church Admin management migration and again in the recovered native-workflow permission reconciliation. Role assignment/revocation must remain Church Admin-only.
2. **Finance role descriptions did not fully match the shipped scope; metadata-only corrections are now on this branch.** The forward-only migration `20261214201500_accounting_financial_role_descriptions.sql` updates Finance Administrator, Accountant, Treasurer and Financial Approver. Finance Administrator's description limits it to Accounting configuration and oversight and states that it cannot assign or revoke financial staff roles. Accountant's description no longer claims supplier-bill management; Treasurer's description calls out delegated budget approval only; Financial Approver's description lists the implemented journal, budget, reconciliation, exchange-rate and FX-valuation approvals with maker-checker separation and the existing period-reopen authority. None of the descriptions now implies that expense or supplier-bill workflows are live. The migration changes no permission rows or assignments. A disposable database query confirmed Finance Administrator and Financial Approver both lack `accounting.roles.manage`.
3. **Period-reopening policy approved: Financial Approver retains the permission.** The user confirmed that both Finance Administrator and Financial Approver should hold `accounting.periods.reopen`. The existing permission grants remain unchanged. The database RPC requires a 10–500 character reason, rejects reopening by the user who closed the period, enforces reverse-chronological order, blocks covered fiscal-year close runs, and records an audit event. A regression test now protects the grant for both roles against accidental removal.

## 4. Workflow source review

| Workflow | Source-level safeguards found | Acceptance still required |
|---|---|---|
| Journal create / submit / approve / post | Journal submit is creator-bound; approval requires `accounting.journals.approve` and rejects the creator; posting requires `accounting.journals.post`, a valid balanced journal and independent approval whenever `approval_required` is true | Verify threshold cases, user-visible queues, role-specific buttons, and rejection of direct unauthorized RPC calls |
| Budget prepare / submit / approve | Budget Manager has manage/submit but not approve; Financial Approver has approve. Existing approval code checked the submitter but did not also check the original creator | **Correction added and validated:** database trigger checks both creator and submitter for approve/return/reject transitions; UI now hides and rejects review actions for either person. The committed migration passed canonical replay and all 10 runtime negative/positive cases. |
| Bank / cash reconciliation | V2 approval requires `accounting.reconciliation.approve` and rejects both the preparer and submitter; completion is a separate state transition | Verify maker, submitter and approver combinations, native-currency balances, matching completeness and completion authority |
| Exchange rates | UI and RPC approval require an independent approver; corrected rates preserve revision history | Verify rate creator cannot approve either initial or correction draft and that history remains append-only |
| Period-end FX valuation | RPC approval requires `accounting.fx_valuation.approve` and rejects both preparer and submitter; posting the generated journal requires journal-post permission | Verify gate-off behavior, preparer/submitter/approver combinations, no-adjustment completion, cancellation and reversal |
| Fiscal-year close | Preparation requires the dedicated prepare permission; finalization requires close permission, a different user from the preparer, an audited reason and a posted independently approved closing journal | Verify annual period readiness and all denied/allowed role combinations on a disposable database |
| Monthly period close / reopen | UI distinguishes `accounting.periods.manage` from `accounting.periods.reopen`; both require a reason and go through server RPCs | Browser acceptance must verify role visibility, actor-independence, audit event and reverse-chronological enforcement; Financial Approver retention is approved |

## 5. Findings register

### BM-ACCT-PERM-001 — Budget creator could be bypassed by an alternate submitter

**Severity:** High  
**Status:** Corrective change applied to Staging and structurally verified; canonical `postgres`-owner Neon replay passed 10/10 runtime guard cases. Browser workflow acceptance remains pending until a READY Preview is available.

The previous budget approval function compared the reviewer with `submitted_by` but did not compare the reviewer with `created_by`. The UI made the same submitter-only comparison. A second user with submit permission could therefore submit a budget created by a user who also held approval permission, allowing the original creator to approve or return/reject their own work.

**Correction on this branch:**
- New forward-only migration `20261214191500_accounting_budget_creator_checker_guard.sql` adds a row-level guard for submitted-to-approved/returned/rejected transitions.
- The guard rejects a reviewer who is either the original creator or the submitter, and fails closed when the actor or creator identity is unavailable.
- `js/accounting-budgets.js` now applies the same creator-and-submitter rule when rendering review actions and immediately before invoking the review RPC.
- `tests/accounting-permissions-acceptance.static.test.cjs` adds source-contract checks.

The database trigger is defense in depth; existing budget RPC permission, status and audit checks remain required. This migration was applied to BelieversMeet-Staging on 14 December 2026 after the verified pre-migration backup and ledger reconciliation described in Section 8. It has not been applied to Production.

### BM-ACCT-PERM-002 — Financial role descriptions did not match their grants and management boundaries

**Severity:** Medium  
**Status:** Role-description migration applied to Staging and verified; all six role rows, 139 permission rows and six assignment rows remain present with no grant or assignment changes.

The Finance Administrator description still said it managed financial roles even though the actual role grant had been removed, and the Financial Approver description omitted its expanded approval powers and period-reopen grant. The updated `20261214201500_accounting_financial_role_descriptions.sql` corrects all four targeted descriptions without changing permission rows or assignments. A disposable branch query confirmed that neither Finance Administrator nor Financial Approver has `accounting.roles.manage`.

### BM-ACCT-PERM-003 — Financial Approver period reopening retained by policy

**Severity:** Medium  
**Status:** Resolved by explicit product-owner decision; browser verification remains pending.

The product owner confirmed that Financial Approver retains `accounting.periods.reopen` alongside Finance Administrator. No permission change was required because the current role catalogue already grants it. A static regression assertion now verifies both grants remain present in the native workflow permission migration. Browser acceptance must verify that reopening still requires a 10–500 character reason, creates the expected audit event, rejects the user who originally closed the period, enforces reverse-chronological order and respects fiscal-year close protections.

### BM-ACCT-PERM-004 — Permission state could remain stale in an open session

**Severity:** Medium  
**Status:** Source correction passes CI; Staging migration and browser acceptance remain pending.

Feature modules copy their permission snapshot during initialization, so a role revoked while the page remained open could leave stale controls visible until a reload. Database RPCs continued to reauthorize every financial action, so the stale UI did not itself grant access. The dashboard already rechecks the full permission map when the user presses Refresh and when the browser tab becomes visible again. The new forward-only migration `20261216153000_accounting_financial_role_realtime_refresh.sql` adds a postgres-owned trigger that creates a private `financial_role` notification whenever an assignment is inserted or an active assignment is revoked. The trigger relies on the existing `notifications` Realtime publication and its user-only SELECT RLS policy; it does not publish the financial-role table or grant browser INSERT rights. `js/accounting.js` listens only for the signed-in user's `financial_role` notification and reloads the workspace so every module initializes with the current server-authorized permission map. The migration is review-branch source only and has not been applied to Staging. Browser acceptance must grant and revoke a role from a second session and prove the assignee's open Accounting tab reloads with the new access.

### BM-ACCT-PERM-009 — A financial-role change did not notify the affected member's open Accounting workspace

**Severity:** Medium  
**Status:** Implemented on PR #36 review branch and included in passing CI; Staging rollout and browser acceptance pending.

Live Staging inspection showed that `assign_church_financial_role` and `revoke_church_financial_role` wrote the role-assignment row and audit row but did not create a notification for the target member. The `church_financial_user_roles` table is not in `supabase_realtime`; the `notifications` table is already published and has a user-only SELECT policy. The new `20261216153000_accounting_financial_role_realtime_refresh.sql` migration adds a postgres-owned `SECURITY DEFINER` trigger on role insert and first transition to revoked. It writes a `financial_role` notification only to the affected `user_id`; the preflight requires RLS, the own-user SELECT policy, the Realtime publication and the absence of authenticated INSERT policies. The Accounting page listens for that targeted notification and reloads using the server-derived permission map. No Staging database changes were made. Acceptance must verify grant and revoke notifications with two accounts, immediate open-tab refresh, no cross-user notification visibility, and fail-closed behaviour if the realtime channel disconnects (manual Refresh/tab-return remains the fallback).

### BM-ACCT-PERM-006 — Dashboard did not request all permissions used by Accounting modules

**Severity:** Medium  
**Status:** Corrected on this branch; the new module-to-dashboard permission regression test passed in CI. Browser role-by-role verification remains pending.

The dashboard's `FINANCIAL_PERMISSION_KEYS` list omitted seven keys that the loaded Accounting administration modules directly check: `accounting.periods.reopen`, `accounting.fiscal_year.read`, `accounting.fiscal_year.configure`, `accounting.fiscal_year.prepare`, `accounting.fiscal_year.close`, `accounting.fx_accounts.manage`, and `accounting.approvals.rules.manage`. Since the dashboard only populates `state.permissions` for keys in this list, the affected `can(...)` checks always returned false even when those grants existed in the database. This hid or disabled period reopening, fiscal-year workflows, FX mapping and approval-threshold configuration for authorized roles.

The role catalogue on the disposable Accounting replay confirms that these grants exist for Finance Administrator, Accountant, Financial Approver and other roles according to their responsibilities. The dashboard now requests all seven missing keys. A new regression test scans the Accounting JavaScript modules and fails whenever a literal permission check is absent from the dashboard verification list.

### BM-ACCT-PERM-008 — Approval-rules read permission has no current reader implementation

**Severity:** Low / scope-clarity  
**Status:** Recorded for follow-up; no grant changed.

The role catalogue grants `accounting.approvals.rules.read` to Finance Administrator and Treasurer. In the audited baseline, there is no Accounting module that checks this key, no matching approval-rules table, RPC or RLS policy. The current journal-threshold settings UI is exposed through `accounting.approvals.rules.manage`, which is a different permission. By contrast, `accounting.roles.read` and `accounting.audit.read` do have concrete RLS uses on the financial-role and audit tables.

Do not remove `accounting.approvals.rules.read` as part of this acceptance patch. Either implement a dedicated read-only approval-rules view guarded by this permission, or review the unused grant in a separate role-catalogue policy change.

### BM-ACCT-PERM-007 — Expense and supplier-bill approval grants are not backed by shipped workflows in this baseline

**Severity:** Low / scope-clarity  
**Status:** Role description corrected; catalogue grants retained for a separately implemented feature.

The role catalogue includes `accounting.expenses.approve/create/read/submit` and `accounting.bills.approve/manage/read` across Finance Administrator, Accountant, Treasurer and Financial Approver. The audited Neon replay schema contains no matching expense, bill or payable tables in any schema, no corresponding approval RPCs, and no dedicated Accounting source modules in the review branch. These are reserved/future-facing permission keys rather than usable workflows in this release.

The metadata-only role-description migration now updates Accountant, Treasurer and Financial Approver so none claims bill or expense work that the release cannot perform. Treasurer's current budget-approval responsibility remains explicit. No expense/bill permission rows or role assignments were removed. Before those keys are activated, the platform needs the underlying data model, permission-checked RPCs, independent maker-checker rules, audit events, UI and acceptance tests.

### BM-ACCT-PERM-005 — Browser and live Staging acceptance are still outstanding

**Severity:** Release gate  
**Status:** The approved three-migration Staging rollout and post-deploy database verification are complete. Browser acceptance remains blocked on a genuinely eligible Vercel Preview.

Static checks, migration replay and SQL behavior tests do not prove that a real user sees the correct screens or that responsive navigation, disabled states, queues and denial messages work in the browser. The Vercel ignored-build rule and deployment-rate limit currently prevent a fresh eligible Preview build. The Staging rollout is approved only for the three reviewed migrations, and only after backup and ledger reconciliation; Production is not authorized or in scope.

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
| Role revocation and live refresh | Revoke a user's only grant for a capability while their Accounting tab remains open | The target user receives a private `financial_role` notification; the Accounting workspace reloads with the revoked permission removed; subsequent RPCs are denied |

## 7. Canonical disposable database acceptance completed

The canonical test was run on child branch `bm-permissions-audit-canonical-replay-20261214`, created from the dedicated clean Accounting replay branch `bm-accounting-final-replay` in the separate Neon test project. Both committed migrations were applied with their original `current_user = 'postgres'` preflights and without changing their SQL contents:

- `20261214191500_accounting_budget_creator_checker_guard.sql`
- `20261214201500_accounting_financial_role_descriptions.sql`

The Neon connection is authenticated as `neondb_owner`; that owner has membership permitting `SET LOCAL ROLE postgres`. The replay transaction set the local role to `postgres`, and both strict preflights passed. Inspection confirmed the trigger function is owned by `postgres`, is `SECURITY DEFINER`, has `search_path = ''`, and has no direct execute grant to `anon` or `authenticated`. The review trigger exists once on `public.accounting_budgets`.

**Runtime results: 10/10 passed under the canonical role.** The original creator was denied approve/return/reject; the submitter was denied approve/return/reject; an anonymous actor was denied approval; and an independent reviewer could approve, return and reject. Every denied attempt left the budget in `submitted`. Synthetic auth users, church and budgets were removed in the test block; a follow-up query confirmed zero remaining synthetic users/budgets.

The canonical role catalogue query confirmed: Finance Administrator 45 permissions, Accountant 24, Treasurer 23, Budget Manager 10, Financial Approver 22 and Financial Viewer 15. Finance Administrator and Financial Approver retain `accounting.periods.reopen`; neither has `accounting.roles.manage`. The other four standard roles have neither grant. The period-reopen grant is an approved policy decision, now protected by a six-role grant-matrix regression test. The corrected role descriptions were verified, and the migration made no permission-row or user-assignment changes.

## 8. Staging rollout verification — 14 December 2026

### Verified pre-migration logical backup

The backup was created locally using PostgreSQL 17.12 `pg_dump` through the Supabase Session Pooler and validated with `pg_restore --list`.

- Project: `BelieversMeet-Staging` (`namosoubpvwbspuczzqj`).
- Archive: `BelieversMeet-Staging-pre-accounting-rollout-20261214-205812.dump`.
- Size: 2,581,852 bytes.
- Archive entries: 2,699.
- SHA-256: `51EB4BE355321B32BBA963373049566D5CB97412CE3E4474E49D5129A4394D4E`.
- Exported schemas: `public`, `private`, `private_storage`, and `supabase_migrations`.
- Limitation: Supabase-managed Auth/Storage schemas and uploaded Storage object contents are not included. These three migrations did not modify those objects.

### Migration-history reconciliation

The existing audit-actions migration row was recorded under version `20261214082803`, although its source migration version is `20261214113000`. Before changing the ledger, the live `accounting_audit_log_action_chk` definition was compared against the source file: **71 source actions, 71 live actions, exact ordered match**. Its DDL was not rerun. The existing row's version was corrected to `20261214113000`.

### Applied migrations — Staging only

The product owner approved these three migrations after backup and history reconciliation. They were applied individually in source timestamp order:

1. `20261214170000_accounting_fx_valuation_reversal_snapshot_fix`
2. `20261214191500_accounting_budget_creator_checker_guard`
3. `20261214201500_accounting_financial_role_descriptions`

Supabase generated its own migration timestamps for each call. Each row was then reconciled to its exact Git source version after confirming no collision. Final inspection confirms the four related migration versions (including the corrected audit-actions row) are each present exactly once:
- `20261214113000`
- `20261214170000`
- `20261214191500`
- `20261214201500`

### Post-rollout database verification

- **FX reversal:** `accounting_journal_lines_account_native_amount_chk` now permits a zero-native `reversal_snapshot` only when `reversal_of_line_id IS NOT NULL`. The existing FX compatibility trigger remains present.
- **Budget maker-checker:** The new `BEFORE UPDATE OF status` trigger exists on `public.accounting_budgets` for submitted-to-approved/returned/rejected transitions. Its function is owned by `postgres`, is `SECURITY DEFINER` with `search_path = ''`, and direct EXECUTE is revoked from `PUBLIC`, `anon`, `authenticated` and `service_role`.
- **Role descriptions:** Finance Administrator, Accountant, Treasurer and Financial Approver descriptions now match the current released workflows and role boundaries.
- **Unchanged data/catalogue counts:** 6 role rows, 139 role-permission rows, 6 financial-role assignment rows, 3 budgets and 20 journal lines.
- **Runtime evidence:** The canonical disposable Neon replay passed 10/10 maker-checker behavior cases. On Staging, this rollout was verified by catalog/function/trigger/constraint/ledger inspection; no synthetic financial rows or users were created.

### Post-rollout Supabase Advisor notes

The project-wide security scan still reports warning groups requiring separate review: 6 anonymously executable SECURITY DEFINER functions, 254 authenticated-executable SECURITY DEFINER functions, leaked-password protection disabled, and 51 RLS-enabled tables without policies. Direct privilege checks confirm the new budget guard helper is not executable by `anon`, `authenticated` or `service_role`, and the helper did not appear in the exposed SECURITY DEFINER findings. These broader findings were not changed by this three-migration rollout.

The post-rollout performance scan also reports broader project-level indexing/policy notices. They are outside the scope of these three migrations and should be triaged separately rather than folded into this narrow rollout.

## 9. Current branch changes

- `js/accounting-budgets.js`: creator and submitter checks added to budget review action visibility and handlers.
- `js/accounting.js`: all seven module-referenced permission keys load into the dashboard permission map; Refresh and tab-return events revalidate permissions, and a targeted `financial_role` Realtime notification reloads the workspace after a grant or revocation.
- `supabase/migrations/20261214191500_accounting_budget_creator_checker_guard.sql`: forward-only database guard for budget review transitions.
- `supabase/migrations/20261214201500_accounting_financial_role_descriptions.sql`: metadata-only corrections for the four Finance role descriptions.
- `tests/accounting-permissions-acceptance.static.test.cjs`: 17 source-contract and syntax tests covering permission boundaries, the complete six-role grant matrix, dashboard and administration-module permission-list completeness, permission revalidation and Realtime role-change propagation, maker-checker workflows, role-description consistency and period-reopen reason/audit protections.
- `supabase/migrations/20261216153000_accounting_financial_role_realtime_refresh.sql`: forward-only, postgres-owned notification trigger for financial-role grants and revocations; not applied to Staging.
- `docs/accounting-permissions-acceptance-audit-20261214.md`: this audit register and acceptance plan.

## 10. Latest read-only Staging verification — 16 December 2026

This check was performed against BelieversMeet-Staging project `namosoubpvwbspuczzqj` using read-only catalog, policy, privilege and aggregate queries. No synthetic users, role assignments, accounting records or workflow transitions were created.

### Migration and role catalogue

The Staging migration ledger contains each of the three approved Accounting rollout versions:
- `20261214170000_accounting_fx_valuation_reversal_snapshot_fix`
- `20261214191500_accounting_budget_creator_checker_guard`
- `20261214201500_accounting_financial_role_descriptions`

Live catalogue results match the six-role baseline and counts:
- Finance Administrator: 45 permissions
- Accountant: 24
- Treasurer: 23
- Budget Manager: 10
- Financial Approver: 22
- Financial Viewer: 15

Only Finance Administrator and Financial Approver have `accounting.periods.reopen`. Neither has `accounting.roles.manage`. Finance Administrator, Treasurer and Financial Approver have delegated budget approval; Budget Manager does not. Accountant and Financial Viewer do not have any current assignment in Staging.

### Assignment coverage and acceptance limitation

Staging currently has six financial-role assignment rows: five active and one revoked. The active rows comprise two Finance Administrator assignments across two churches, one Treasurer, one Budget Manager and one Financial Approver. One additional Financial Approver assignment is revoked. This is not sufficient live account coverage for a six-role browser test: Accountant and Financial Viewer have no assigned test user, and the available active assignments do not prove the full role-union, revocation-refresh or cross-church UI scenarios.

The six-role role catalogue is therefore verified in the database, but the role-by-role browser matrix remains a release gate. Do not reuse real financial users or create synthetic Staging identities as a substitute for the approved disposable test setup.

### RLS and direct table privileges

All ten inspected role and Accounting tables have RLS enabled and one authenticated SELECT policy each:
- `church_financial_roles`, `church_financial_role_permissions`, `church_financial_user_roles`, `church_financial_role_audit`
- `accounting_budgets`, `accounting_journals`, `accounting_periods`, `accounting_reconciliations`, `accounting_exchange_rates`, `accounting_fx_valuation_runs`

The SELECT policies use the church-scoped financial permission helper where appropriate. Role assignments are readable only by the user themself, an authorized same-church Church Admin manager, or a user with the explicit role-read permission. Role audit history is readable only by the authorized role manager or a user with `accounting.audit.read`. The role and permission catalogues expose only active roles and the authenticated read catalogue.

For all ten tables, the `authenticated` database role has SELECT but no direct INSERT, UPDATE or DELETE privilege. The `anon` role has no SELECT or write privilege. Financial changes therefore use the permission-checked RPCs rather than direct browser table writes.

### Live RPC and budget guard checks

- `has_church_financial_permission` is owned by `postgres`, is `SECURITY DEFINER` with an empty search path, and requires the current `auth.uid()` profile to be active, unblocked, in the same church as the requested context, with an approved church and an active, non-revoked role assignment granting the requested permission. No platform Super Admin bypass is present.
- `can_manage_church_financial_roles` is restricted to the active, unblocked Church Admin of the same approved church. The roster, assignment and revocation RPCs are `SECURITY DEFINER`, have an empty search path and are executable by `authenticated`, not `anon` or `service_role`.
- Assignment and revocation require a 10–500 character reason and write an audit entry. The bootstrap path is restricted to the first Finance Administrator assignment for that church; the revocation path prevents removing the last active Finance Administrator.
- The budget review guard trigger exists once on `public.accounting_budgets`. Its function is owned by `postgres`, uses `SECURITY DEFINER` and an empty search path, and has no direct execute grant to `anon`, `authenticated` or `service_role`. The trigger blocks the original creator and the submitter from approving, returning or rejecting a submitted budget.
- User-facing budget, journal, reconciliation and period RPCs are authenticated-only; internal assertion/transition helpers are not directly executable by authenticated clients. The inspected functions use an empty search path.

### Workflow control verification

Read-only inspection of live function definitions confirms:
- Budget approval requires `accounting.budgets.approve`, a submitted budget and a different submitter; the database trigger adds the original-creator check for approval, return and rejection.
- Journal approval requires the independent journal-approval permission and rejects the journal creator. Posting is separately permissioned and enforces required approval plus balanced journal/line totals.
- V2 reconciliation approval requires `accounting.reconciliation.approve` and rejects both the preparer and submitter. Completion is a separate post-approval transition.
- Period closing uses `accounting.periods.manage`; reopening uses `accounting.periods.reopen`, requires a 10–500 character reason, rejects the user who closed the period, enforces reverse chronological reopening, protects prepared/closed fiscal-year close runs and records the audit event.

These are live database structure and function-definition checks, not impersonated role execution or browser acceptance.

### Current CI and Preview state

- Current PR #36 head: `f7f6ea4af5bd6b1122fb396e023083055cf5d041`; base remains PR #35's `work/accounting-multicurrency-source-recovery-20261214`.
- GitHub Actions run #1015 completed successfully on this exact head: **384 tests passed, 0 failed**. The Accounting acceptance suite now contains 17 tests, including the new financial-role notification and immediate workspace-refresh contract.
- The matching Vercel deployment for the `work/*` branch is `CANCELED` because the project Ignored Build Step deliberately skips `work/*`. It is not a READY Preview. No browser role test can be honestly marked complete from this deployment.
- PR #36 remains open, draft and unmerged. No Production change was made.

### Remaining release gates

The next Accounting acceptance step is a genuine `preview/*` build of this source stack when Vercel permits it, followed by six-role desktop/mobile browser verification with approved disposable accounts. The matrix must cover Finance Team assignment and revocation by Church Admin only, same-church scope, two-church isolation, role union, approval queues and maker-checker, period close/reopen, and stale-session permission refresh. Keep the broader project-wide Supabase Advisor findings as a separately tracked security-review workstream; do not weaken the current role guard or widen table privileges to bypass the missing browser test.
