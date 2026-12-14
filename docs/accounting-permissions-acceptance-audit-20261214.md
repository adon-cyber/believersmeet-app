# BelieversMeet Accounting Permissions & Workflow Acceptance Audit

**Audit date:** 14 December 2026  
**Review branch:** `work/accounting-permissions-acceptance-audit-20261214`  
**Reviewed baseline:** Accounting recovery branch at `0f052e9a6fa1ff7f60c9292d38ad644bb50e8fe1` (PR #35 draft)  
**Status:** Source audit, canonical Neon replay, read-only Staging inspection, targeted rollback preparation and current-head CI are complete: 383/383 repository tests passed, including 16 Accounting acceptance tests. Full Staging backup, database rollout and browser Preview acceptance remain open.

## 1. Scope and safety

The linked Vercel project is on the Hobby plan. The current project-level Ignored Build Step was confirmed in the deployment log: `case "$VERCEL_GIT_COMMIT_REF" in work/*) exit 0 ;; *) exit 1 ;; esac`. It deliberately skips every `work/*` branch; the latest deployment was therefore canceled before build. A separate earlier attempt also hit the account's `api-deployments-free-per-day` limit (more than 100 deployments in 24 hours). A `preview/*` ref is eligible under the ignore rule, but no such branch has been created yet and a fresh build must first be confirmed available.

**Latest CI evidence:** GitHub Actions runs #862 (push) and #863 (pull request) on head `b36350f5b4e95ef2d2f1840044f481d894486079` both passed JavaScript syntax checks and the full repository suite: **383/383 (0 failed)** in each run, including all 16 Accounting acceptance tests.

**Canonical migration replay and database behavior test:** A separate child branch `bm-permissions-audit-canonical-replay-20261214` was created from the clean Neon Accounting replay branch. Both committed migration bodies were applied without owner substitutions under `SET LOCAL ROLE postgres`; their `current_user = 'postgres'` preflights passed. The trigger function owner is `postgres`, it remains `SECURITY DEFINER` with an empty `search_path`, and direct execution is revoked from `anon` and `authenticated`. The role-description migration updated all four targeted Finance role descriptions and changed no permission grants or assignments. A follow-up source/schema cross-check also removed expense and supplier-bill approvals from the Financial Approver description because those permission keys currently have no corresponding tables, approval RPCs or shipped Accounting source modules in this release baseline; the catalogue keys themselves remain untouched.

**Canonical runtime results: 10/10 passed.** The original creator was denied approve/return/reject; the submitter was denied approve/return/reject; an unauthenticated actor was denied approval; and a distinct reviewer could approve, return and reject. All denied attempts left the budget submitted. The synthetic auth users, church and budgets were removed, and follow-up inspection found zero synthetic test users/budgets remaining. The source migrations were not weakened or edited for this replay. The parent `bm-accounting-final-replay` remains unchanged.

This audit checks the relationship between the financial role catalogue, church-scoped permission evaluation, page/workspace visibility, workflow action guards and the database RPCs that enforce financial transitions.

The source review and Neon replay are not evidence that the latest code has been accepted in a browser or applied to Supabase Staging. The two PR #36 migration files were applied only to a disposable Neon child; the parent PR #35 FX reversal fix was separately replayed and validated on a disposable Neon child. No migration was applied to Supabase Staging or Production. No Staging or Production data, Auth settings, financial records, feature gates, deployment, merge or Production resource was changed. Any Staging rollout still requires a verified off-platform backup, exact migration application/registration and post-deploy verification.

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
**Status:** Corrective change added; canonical `postgres`-owner replay and 10/10 runtime guard cases passed on the isolated Neon child; browser workflow acceptance remains pending.

The previous budget approval function compared the reviewer with `submitted_by` but did not compare the reviewer with `created_by`. The UI made the same submitter-only comparison. A second user with submit permission could therefore submit a budget created by a user who also held approval permission, allowing the original creator to approve or return/reject their own work.

**Correction on this branch:**
- New forward-only migration `20261214191500_accounting_budget_creator_checker_guard.sql` adds a row-level guard for submitted-to-approved/returned/rejected transitions.
- The guard rejects a reviewer who is either the original creator or the submitter, and fails closed when the actor or creator identity is unavailable.
- `js/accounting-budgets.js` now applies the same creator-and-submitter rule when rendering review actions and immediately before invoking the review RPC.
- `tests/accounting-permissions-acceptance.static.test.cjs` adds source-contract checks.

The database trigger is defense in depth; existing budget RPC permission, status and audit checks remain required. This migration has not been applied to Staging or Production.

### BM-ACCT-PERM-002 — Financial role descriptions did not match their grants and management boundaries

**Severity:** Medium  
**Status:** Both metadata updates passed the canonical `postgres`-owner preflight on the isolated Neon child; permission grants and assignments remain unchanged.

The Finance Administrator description still said it managed financial roles even though the actual role grant had been removed, and the Financial Approver description omitted its expanded approval powers and period-reopen grant. The updated `20261214201500_accounting_financial_role_descriptions.sql` corrects all four targeted descriptions without changing permission rows or assignments. A disposable branch query confirmed that neither Finance Administrator nor Financial Approver has `accounting.roles.manage`.

### BM-ACCT-PERM-003 — Financial Approver period reopening retained by policy

**Severity:** Medium  
**Status:** Resolved by explicit product-owner decision; browser verification remains pending.

The product owner confirmed that Financial Approver retains `accounting.periods.reopen` alongside Finance Administrator. No permission change was required because the current role catalogue already grants it. A static regression assertion now verifies both grants remain present in the native workflow permission migration. Browser acceptance must verify that reopening still requires a 10–500 character reason, creates the expected audit event, rejects the user who originally closed the period, enforces reverse-chronological order and respects fiscal-year close protections.

### BM-ACCT-PERM-004 — Permission state could remain stale in an open session

**Severity:** Medium  
**Status:** Corrected on this branch; browser revocation test still pending.

Feature modules copy their permission snapshot during initialization, so a role revoked while the page remained open could leave stale controls visible until a reload. Database RPCs continued to reauthorize every financial action, so the stale UI did not itself grant access. The dashboard now rechecks the full permission map when the user presses Refresh and when the browser tab becomes visible again. If any permission changed, it reloads the page so every module initializes with the new server-authorized map. If verification fails, the dashboard hides its content and fails closed. Browser acceptance must still revoke a role in a second session and prove the stale controls disappear on tab return or Refresh.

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
**Status:** The product owner has approved the Staging-only rollout, conditional on a verified off-platform backup and exact migration-history reconciliation. Browser acceptance remains blocked on a genuinely eligible Vercel Preview.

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
| Role revocation | Revoke a user's only grant for a capability while they have an open browser session | Subsequent RPC is denied; after permission refresh/reload the associated screen/actions disappear |

## 7. Canonical disposable database acceptance completed

The canonical test was run on child branch `bm-permissions-audit-canonical-replay-20261214`, created from the dedicated clean Accounting replay branch `bm-accounting-final-replay` in the separate Neon test project. Both committed migrations were applied with their original `current_user = 'postgres'` preflights and without changing their SQL contents:

- `20261214191500_accounting_budget_creator_checker_guard.sql`
- `20261214201500_accounting_financial_role_descriptions.sql`

The Neon connection is authenticated as `neondb_owner`; that owner has membership permitting `SET LOCAL ROLE postgres`. The replay transaction set the local role to `postgres`, and both strict preflights passed. Inspection confirmed the trigger function is owned by `postgres`, is `SECURITY DEFINER`, has `search_path = ''`, and has no direct execute grant to `anon` or `authenticated`. The review trigger exists once on `public.accounting_budgets`.

**Runtime results: 10/10 passed under the canonical role.** The original creator was denied approve/return/reject; the submitter was denied approve/return/reject; an anonymous actor was denied approval; and an independent reviewer could approve, return and reject. Every denied attempt left the budget in `submitted`. Synthetic auth users, church and budgets were removed in the test block; a follow-up query confirmed zero remaining synthetic users/budgets.

The canonical role catalogue query confirmed: Finance Administrator 45 permissions, Accountant 24, Treasurer 23, Budget Manager 10, Financial Approver 22 and Financial Viewer 15. Finance Administrator and Financial Approver retain `accounting.periods.reopen`; neither has `accounting.roles.manage`. The other four standard roles have neither grant. The period-reopen grant is an approved policy decision, now protected by a six-role grant-matrix regression test. The corrected role descriptions were verified, and the migration made no permission-row or user-assignment changes.

## 8. Required evidence before Staging rollout

### Read-only Staging verification — 14 December 2026

The connected `BelieversMeet-Staging` project is currently active and healthy. Read-only inspection found 141 tables across `public` and `private`, 93 recorded migration entries, and all expected core Accounting tables. RLS is enabled on every inspected public Accounting table. User-facing operational tables have church-scoped permission policies; the Security Advisor reports no direct policy for two internal-only tables (`accounting_currency_catalog_imports` and `accounting_fx_account_fund_positions`). The Accounting frontend modules do not query either table directly, so they remain backend/internal tables rather than user-facing read surfaces.

The live Staging role catalogue matches the isolated Neon role totals: Finance Administrator 45, Accountant 24, Treasurer 23, Budget Manager 10, Financial Approver 22 and Financial Viewer 15; 139 role-permission rows across six roles. It currently has five active and one revoked financial-role assignments. No submitted budgets or closed periods are present, so browser workflow cases must use clearly disposable test data rather than actual church finance activity.

**Critical live gap confirmed:** Staging's `accounting_approve_budget` RPC checks that the reviewer is not the submitter, but it does not check the original `created_by`. The new `accounting_guard_budget_review_separation()` function and its `BEFORE UPDATE OF status` trigger are absent from Staging. The branch's UI guard cannot replace this database-level protection. The budget guard migration must be separately approved and applied to Staging before accepting the maker-checker correction as live.

**Role descriptions are also stale in Staging.** Accountant still describes supplier-bill management, and Financial Approver still describes expense and supplier-bill approvals as active responsibilities. The metadata-only `20261214201500_accounting_financial_role_descriptions.sql` has passed canonical Neon replay but has not been applied to Staging.

**The stacked FX reversal correction is also pending.** Staging has the expected `accounting_journal_lines_10_native_compat_trg` and its function already validates a zero-native `reversal_snapshot` against an original `fx_revaluation` line, but its `accounting_journal_lines_account_native_amount_chk` constraint still permits zero native movement only for `fx_revaluation`, not for `reversal_snapshot`. The parent source-recovery migration `20261214170000_accounting_fx_valuation_reversal_snapshot_fix.sql` is therefore needed before accepting FX valuation reversal behavior on Staging. Its preflight prerequisites (constraint and compatibility trigger) are present, but no migration was run during this inspection.

**Migration-history reconciliation is required before any Staging apply.** Staging records 93 migrations. Some local migration filenames are not recorded under the same version/name even though corresponding objects already exist (for example, the Church Admin financial-role management predicate and related RPCs exist although the local migration filename is absent from the recorded list). The native-multicurrency audit-actions migration is recorded under version `20261214082803`, but its row name is `20261214113000_accounting_native_multicurrency_audit_actions`. A direct comparison confirmed the live `accounting_audit_log_action_chk` contains the exact 71-action list from that migration, in the same order. After the full backup, correct that record's version to `20261214113000` without re-running its DDL. The three new target versions remain absent. Do not replay missing recovery migration files blindly; reconcile the live catalog with the Staging migration ledger and reviewed migration sources first.

The existing `accounting_reopen_period` RPC was verified in Staging with its 10–500 character reason check, actor/closer separation, reverse-chronological constraint, prepared/closed fiscal-year-close protections and audit event including the reason. Its two authorised role grants are present. No data, migration, role assignment, function, policy or deployment was changed by this inspection.

The Supabase Security Advisor reports authenticated-executable `SECURITY DEFINER` RPCs in this application, which is the current server-side workflow pattern. No Accounting `SECURITY DEFINER` function was reported as anonymously executable. The inspected budget and period workflow RPCs run as `postgres` with an empty `search_path`, derive the caller through `auth.uid()` and call the church-scoped permission assertion; the budget creator/submitter distinction remains the specific Staging gap described above.

**Backup constraint:** the connected Supabase organization is on the Free plan. Supabase's current guidance does not provide automatic daily database backups for Free projects and recommends a manual logical export. The connected Supabase tools do not expose a backup/export operation or the Staging database password, so a full off-platform backup has not yet been created. A PowerShell helper is available as `backup-believersmeet-staging.ps1` for a native PostgreSQL 17 logical export of the application schemas and migration ledger. A targeted rollback script, `supabase/recovery/staging-accounting-acceptance-targeted-rollback-20261214.sql`, is also committed. It restores the captured pre-change FX CHECK constraint, removes only the budget guard trigger/function, restores the four captured role descriptions, and removes the three corresponding migration-ledger rows so a later controlled re-apply is possible. The rollback script is an object-level rollback aid, **not** a substitute for the logical backup.

- GitHub Actions runs #846 (push) and #847 (pull request) passed JavaScript syntax and the full repository test suite: 383/383 each, including all 16 Accounting acceptance tests.
- Canonical disposable PostgreSQL replay passed both committed migration preflights under `current_user = 'postgres'`.
- Runtime negative cases denied creator and submitter approve/return/reject actions and preserved `submitted` status; anonymous approval was also denied.
- Runtime positive cases confirmed an independent reviewer can approve, return and reject.
- Browser evidence still needs to cover each role on desktop and mobile, including disabled/hidden actions, approval queues, no-access states and role revocation; Vercel eligible Preview remains blocked by the build-rate limit and ignored branch rule.
- Church isolation still needs verification with at least two disposable approved churches.
- Apply the parent FX reversal snapshot constraint fix, budget creator/submitter trigger guard and metadata-only role-description migration to Staging only after explicit rollout approval and migration-ledger reconciliation.
- Financial Approver period reopening is approved alongside Finance Administrator; the role grant is unchanged and has a regression assertion. Browser verification remains open.
- Create and verify the native PostgreSQL logical dump before any Staging DDL. The PowerShell helper exports `public`, `private`, `private_storage` and `supabase_migrations`; it does not export Supabase-managed Auth/Storage schemas or Storage file objects, which are outside these three migrations.
- Reconcile the exact migration versions after applying only the three selected migrations; do not bulk-push the local migration directory.
- Complete the Staging rollout, post-deploy checks and browser acceptance before marking this workstream closed.

## 9. Current branch changes

- `js/accounting-budgets.js`: creator and submitter checks added to budget review action visibility and handlers.
- `js/accounting.js`: all seven module-referenced permission keys now load into the dashboard permission map; Refresh and tab-return events revalidate permissions and reload every feature module when a grant changes.
- `supabase/migrations/20261214191500_accounting_budget_creator_checker_guard.sql`: forward-only database guard for budget review transitions.
- `supabase/migrations/20261214201500_accounting_financial_role_descriptions.sql`: metadata-only corrections for the four Finance role descriptions.
- `tests/accounting-permissions-acceptance.static.test.cjs`: 16 source-contract and syntax tests covering permission boundaries, the complete six-role grant matrix, dashboard and administration-module permission-list completeness, permission revalidation after role changes, maker-checker workflows, role-description consistency and period-reopen reason/audit protections.
- `docs/accounting-permissions-acceptance-audit-20261214.md`: this audit register and acceptance plan.
