-- Bound and harden the native-currency Reconciliation V2 statement intake RPC.
-- Zero-activity statements remain valid; the limits apply to submitted detail rows.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='30s';

DO $preflight$
DECLARE
    v_definition text;
BEGIN
    IF pg_catalog.to_regprocedure('public.accounting_import_reconciliation_statement_v2(uuid,uuid,text,text,date,date,numeric,numeric,text,text,text,jsonb,jsonb)') IS NULL THEN
        RAISE EXCEPTION 'Expected Reconciliation V2 statement import RPC is missing.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
        'public.accounting_import_reconciliation_statement_v2(uuid,uuid,text,text,date,date,numeric,numeric,text,text,text,jsonb,jsonb)'::regprocedure
    ) INTO v_definition;

    IF pg_catalog.strpos(v_definition,'Statement lines must be supplied as a JSON array.')=0
       OR pg_catalog.strpos(v_definition,'Statement date window overlaps a non-voided statement')=0
       OR pg_catalog.strpos(v_definition,'Statement lines do not reconcile to the supplied closing balance.')=0 THEN
        RAISE EXCEPTION 'Current Reconciliation V2 statement import definition differs from the expected foundation; inspect before hardening.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint
        WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass
          AND conname='accounting_reconciliation_statement_lines_number_uk'
          AND contype='u'
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint
        WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass
          AND conname='accounting_reconciliation_statement_lines_source_key_uk'
          AND contype='u'
    ) THEN
        RAISE EXCEPTION 'Statement line uniqueness constraints are missing; do not proceed with an unprotected import.';
    END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.accounting_import_reconciliation_statement_v2(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_kind text; v_currency text; v_active boolean;
    v_minor smallint; v_statement_id uuid; v_item jsonb; v_line_no integer;
    v_tx_date date; v_value_date date; v_direction text; v_description text;
    v_reference text; v_amount numeric; v_running numeric; v_source_key text;
    v_is_opening boolean; v_opening_count integer:=0; v_line_count integer:=0;
    v_statement_change numeric:=0; v_counted_total numeric:=0;
    v_denom numeric; v_qty numeric; v_prior_end date; v_prior_close numeric;
    v_seen_line_numbers integer[]:=ARRAY[]::integer[];
    v_seen_source_keys text[]:=ARRAY[]::text[];
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_reconciliation_account_id IS NULL THEN
      RAISE EXCEPTION 'Authentication, church, and reconciliation account are required.' USING ERRCODE='42501';
    END IF;
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_reconciliation_account_id::text,0));
    SELECT ra.account_kind,ra.currency,ra.is_active
      INTO v_kind,v_currency,v_active
      FROM public.accounting_reconciliation_accounts ra
     WHERE ra.church_id=p_church_id AND ra.id=p_reconciliation_account_id FOR UPDATE;
    IF NOT FOUND OR v_active IS NOT TRUE THEN
      RAISE EXCEPTION 'Active reconciliation account was not found.' USING ERRCODE='P0002';
    END IF;
    IF p_currency IS DISTINCT FROM v_currency THEN
      RAISE EXCEPTION 'Statement currency must equal registered native account currency (%).',v_currency USING ERRCODE='23514';
    END IF;
    v_minor:=public.accounting_currency_minor_unit(v_currency);
    IF NOT EXISTS (SELECT 1 FROM public.accounting_church_currencies cc
                   WHERE cc.church_id=p_church_id AND cc.currency_code=v_currency AND cc.is_enabled IS TRUE) THEN
      RAISE EXCEPTION 'The reconciliation account currency is no longer enabled for this church.' USING ERRCODE='23514';
    END IF;
    IF p_statement_type IS NULL OR p_statement_type NOT IN ('bank_statement','mobile_money_statement','cash_count')
       OR (v_kind='bank' AND p_statement_type<>'bank_statement')
       OR (v_kind='mobile_money' AND p_statement_type<>'mobile_money_statement')
       OR (v_kind='cash' AND p_statement_type<>'cash_count') THEN
      RAISE EXCEPTION 'Statement type does not match the registered account kind.' USING ERRCODE='23514';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_statement_number,''))) NOT BETWEEN 1 AND 120
       OR p_statement_start_date IS NULL OR p_statement_end_date IS NULL
       OR p_statement_end_date<p_statement_start_date THEN
      RAISE EXCEPTION 'A statement number and valid date range are required.' USING ERRCODE='22023';
    END IF;
    IF p_opening_balance IS NULL OR p_closing_balance IS NULL
       OR p_opening_balance::text IN ('NaN','Infinity','-Infinity')
       OR p_closing_balance::text IN ('NaN','Infinity','-Infinity')
       OR pg_catalog.round(p_opening_balance,v_minor)<>p_opening_balance
       OR pg_catalog.round(p_closing_balance,v_minor)<>p_closing_balance THEN
      RAISE EXCEPTION 'Opening and closing balances must be finite and respect % minor-unit precision.',v_currency USING ERRCODE='22023';
    END IF;
    IF p_statement_type='cash_count' AND p_closing_balance<0 THEN
      RAISE EXCEPTION 'Physical cash count cannot be negative.' USING ERRCODE='22023';
    END IF;
    IF p_import_file_name IS NOT NULL AND pg_catalog.length(p_import_file_name)>255 THEN
      RAISE EXCEPTION 'Import file name cannot exceed 255 characters.' USING ERRCODE='22023';
    END IF;
    IF p_import_sha256 IS NOT NULL AND p_import_sha256 !~ '^[0-9a-fA-F]{64}$' THEN
      RAISE EXCEPTION 'Import SHA-256 must contain exactly 64 hexadecimal characters.' USING ERRCODE='22023';
    END IF;
    IF p_lines IS NULL OR pg_catalog.jsonb_typeof(p_lines)<>'array' THEN
      RAISE EXCEPTION 'Statement lines must be supplied as a JSON array.' USING ERRCODE='22023';
    END IF;
    IF pg_catalog.jsonb_array_length(p_lines)>5000 THEN
      RAISE EXCEPTION 'A statement can contain at most 5,000 transaction lines.' USING ERRCODE='22023';
    END IF;

    IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_statements s
               WHERE s.church_id=p_church_id AND s.reconciliation_account_id=p_reconciliation_account_id
                 AND s.status<>'voided'
                 AND s.statement_start_date<=p_statement_end_date
                 AND p_statement_start_date<=s.statement_end_date) THEN
      RAISE EXCEPTION 'Statement date window overlaps a non-voided statement for this account.' USING ERRCODE='23P01';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_statements s
               WHERE s.church_id=p_church_id AND s.reconciliation_account_id=p_reconciliation_account_id
                 AND s.status='imported')
       OR EXISTS (SELECT 1 FROM public.accounting_reconciliations r
                  WHERE r.church_id=p_church_id AND r.reconciliation_account_id=p_reconciliation_account_id
                    AND r.status IN ('draft','submitted','returned','approved')) THEN
      RAISE EXCEPTION 'Complete/cancel the current workflow or void the previous import before importing another statement.' USING ERRCODE='55000';
    END IF;

    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.church_id=p_church_id AND r.reconciliation_account_id=p_reconciliation_account_id
       AND r.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;

    IF p_statement_type='cash_count' THEN
      IF p_cash_count_details IS NULL OR pg_catalog.jsonb_typeof(p_cash_count_details)<>'object'
         OR pg_catalog.jsonb_typeof(p_cash_count_details->'items')<>'array'
         OR pg_catalog.jsonb_array_length(p_cash_count_details->'items')<1
         OR pg_catalog.jsonb_array_length(p_lines)<>0
         OR p_statement_start_date<>p_statement_end_date THEN
        RAISE EXCEPTION 'Cash count requires one date, denomination items, and an empty statement-line array.' USING ERRCODE='22023';
      END IF;
      IF pg_catalog.jsonb_array_length(p_cash_count_details->'items')>100 THEN
        RAISE EXCEPTION 'A cash count can contain at most 100 denomination rows.' USING ERRCODE='22023';
      END IF;
      FOR v_item IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_cash_count_details->'items') e(value) LOOP
        IF pg_catalog.jsonb_typeof(v_item)<>'object'
           OR pg_catalog.jsonb_typeof(v_item->'denomination')<>'number'
           OR pg_catalog.jsonb_typeof(v_item->'quantity')<>'number' THEN
          RAISE EXCEPTION 'Each cash-count item requires numeric denomination and quantity.' USING ERRCODE='22023';
        END IF;
        v_denom:=(v_item->>'denomination')::numeric;
        v_qty:=(v_item->>'quantity')::numeric;
        IF v_denom<=0 OR v_qty<0 OR v_qty<>pg_catalog.trunc(v_qty)
           OR pg_catalog.round(v_denom,v_minor)<>v_denom THEN
          RAISE EXCEPTION 'Cash denomination precision or quantity is invalid for %.',v_currency USING ERRCODE='22023';
        END IF;
        v_counted_total:=v_counted_total+(v_denom*v_qty);
      END LOOP;
      IF pg_catalog.round(v_counted_total,v_minor)<>p_closing_balance THEN
        RAISE EXCEPTION 'Cash denomination total (%) does not equal closing count (%).',v_counted_total,p_closing_balance USING ERRCODE='23514';
      END IF;
    ELSE
      FOR v_item IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_lines) e(value) LOOP
        IF pg_catalog.jsonb_typeof(v_item)<>'object'
           OR pg_catalog.jsonb_typeof(v_item->'line_number')<>'number'
           OR pg_catalog.jsonb_typeof(v_item->'transaction_date')<>'string'
           OR pg_catalog.jsonb_typeof(v_item->'direction')<>'string'
           OR pg_catalog.jsonb_typeof(v_item->'description')<>'string'
           OR pg_catalog.jsonb_typeof(v_item->'amount')<>'number' THEN
          RAISE EXCEPTION 'Each statement line requires number/date/direction/description/amount fields.' USING ERRCODE='22023';
        END IF;
        IF (v_item->>'line_number')::numeric<>pg_catalog.trunc((v_item->>'line_number')::numeric)
           OR (v_item->>'line_number')::numeric<1
           OR (v_item->>'line_number')::numeric>2147483647 THEN
          RAISE EXCEPTION 'Statement line number must be a positive PostgreSQL integer.' USING ERRCODE='22023';
        END IF;
        v_line_no:=(v_item->>'line_number')::integer;
        IF v_line_no=ANY(v_seen_line_numbers) THEN
          RAISE EXCEPTION 'Statement line number % is duplicated.',v_line_no USING ERRCODE='22023';
        END IF;
        v_seen_line_numbers:=pg_catalog.array_append(v_seen_line_numbers,v_line_no);
        v_tx_date:=(v_item->>'transaction_date')::date;
        v_value_date:=NULLIF(v_item->>'value_date','')::date;
        v_direction:=v_item->>'direction';
        v_description:=v_item->>'description';
        v_reference:=v_item->>'reference';
        v_amount:=(v_item->>'amount')::numeric;
        v_running:=NULLIF(v_item->>'running_balance','')::numeric;
        v_source_key:=NULLIF(pg_catalog.btrim(v_item->>'source_line_key'),'');
        IF v_source_key IS NOT NULL THEN
          IF v_source_key=ANY(v_seen_source_keys) THEN
            RAISE EXCEPTION 'Statement source line key % is duplicated.',v_source_key USING ERRCODE='22023';
          END IF;
          v_seen_source_keys:=pg_catalog.array_append(v_seen_source_keys,v_source_key);
        END IF;
        v_is_opening:=COALESCE((v_item->>'is_opening_balance')::boolean,FALSE);
        IF v_line_no<=0 OR v_tx_date IS NULL OR v_direction NOT IN ('debit','credit')
           OR pg_catalog.length(pg_catalog.btrim(COALESCE(v_description,''))) NOT BETWEEN 1 AND 500
           OR v_amount<=0 OR v_amount::text IN ('NaN','Infinity','-Infinity')
           OR pg_catalog.round(v_amount,v_minor)<>v_amount
           OR (v_running IS NOT NULL AND (v_running::text IN ('NaN','Infinity','-Infinity') OR pg_catalog.round(v_running,v_minor)<>v_running))
           OR (v_reference IS NOT NULL AND pg_catalog.length(v_reference)>160)
           OR (v_source_key IS NOT NULL AND pg_catalog.length(v_source_key) NOT BETWEEN 1 AND 160)
           OR (v_is_opening IS NOT TRUE AND (v_tx_date<p_statement_start_date OR v_tx_date>p_statement_end_date)) THEN
          RAISE EXCEPTION 'Statement line % contains invalid date, amount, precision, direction, or descriptive fields.',v_line_no USING ERRCODE='22023';
        END IF;
        IF v_is_opening THEN
          IF v_tx_date<>p_statement_start_date-1 OR v_amount<>pg_catalog.abs(p_opening_balance)
             OR (p_opening_balance>0 AND v_direction<>'credit')
             OR (p_opening_balance<0 AND v_direction<>'debit') OR p_opening_balance=0 THEN
            RAISE EXCEPTION 'Opening-balance line must represent the signed opening balance one day before the statement period.' USING ERRCODE='23514';
          END IF;
          v_opening_count:=v_opening_count+1;
        ELSE
          v_statement_change:=v_statement_change+CASE WHEN v_direction='credit' THEN v_amount ELSE -v_amount END;
        END IF;
        v_line_count:=v_line_count+1;
      END LOOP;
      IF v_opening_count>1 THEN RAISE EXCEPTION 'A statement can contain only one opening-balance line.' USING ERRCODE='23514'; END IF;
      IF v_prior_end IS NOT NULL THEN
        IF p_statement_start_date<>v_prior_end+1 OR p_opening_balance<>v_prior_close OR v_opening_count<>0 THEN
          RAISE EXCEPTION 'The next statement must start immediately after the latest completed statement and carry forward its closing balance.' USING ERRCODE='23514';
        END IF;
      ELSIF p_opening_balance<>0 AND v_opening_count<>1 THEN
        RAISE EXCEPTION 'The first non-zero opening balance requires one opening-balance line.' USING ERRCODE='23514';
      ELSIF p_opening_balance=0 AND v_opening_count<>0 THEN
        RAISE EXCEPTION 'A zero opening balance must not have an opening-balance line.' USING ERRCODE='23514';
      END IF;
      IF pg_catalog.round(p_opening_balance+v_statement_change,v_minor)<>p_closing_balance THEN
        RAISE EXCEPTION 'Statement lines do not reconcile to the supplied closing balance.' USING ERRCODE='23514';
      END IF;
    END IF;

    INSERT INTO public.accounting_reconciliation_statements(
      church_id,reconciliation_account_id,statement_type,statement_number,
      statement_start_date,statement_end_date,opening_balance,closing_balance,currency,
      import_file_name,import_sha256,cash_count_details,status,imported_by
    ) VALUES(
      p_church_id,p_reconciliation_account_id,p_statement_type,pg_catalog.btrim(p_statement_number),
      p_statement_start_date,p_statement_end_date,p_opening_balance,p_closing_balance,v_currency,
      p_import_file_name,pg_catalog.lower(p_import_sha256),p_cash_count_details,'imported',v_actor
    ) RETURNING id INTO v_statement_id;

    IF p_statement_type<>'cash_count' THEN
      FOR v_item IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_lines) e(value) LOOP
        INSERT INTO public.accounting_reconciliation_statement_lines(
          church_id,statement_id,line_number,transaction_date,value_date,direction,
          description,reference,amount,running_balance,source_line_key,is_opening_balance
        ) VALUES(
          p_church_id,v_statement_id,(v_item->>'line_number')::integer,
          (v_item->>'transaction_date')::date,NULLIF(v_item->>'value_date','')::date,
          v_item->>'direction',pg_catalog.btrim(v_item->>'description'),NULLIF(v_item->>'reference',''),
          (v_item->>'amount')::numeric,NULLIF(v_item->>'running_balance','')::numeric,
          NULLIF(v_item->>'source_line_key',''),COALESCE((v_item->>'is_opening_balance')::boolean,FALSE)
        );
      END LOOP;
    END IF;

    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(p_church_id,v_actor,'reconciliation_statement_imported','reconciliation_statement',v_statement_id,
      'Native-currency bank, mobile-money, or cash-count statement imported.',
      pg_catalog.jsonb_build_object('reconciliation_account_id',p_reconciliation_account_id,
        'statement_type',p_statement_type,'statement_number',pg_catalog.btrim(p_statement_number),
        'start_date',p_statement_start_date,'end_date',p_statement_end_date,'currency',v_currency,
        'functional_currency',(SELECT s.functional_currency FROM public.accounting_settings s WHERE s.church_id=p_church_id),
        'line_count',v_line_count,'opening_balance_native',p_opening_balance,'closing_balance_native',p_closing_balance));
    RETURN v_statement_id;
END;
$function$
;


ALTER FUNCTION public.accounting_import_reconciliation_statement_v2(uuid, uuid, text, text, date, date, numeric, numeric, text, text, text, jsonb, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_import_reconciliation_statement_v2(uuid, uuid, text, text, date, date, numeric, numeric, text, text, text, jsonb, jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_import_reconciliation_statement_v2(uuid, uuid, text, text, date, date, numeric, numeric, text, text, text, jsonb, jsonb) TO authenticated;

COMMIT;
