-- Restore the approved/effective exchange-rate selector already present in
-- Staging but absent from the recorded migration SQL. It is used only by
-- trusted SECURITY DEFINER accounting workflows.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.accounting_exchange_rates') IS NULL
       OR to_regclass('public.accounting_church_currencies') IS NULL THEN
        RAISE EXCEPTION 'Approved exchange-rate selector requires the exchange-rate and church-currency tables.';
    END IF;

    IF to_regprocedure('public.accounting_select_approved_exchange_rate(uuid,text,text,date,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Approved exchange-rate selector already exists; reconcile schema history before replaying this recovery.';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.accounting_select_approved_exchange_rate(
    p_church_id uuid,
    p_base_currency text,
    p_quote_currency text,
    p_effective_on date,
    p_rate_type text
)
RETURNS TABLE (
    rate_id uuid,
    rate_value numeric,
    effective_date date,
    revision_no integer,
    rate_source text,
    approved_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        er.id,
        er.rate_value,
        er.effective_date,
        er.revision_no,
        er.rate_source,
        er.approved_at
    FROM public.accounting_exchange_rates AS er
    JOIN public.accounting_church_currencies AS base_currency
      ON base_currency.church_id = er.church_id
     AND base_currency.currency_code = er.base_currency
     AND base_currency.is_enabled IS TRUE
    JOIN public.accounting_church_currencies AS quote_currency
      ON quote_currency.church_id = er.church_id
     AND quote_currency.currency_code = er.quote_currency
     AND quote_currency.is_enabled IS TRUE
    WHERE er.church_id = p_church_id
      AND er.base_currency = pg_catalog.upper(pg_catalog.btrim(p_base_currency))
      AND er.quote_currency = pg_catalog.upper(pg_catalog.btrim(p_quote_currency))
      AND er.effective_date <= p_effective_on
      AND er.rate_type = p_rate_type
      AND er.status = 'approved'
      AND NOT EXISTS (
          SELECT 1
          FROM public.accounting_exchange_rates AS child
          WHERE child.church_id = er.church_id
            AND child.supersedes_rate_id = er.id
            AND child.status = 'approved'
      )
    ORDER BY
        er.effective_date DESC,
        er.revision_no DESC,
        er.approved_at DESC
    LIMIT 1;
$function$;

ALTER FUNCTION public.accounting_select_approved_exchange_rate(
    uuid,text,text,date,text
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.accounting_select_approved_exchange_rate(
    uuid,text,text,date,text
) FROM PUBLIC, anon, authenticated, service_role;

COMMIT;
