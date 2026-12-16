-- BelieversMeet Staging Accounting acceptance - targeted rollback only.
-- Captured pre-change values from Supabase Staging on 2026-12-14.
-- This file is NOT a full database backup.
-- It reverses only the three reviewed changes:
--   1) FX native reversal CHECK constraint expansion,
--   2) budget creator/submitter maker-checker trigger,
--   3) four Finance role-description metadata updates.
--
-- Do not execute unless the corresponding migrations were applied to Staging
-- and a rollback has been explicitly selected. Run only as postgres.
-- Before running, preserve a fresh full database backup. If any zero-native
-- FX reversal_snapshot rows were created after the forward migration, this
-- older CHECK constraint will reject them; assess/resolve those rows first.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
DECLARE
    v_constraint text;
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Rollback preflight failed: execute as postgres';
    END IF;

    IF pg_catalog.to_regclass('public.accounting_journal_lines') IS NULL
       OR pg_catalog.to_regclass('public.accounting_budgets') IS NULL
       OR pg_catalog.to_regclass('public.church_financial_roles') IS NULL THEN
        RAISE EXCEPTION 'Rollback preflight failed: one or more target tables are missing';
    END IF;

    IF pg_catalog.to_regprocedure('public.accounting_guard_budget_review_separation()') IS NULL
       OR NOT EXISTS (
           SELECT 1 FROM pg_catalog.pg_trigger
            WHERE tgrelid='public.accounting_budgets'::regclass
              AND tgname='accounting_budgets_independent_review_guard'
              AND NOT tgisinternal
       ) THEN
        RAISE EXCEPTION 'Rollback preflight failed: expected budget guard function/trigger is not present';
    END IF;

    IF (
        SELECT count(*) FROM supabase_migrations.schema_migrations
         WHERE version IN ('20261214170000','20261214191500','20261214201500')
    ) <> 3 THEN
        RAISE EXCEPTION 'Rollback preflight failed: all three original migration versions must be registered before this rollback';
    END IF;

    SELECT pg_catalog.pg_get_constraintdef(c.oid)
      INTO v_constraint
      FROM pg_catalog.pg_constraint c
     WHERE c.conrelid='public.accounting_journal_lines'::regclass
       AND c.conname='accounting_journal_lines_account_native_amount_chk';

    IF v_constraint IS NULL
       OR pg_catalog.strpos(v_constraint, 'reversal_snapshot') = 0 THEN
        RAISE EXCEPTION 'Rollback preflight failed: expected expanded FX reversal constraint is not present';
    END IF;

    IF (
        SELECT count(*)
          FROM public.church_financial_roles
         WHERE (role_code='finance_administrator'
                AND description='Leads the church Accounting function and manages financial configuration and oversight, including the chart of accounts, funds, departments, accounting settings and periods. Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin of the same approved church.')
            OR (role_code='accountant'
                AND description='Maintains accounting records, prepares journals, and performs authorized posting. Supplier-bill and expense workspaces are not part of the current Accounting release.')
            OR (role_code='treasurer'
                AND description='Oversees treasury activity, cash and bank reconciliation, and approves submitted budgets within delegated controls. Expense and supplier-bill approval workspaces are not part of the current Accounting release.')
            OR (role_code='financial_approver'
                AND description='Independently reviews and approves eligible submitted journals, budgets, bank and cash reconciliations, exchange rates, and foreign-exchange valuations within delegated controls. The reviewer must not be the original creator/preparer or submitter of the work being reviewed. This role also has permission to reopen eligible closed accounting periods with a mandatory reason and audit record; the user who closed a period cannot reopen it, and periods must be reopened in reverse chronological order. This role cannot assign or revoke financial staff roles.')
    ) <> 4 THEN
        RAISE EXCEPTION 'Rollback preflight failed: role descriptions no longer match the reviewed forward migration';
    END IF;
END;
$preflight$;

-- Restore the exact pre-migration FX amount check.
ALTER TABLE public.accounting_journal_lines
    DROP CONSTRAINT accounting_journal_lines_account_native_amount_chk;

ALTER TABLE public.accounting_journal_lines
    ADD CONSTRAINT accounting_journal_lines_account_native_amount_chk
    CHECK (
        (
            account_movement_basis='fx_revaluation'
            AND account_debit_amount=0
            AND account_credit_amount=0
        )
        OR
        (
            account_movement_basis<>'fx_revaluation'
            AND (
                (account_debit_amount>0 AND account_credit_amount=0)
                OR (account_credit_amount>0 AND account_debit_amount=0)
            )
        )
    );

-- Remove only the maker-checker objects introduced by the forward migration.
DROP TRIGGER accounting_budgets_independent_review_guard
    ON public.accounting_budgets;

DROP FUNCTION public.accounting_guard_budget_review_separation();

-- Restore all four captured pre-migration Finance role descriptions.
UPDATE public.church_financial_roles
   SET description='Leads accounting operations and configuration: chart of accounts, funds, departments, accounting periods, financial settings, and financial oversight. Does not assign or revoke staff financial roles; that authority belongs to the Church Admin.'
 WHERE role_code='finance_administrator'
   AND is_active IS TRUE;

UPDATE public.church_financial_roles
   SET description='Maintains accounting records, prepares journals, records transactions, and manages authorized accounting entries and supplier bills. Cannot assign or revoke staff financial roles.'
 WHERE role_code='accountant'
   AND is_active IS TRUE;

UPDATE public.church_financial_roles
   SET description='Oversees cash and bank activity, reviews reconciliations, monitors treasury balances, and handles delegated financial approvals. Cannot assign or revoke staff financial roles.'
 WHERE role_code='treasurer'
   AND is_active IS TRUE;

UPDATE public.church_financial_roles
   SET description='Independently reviews and approves eligible budgets, expenses, and supplier bills within delegated approval rules. Cannot assign or revoke staff financial roles.'
 WHERE role_code='financial_approver'
   AND is_active IS TRUE;

-- Remove only the three version rows registered by this rollout so a future
-- controlled re-apply can run the source migrations again.
DELETE FROM supabase_migrations.schema_migrations
 WHERE version IN ('20261214170000','20261214191500','20261214201500');

COMMIT;
