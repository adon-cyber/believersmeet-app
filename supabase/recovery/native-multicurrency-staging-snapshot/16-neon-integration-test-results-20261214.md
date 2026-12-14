# Native Multicurrency Recovery – Neon Integration Test Results

**Date:** 14 December 2026  
**Environment:** `BelieversMeet-Multicurrency-Recovery-20261214`  
**Project ID:** `sparkling-snow-97175072`  
**Branch:** `bm-multicurrency-clean-recovery` (`br-solitary-frog-bdxigs21`)  
**Supabase Staging/Production:** read-only; no writes were performed.

## 1. Staging catalogue comparison

### Accounting tables

A sorted catalogue comparison was run across all `accounting_%` tables in Staging and the recovery database. It compared:

- table existence;
- column ordinal, type, precision/scale, nullability and defaults;
- constraints and validation status;
- indexes;
- triggers and trigger definitions;
- RLS enabled and forced flags;
- policy names, roles, commands, USING and WITH CHECK expressions;
- anon/authenticated/service_role table privileges.

**Result: 34/34 Accounting tables matched**, with no missing tables, extra tables or differences in the compared catalogue/security fields.

### Accounting functions

A paged signature/body/ACL comparison covered the **123** `accounting_%` functions in Staging. It compared normalized PL/pgSQL bodies, owner, SECURITY DEFINER, function settings/search_path, and EXECUTE rights for anon, authenticated and service_role.

- No function signatures missing from the recovery database.
- No extra `accounting_%` function signatures.
- No owner, SECURITY DEFINER, settings or EXECUTE grant differences.
- One body difference is intentional: `accounting_guard_account_currency()`, which is the narrow candidate fix described in section 2.

The tracked feature-gate functions and ISO currency minor-unit helper match their tracked migration sources. The audit-action allow-list matches the 71 live Staging values.

### Financial role/permission catalogue

A per-role hash comparison of the live `church_financial_role_permissions` rows now matches Staging exactly:

- 139 role/permission grants in Staging.
- Same count and permission keys/descriptions in the recovery project.
- All role-specific hashes match.

The recovery source reference `15h-role-permission-catalogue-delta-reference.sql` records the missing role grants and the one recovery-only row removed during reconciliation.

## 2. Fresh Accounting setup bootstrap issue found and corrected in recovery only

A synthetic church initialization initially failed because the live `accounting_guard_account_currency()` requires `accounting_settings.setup_completed_at` to be non-null, while `initialize_church_accounting()` sets that timestamp only after creating the starter chart of system accounts.

The candidate fix in `15g-accounting-initialization-system-account-bootstrap-fix-candidate.sql`:

1. uses a transaction-local setting `app.accounting_setup_in_progress`;
2. sets it only inside the secure initializer before starter chart creation;
3. allows the guard's pre-completion exception only for `is_system_account = true`;
4. retains the existing denomination, account-type and monetary-account validations;
5. turns the flag off immediately after the starter chart loop.

**Recovery-only test passed:** the synthetic church initialized, received 34 starter accounts and 12 accounting periods, and its Finance Administrator assignment completed. This candidate has not been applied to Staging or Production. It needs a focused security/regression test and a separate executable migration review.

## 3. Legacy data backfill test

A synthetic pre-multicurrency dataset was created in the recovery project:

- 74? no; the fixture was one synthetic church with a 34-account starter chart.
- Two balanced posted UGX journals and four journal lines were used to exercise functional and reversal behavior.
- New native snapshot columns were temporarily nulled with test triggers disabled, simulating the legacy state; a candidate backfill populated the columns; triggers were re-enabled; and eight required columns were set NOT NULL.

**Result:**
- 4/4 lines assigned UGX account currency.
- 4/4 native debit/credit amounts equal the legacy debit/credit amounts.
- 2 ordinary lines have `functional_identity` / `identity` / rate 1.
- 2 reversal lines have `reversal_snapshot` / `reversal_snapshot` / rate 1 and retain original-line links.
- 4/4 rate effective dates match the journal date in this identity-only fixture.
- No transaction currency or FX position data was invented.

## 4. Functional-currency journal lifecycle

A synthetic UGX150,000 journal was:

1. created by the Finance Administrator;
2. submitted by the preparer;
3. independently approved by a different Financial Approver;
4. posted successfully.

An exact reversal journal was then created, approved by the separate approver and posted. Its lines retained the original line identities and reversal snapshot basis.

## 5. Native foreign-currency workflow

Synthetic test configuration:

