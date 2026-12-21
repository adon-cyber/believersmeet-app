-- BelieversMeet Accounting
-- Enforce independent budget review against both the original creator and submitter.
-- Forward-only safeguard: all review transitions remain behind the existing
-- permission-checked Accounting RPCs; this trigger closes the multi-role/alternate-
-- submitter bypass at the database row boundary.
--
-- Review only. Do not apply to Supabase Staging or Production without a separate
-- rollout approval.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Preflight failed: execute this migration as postgres';
    END IF;

    IF pg_catalog.to_regclass('public.accounting_budgets') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: public.accounting_budgets is missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'accounting_budgets'
          AND column_name = 'created_by'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'accounting_budgets'
          AND column_name = 'submitted_by'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'accounting_budgets'
          AND column_name = 'status'
    ) THEN
        RAISE EXCEPTION 'Preflight failed: budget creator, submitter, or status columns are missing';
    END IF;

    IF pg_catalog.to_regprocedure('public.accounting_guard_budget_review_separation()') IS NOT NULL THEN
        RAISE EXCEPTION 'Preflight failed: budget review separation guard function already exists';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger
        WHERE NOT tgisinternal
          AND tgrelid = 'public.accounting_budgets'::regclass
          AND tgname = 'accounting_budgets_independent_review_guard'
    ) THEN
        RAISE EXCEPTION 'Preflight failed: budget independent-review trigger name is already in use';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.accounting_guard_budget_review_separation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
BEGIN
    -- Only the decision transitions are subject to maker-checker separation.
    -- Draft editing, submission, cancellation and superseding retain their
    -- existing RPC-specific authorization and lifecycle rules.
    IF OLD.status = 'submitted'
       AND NEW.status IN ('approved', 'returned', 'rejected') THEN

        IF v_actor IS NULL THEN
            RAISE EXCEPTION 'An authenticated independent reviewer is required.'
                USING ERRCODE = '42501';
        END IF;

        IF OLD.created_by IS NULL THEN
            RAISE EXCEPTION 'Budget creator is missing; independent review cannot be established.'
                USING ERRCODE = '42501';
        END IF;

        IF v_actor = OLD.created_by THEN
            RAISE EXCEPTION 'The original budget creator cannot approve, return, or reject their own budget.'
                USING ERRCODE = '42501';
        END IF;

        IF OLD.submitted_by IS NULL OR v_actor = OLD.submitted_by THEN
            RAISE EXCEPTION 'The budget submitter cannot approve, return, or reject their own submission.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.accounting_guard_budget_review_separation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_budget_review_separation()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER accounting_budgets_independent_review_guard
    BEFORE UPDATE OF status ON public.accounting_budgets
    FOR EACH ROW
    WHEN (
        OLD.status = 'submitted'
        AND NEW.status IN ('approved', 'returned', 'rejected')
    )
    EXECUTE FUNCTION public.accounting_guard_budget_review_separation();

COMMENT ON FUNCTION public.accounting_guard_budget_review_separation() IS
    'Database-enforced budget maker-checker guard: neither the original creator nor the submitter may approve, return, or reject the submitted budget.';

COMMIT;
;
