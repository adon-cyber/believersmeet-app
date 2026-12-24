-- Enforce that a posted fiscal-year closing journal still matches the immutable
-- account/fund/department snapshot prepared for the close. The standard journal
-- RPC intentionally lets its creator edit draft journals; the year-end close
-- must therefore verify the final posted lines before allowing the close run
-- to transition from prepared to closed.
BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
BEGIN
    IF pg_catalog.to_regclass('public.accounting_fiscal_year_close_runs') IS NULL
       OR pg_catalog.to_regclass('public.accounting_fiscal_year_close_items') IS NULL
       OR pg_catalog.to_regclass('public.accounting_journal_lines') IS NULL THEN
        RAISE EXCEPTION 'Fiscal-year snapshot guard requires close runs, close items and journal lines.';
    END IF;

    IF pg_catalog.to_regprocedure('public.accounting_guard_fiscal_year_close_snapshot()') IS NOT NULL
       OR EXISTS (
           SELECT 1
             FROM pg_catalog.pg_trigger t
            WHERE t.tgrelid='public.accounting_fiscal_year_close_runs'::regclass
              AND t.tgname='accounting_fiscal_year_close_snapshot_guard_trg'
              AND NOT t.tgisinternal
       ) THEN
        RAISE EXCEPTION 'Fiscal-year snapshot guard already exists; inspect migration history before replay.';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.accounting_guard_fiscal_year_close_snapshot()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NEW.status = 'closed' AND OLD.status IS DISTINCT FROM 'closed' THEN
        IF NEW.journal_id IS NULL THEN
            IF EXISTS (
                SELECT 1
                  FROM public.accounting_fiscal_year_close_items i
                 WHERE i.church_id=NEW.church_id
                   AND i.close_run_id=NEW.id
            ) THEN
                RAISE EXCEPTION 'Fiscal-year close finalization blocked: snapshot lines exist but the closing journal is missing.'
                    USING ERRCODE='23514';
            END IF;
        ELSE
            -- Every prepared snapshot line must be present at the same line
            -- number with the exact account, fund, department, description and
            -- debit/credit amounts. Matching by line number permits a draft to
            -- be re-saved with identical contents, without requiring the new
            -- journal-line UUID to equal the original snapshot pointer.
            IF EXISTS (
                SELECT 1
                  FROM public.accounting_fiscal_year_close_items i
                  LEFT JOIN public.accounting_journal_lines jl
                    ON jl.church_id=i.church_id
                   AND jl.journal_id=NEW.journal_id
                   AND jl.line_number=i.line_number
                 WHERE i.church_id=NEW.church_id
                   AND i.close_run_id=NEW.id
                   AND (
                       jl.id IS NULL
                       OR jl.account_id IS DISTINCT FROM i.account_id
                       OR jl.fund_id IS DISTINCT FROM i.fund_id
                       OR jl.department_id IS DISTINCT FROM i.department_id
                       OR jl.line_description IS DISTINCT FROM i.line_description_snapshot
                       OR jl.debit_amount IS DISTINCT FROM i.debit_amount
                       OR jl.credit_amount IS DISTINCT FROM i.credit_amount
                   )
            ) OR EXISTS (
                SELECT 1
                  FROM public.accounting_journal_lines jl
                 WHERE jl.church_id=NEW.church_id
                   AND jl.journal_id=NEW.journal_id
                   AND NOT EXISTS (
                       SELECT 1
                         FROM public.accounting_fiscal_year_close_items i
                        WHERE i.church_id=NEW.church_id
                          AND i.close_run_id=NEW.id
                          AND i.line_number=jl.line_number
                   )
            ) THEN
                RAISE EXCEPTION 'Fiscal-year close finalization blocked: posted closing journal no longer matches the prepared immutable snapshot.'
                    USING ERRCODE='23514';
            END IF;
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.accounting_guard_fiscal_year_close_snapshot() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fiscal_year_close_snapshot()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER accounting_fiscal_year_close_snapshot_guard_trg
BEFORE UPDATE OF status ON public.accounting_fiscal_year_close_runs
FOR EACH ROW
EXECUTE FUNCTION public.accounting_guard_fiscal_year_close_snapshot();

COMMENT ON FUNCTION public.accounting_guard_fiscal_year_close_snapshot() IS
    'Blocks fiscal-year close finalization unless the posted manual closing journal exactly matches its prepared account/fund/department snapshot.';

COMMENT ON TRIGGER accounting_fiscal_year_close_snapshot_guard_trg
    ON public.accounting_fiscal_year_close_runs IS
    'Validates the closing journal against immutable fiscal-year close items before a prepared run can close.';

COMMIT;