- Functional currency: UGX.
- Enabled foreign currency: USD.
- Two synthetic USD monetary bank accounts.
- One fund with all four realized/unrealized FX gain/loss mappings.
- Approved USD/UGX spot rate: 3,700 effective 14 December 2026.
- Approved USD/UGX historical spot rate: 3,600 effective 13 December 2026.
- Approved USD/UGX closing rate: 3,800 effective 31 December 2026.
- Synthetic church feature gate enabled only in this Neon recovery database.

### Foreign-currency inflow and posting

A USD100 receipt posted at 3,700:

- Native asset balance: USD100.
- Functional carrying value: UGX370,000.
- Journal total debits and credits: UGX370,000 each.
- Native account currency, native amounts, approved rate reference, transaction currency and position snapshots populated by the server.

### Period-end valuation

A 31 December 2026 valuation was prepared, calculated, submitted by its preparer and approved by a separate Financial Approver.

- Native balance: USD100.
- Existing carrying value: UGX370,000.
- Closing rate: 3,800.
- Target functional amount: UGX380,000.
- Unrealized gain: UGX10,000.
- Generated FX valuation journal: balanced UGX10,000.
- Posting succeeded; valuation run and journal both moved to posted.
- Position after posting: USD100 / UGX380,000; position version 2.

### Moving-average foreign outflow

On a second synthetic USD bank account:

- Initial inflow: USD100 at 3,600, carrying UGX360,000.
- Outflow: USD20 at the 3,700 current spot rate.
- Moving-average carrying amount removed: UGX72,000.
- Expense at spot equivalent: UGX74,000.
- Realized FX gain generated: UGX2,000.
- Journal balanced at UGX74,000.
- Submission, independent approval and posting succeeded.

### Exact foreign-currency reversal

The USD20 outflow was reversed through `accounting_reverse_journal()`.

- Reversal retained the original native/rate snapshots and source line references.
- Separate approval and posting succeeded.
- Position restored to USD100 / UGX360,000; position version 3.
- The reversal did not recalculate historical value using a new spot rate.

## 6. Readiness and protective controls

After setup, readiness reported:

- enabled = true;
- can_enable = true;
- 1 active fund;
- 2 foreign monetary accounts;
- 1 valid FX fund mapping;
- 2 non-zero USD positions;
- no missing closing rates or mappings;
- no unsettled FX valuation.

A negative test attempted to disable the feature gate while those foreign balances remained. The database correctly rejected the change with:
`Native multicurrency cannot be disabled while foreign-currency balances or unfinished valuations remain.`
The gate remained enabled in the synthetic Neon church.

The exchange-rate create/independent-approval path was exercised.

**Self-approval negative RPC test — passed separately:** in a new disposable Neon branch (`bm-rate-self-approval-negative-test-20261214`), one synthetic user was assigned both `accounting.exchange_rates.manage` and `accounting.exchange_rates.approve`. That same user created a draft USD/UGX exchange rate and called the actual `accounting_approve_exchange_rate(uuid)` RPC. The RPC rejected it with the expected `The creator cannot approve their own exchange rate.` error, and the rate remained `draft` with no approval actor/time. This test used synthetic users/church/rate rows only; no permission bypass, Staging data or Production data was used.

## 7. Trial balance

The synthetic church's 2026 trial balance returned:

- Period debits: UGX1,188,000.
- Period credits: UGX1,188,000.
- Closing debits: UGX740,000.
- Closing credits: UGX740,000.
- `is_balanced = true`.

## 8. Remaining release work

The recovery database is now a tested reference environment, but this is not yet a release-ready executable migration package.

Still required:

1. Convert the reference snapshots into a small, ordered set of executable migrations, including the 11 additional Accounting tables, their workflows, multicurrency tables, ledger extensions, data backfills, permissions and journal overrides.
2. Reapply those candidate migrations to a fresh empty replay database/project to prove the package is self-contained. The current recovery database was built incrementally from tracked migrations, recovered reference objects and test scaffolding; it is not yet proof of a single-file migration replay.
3. Add focused automated SQL tests for the bootstrap fix, legacy reversal backfill, rate self-approval rejection, FX position concurrency and all valuation terminal states.
4. Run all repository static tests and JavaScript syntax checks using LF-normalized checkout.
5. Trigger GitHub Actions on the final candidate PR and re-verify Preview; the existing PR #35 head previously had no Actions run and Vercel reported build-rate-limit.
6. Keep PR #35 draft until these gates pass, then prepare a separately reviewed Staging deployment. Production requires its own approval.

## 9. Environment protection

- All DDL/DML, synthetic accounts, journals, rates, positions, valuations and feature-gate changes described in this report occurred only in the dedicated Neon recovery project.
- Existing Neon compile-project branches were not changed.
- Supabase Staging received read-only SELECT/catalogue queries only.
- Supabase Production was not accessed or changed.
- No merge or deployment was performed.

## 10. Final executable recovery and clean replay update

The reference catalogue has now been converted into ordered executable migrations and replayed from an empty Neon PostgreSQL 17 project. The fresh replay matches the Staging-matched reference exactly: 34 tables, 494 columns, 421 constraints, 152 indexes, 45 triggers, 34 RLS metadata rows, 32 policies, 123 Accounting function signatures/body/ACL hashes and 139 role-permission grants. Details are in `docs/accounting-native-multicurrency-clean-replay-results-20261214.md`.

The repository static workflow also passed on the final recovery head: tracked JavaScript syntax check and all 360 `tests/*.test.cjs` passed. The remaining focused runtime tests are concurrent-session FX position locking and the full set of valuation terminal paths (no-adjustment, cancel and reversal). Preview acceptance remains pending because the Vercel project deliberately skips branches matching `work/*`; its latest GitHub Vercel status also reports the build-rate limit.


## 11. Focused negative and terminal-path regressions — 14 December 2026

All additional runtime tests below used dedicated disposable child branches in Neon project `steep-river-41729874`. They did not write to Supabase Staging or Production.

### Exchange-rate revision history

- A synthetic draft USD/UGX rate was amended by its creator before approval; the edit audit event was written.
- A separate Financial Approver approved the rate.
- The creator appended a correction as revision 2; revision 1 remained unchanged and approved.
- A second correction attempt from the old parent was rejected with the expected unique-revision conflict.
- The separate approver approved revision 2. Both revisions retained correct `supersedes_rate_id`, `revision_no`, approval actor and five audit events.

### Valuation terminal paths

- **No adjustment:** run revision 1 calculated with one item and total adjustment UGX0. It was submitted and independently approved, then completed through `accounting_complete_fx_valuation_no_adjustment`. Status became `no_adjustment` and its audit event was recorded.
- **Cancellation:** revision 2 calculated and was cancelled through `accounting_cancel_fx_valuation`. Status became `cancelled`, the item snapshot and cancellation timestamp remained, and the prior completed revision was not falsely marked superseded.
- **Posted reversal:** revision 3 generated and posted a UGX9,900 FX revaluation journal. The first exact-reversal attempt exposed a constraint mismatch: the native amount check did not permit a zero-native `reversal_snapshot`, despite an existing trigger specifically guarding that scenario. The new executable migration `20261214170000_accounting_fx_valuation_reversal_snapshot_fix.sql` allows that zero-native state only when `reversal_of_line_id` is populated; the existing compatibility trigger verifies that the referenced original line is an FX revaluation and checks its snapshots. After applying the fix in the disposable test branch, the reversal journal was created, independently approved and posted. The valuation run and original journal became `reversed`, the reversal journal became `posted`, one reversal audit event was written, and the FX position returned to USD100 / UGX380,100 (version 3).

### Concurrent FX position posting

Two approved USD deposit journals were prepared against the same USD bank/fund position at position version 3, each with the same native/carrying snapshots. Their posts were submitted concurrently from independent Neon transactions while a test-only delay trigger held the first position update. Exactly one journal posted; the other was rejected with SQLSTATE `40001` by `accounting_assert_journal_native_snapshots`. The position advanced once to USD110 / UGX418,110 (version 4). The second journal remained approved and no double movement occurred. The test-only delay trigger was confined to the disposable concurrency branch.

### Follow-up migration verification

The new reversal-constraint migration was applied to a child branch of the clean PostgreSQL 17 replay. The final structural/security SQL test passed after `SET ROLE postgres`. Catalogue counts remained 34 Accounting tables, 421 constraints, 45 triggers, 123 functions and 139 role-permission grants. The sole intentional catalogue-definition delta from the Staging-matched reference is the updated native-amount check constraint; the other 420 constraint definitions remain unchanged. The revised test now asserts that the constraint allowance is coupled to the existing original-line FX-revaluation trigger guard.

## 12. Updated release status

The focused runtime database tests are no longer outstanding. The remaining external release gates are final CI confirmation on the latest PR head, an eligible Vercel Preview deployment, browser acceptance of the Finance Administrator and Financial Approver flows, and a separately approved Staging rollout. PR #35 remains draft. Supabase Staging received no migration/data writes, and Supabase Production was not accessed or changed.
