-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_create_reconciliation_account(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_reconciliation_account(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_functional_currency TEXT;
    v_setup_completed_at TIMESTAMPTZ;
    v_new_id UUID;
    v_account_type TEXT;
    v_account_code TEXT;
    v_normal_balance TEXT;
    v_allow_direct_posting BOOLEAN;
    v_is_active BOOLEAN;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_ledger_account_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, church, and ledger account are required' USING ERRCODE = '42501';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(p_church_id, 'accounting.reconciliation.manage');

    SELECT s.functional_currency, s.setup_completed_at
      INTO v_functional_currency, v_setup_completed_at
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id
     FOR SHARE;

    IF NOT FOUND OR v_setup_completed_at IS NULL THEN
        RAISE EXCEPTION 'Church accounting must be initialized before reconciliation accounts can be registered' USING ERRCODE = '55000';
    END IF;

    IF p_currency IS NULL OR p_currency NOT IN ('UGX', 'USD')
       OR p_currency IS DISTINCT FROM v_functional_currency THEN
        RAISE EXCEPTION 'Reconciliation account currency must match the church functional currency (%)', v_functional_currency USING ERRCODE = '23514';
    END IF;

    IF p_account_kind IS NULL OR p_account_kind NOT IN ('bank', 'cash', 'mobile_money') THEN
        RAISE EXCEPTION 'Account kind must be bank, cash, or mobile_money' USING ERRCODE = '22023';
    END IF;

    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_display_name, ''))) NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION 'Display name must contain 1 to 120 characters' USING ERRCODE = '22023';
    END IF;

    IF p_institution_name IS NOT NULL
       AND pg_catalog.length(pg_catalog.btrim(p_institution_name)) > 120 THEN
        RAISE EXCEPTION 'Institution name cannot exceed 120 characters' USING ERRCODE = '22023';
    END IF;

    IF p_account_kind = 'bank'
       AND (p_institution_name IS NULL OR pg_catalog.btrim(p_institution_name) = ''
            OR p_account_identifier_last4 IS NULL
            OR p_account_identifier_last4 !~ '^[0-9]{4}$') THEN
        RAISE EXCEPTION 'Bank accounts require an institution name and the final four digits only' USING ERRCODE = '22023';
    END IF;

    SELECT a.account_code, a.account_type, a.normal_balance, a.allow_direct_posting, a.is_active
      INTO v_account_code, v_account_type, v_normal_balance, v_allow_direct_posting, v_is_active
      FROM public.accounting_accounts a
     WHERE a.church_id = p_church_id AND a.id = p_ledger_account_id
     FOR SHARE;

    IF NOT FOUND OR v_is_active IS NOT TRUE OR v_allow_direct_posting IS NOT TRUE
       OR v_account_type <> 'asset' OR v_normal_balance <> 'debit' THEN
        RAISE EXCEPTION 'Select an active, direct-posting asset account with a debit normal balance' USING ERRCODE = '23514';
    END IF;

    IF (p_account_kind = 'cash' AND COALESCE(v_account_code, '') NOT LIKE '111%')
       OR (p_account_kind = 'bank' AND COALESCE(v_account_code, '') NOT LIKE '112%')
       OR (p_account_kind = 'mobile_money' AND COALESCE(v_account_code, '') NOT LIKE '113%') THEN
        RAISE EXCEPTION 'The ledger account code does not belong to the selected account category. Use 111x for cash, 112x for bank, or 113x for mobile money.' USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_reconciliation_accounts (
        church_id, ledger_account_id, account_kind, display_name,
        institution_name, account_identifier_last4, currency, created_by
    ) VALUES (
        p_church_id, p_ledger_account_id, p_account_kind,
        pg_catalog.btrim(p_display_name),
        NULLIF(pg_catalog.btrim(COALESCE(p_institution_name, '')), ''),
        NULLIF(p_account_identifier_last4, ''), p_currency, v_actor
    ) RETURNING id INTO v_new_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        p_church_id, v_actor, 'reconciliation_account_created', 'reconciliation_account', v_new_id,
        'Bank/cash account registered for reconciliation.',
        pg_catalog.jsonb_build_object(
            'ledger_account_id', p_ledger_account_id,
            'account_kind', p_account_kind,
            'display_name', pg_catalog.btrim(p_display_name),
            'currency', p_currency
        )
    );

    RETURN v_new_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_reconciliation_account(uuid, uuid, text, text, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_reconciliation_account(uuid, uuid, text, text, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_reconciliation_account(uuid, uuid, text, text, text, text, text) TO authenticated;

-- accounting_create_reconciliation_account_v2(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_reconciliation_account_v2(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_functional text; v_currency text; v_kind text;
    v_is_monetary boolean; v_active boolean; v_direct boolean; v_type text; v_normal text;
    v_account_code text; v_new_id uuid;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_ledger_account_id IS NULL THEN
      RAISE EXCEPTION 'Authentication, church, and ledger account are required' USING ERRCODE='42501';
    END IF;
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_ledger_account_id::text,0));

    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=p_church_id AND s.setup_completed_at IS NOT NULL FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church Accounting setup is incomplete.' USING ERRCODE='55000'; END IF;

    SELECT a.currency_code,a.monetary_account_kind,a.is_monetary_account,a.is_active,
           a.allow_direct_posting,a.account_type,a.normal_balance,a.account_code
      INTO v_currency,v_kind,v_is_monetary,v_active,v_direct,v_type,v_normal,v_account_code
      FROM public.accounting_accounts a
     WHERE a.church_id=p_church_id AND a.id=p_ledger_account_id FOR SHARE;
    IF NOT FOUND OR v_active IS NOT TRUE OR v_direct IS NOT TRUE
       OR v_type<>'asset' OR v_normal<>'debit' OR v_kind IS DISTINCT FROM p_account_kind
       OR v_is_monetary IS NOT TRUE THEN
      RAISE EXCEPTION 'Select an active, direct-posting monetary asset account of the same bank/cash/mobile-money kind.' USING ERRCODE='23514';
    END IF;
    IF p_account_kind IS NULL OR p_account_kind NOT IN ('bank','cash','mobile_money')
       OR p_currency IS DISTINCT FROM v_currency THEN
      RAISE EXCEPTION 'The reconciliation kind/currency must match the ledger account native denomination (%).',v_currency USING ERRCODE='23514';
    END IF;
    IF (p_account_kind='cash' AND COALESCE(v_account_code,'') NOT LIKE '111%')
       OR (p_account_kind='bank' AND COALESCE(v_account_code,'') NOT LIKE '112%')
       OR (p_account_kind='mobile_money' AND COALESCE(v_account_code,'') NOT LIKE '113%') THEN
      RAISE EXCEPTION 'The ledger account code must follow the chart mapping: 111x cash, 112x bank, or 113x mobile money.' USING ERRCODE='23514';
    END IF;
    PERFORM public.accounting_currency_minor_unit(v_currency);
    IF NOT EXISTS (SELECT 1 FROM public.accounting_church_currencies cc
                   WHERE cc.church_id=p_church_id AND cc.currency_code=v_currency AND cc.is_enabled IS TRUE) THEN
      RAISE EXCEPTION 'The native account currency is not enabled for this church.' USING ERRCODE='23514';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_display_name,''))) NOT BETWEEN 1 AND 120
       OR (p_institution_name IS NOT NULL AND pg_catalog.length(pg_catalog.btrim(p_institution_name))>120) THEN
      RAISE EXCEPTION 'Display name or institution name has invalid length.' USING ERRCODE='22023';
    END IF;
    IF p_account_kind='bank' AND
       (NULLIF(pg_catalog.btrim(COALESCE(p_institution_name,'')),'') IS NULL
        OR p_account_identifier_last4 IS NULL OR p_account_identifier_last4 !~ '^[0-9]{4}$') THEN
      RAISE EXCEPTION 'Bank accounts require an institution name and the final four digits only.' USING ERRCODE='22023';
    END IF;
    IF p_account_kind<>'bank' AND p_account_identifier_last4 IS NOT NULL
       AND p_account_identifier_last4 !~ '^[0-9]{4}$' THEN
      RAISE EXCEPTION 'Account identifier must contain the final four digits only.' USING ERRCODE='22023';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_accounts ra
               WHERE ra.church_id=p_church_id AND ra.ledger_account_id=p_ledger_account_id) THEN
      RAISE EXCEPTION 'This ledger account is already registered for reconciliation.' USING ERRCODE='23505';
    END IF;

    INSERT INTO public.accounting_reconciliation_accounts(
      church_id,ledger_account_id,account_kind,display_name,institution_name,
      account_identifier_last4,currency,created_by
    ) VALUES (
      p_church_id,p_ledger_account_id,p_account_kind,pg_catalog.btrim(p_display_name),
      NULLIF(pg_catalog.btrim(COALESCE(p_institution_name,'')),''),
      NULLIF(p_account_identifier_last4,''),v_currency,v_actor
    ) RETURNING id INTO v_new_id;

    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(p_church_id,v_actor,'reconciliation_account_created','reconciliation_account',v_new_id,
      'Native-currency monetary ledger account registered for reconciliation.',
      pg_catalog.jsonb_build_object('ledger_account_id',p_ledger_account_id,'account_kind',p_account_kind,
        'currency',v_currency,'functional_currency',v_functional,'display_name',pg_catalog.btrim(p_display_name)));
    RETURN v_new_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_reconciliation_account_v2(uuid, uuid, text, text, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_reconciliation_account_v2(uuid, uuid, text, text, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_reconciliation_account_v2(uuid, uuid, text, text, text, text, text) TO authenticated;

-- accounting_import_reconciliation_statement(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_import_reconciliation_statement(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_account_kind TEXT;
    v_account_currency TEXT;
    v_account_active BOOLEAN;
    v_functional_currency TEXT;
    v_statement_id UUID;
    v_item JSONB;
    v_line_number INTEGER;
    v_transaction_date DATE;
    v_value_date DATE;
    v_direction TEXT;
    v_description TEXT;
    v_reference TEXT;
    v_amount NUMERIC;
    v_running_balance NUMERIC;
    v_source_line_key TEXT;
    v_statement_change NUMERIC := 0;
    v_counted_total NUMERIC := 0;
    v_denomination NUMERIC;
    v_quantity NUMERIC;
    v_line_count INTEGER := 0;
    v_is_opening_balance BOOLEAN := FALSE;
    v_opening_line_count INTEGER := 0;
    v_prior_statement_end DATE;
    v_prior_statement_closing NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_reconciliation_account_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, church, and reconciliation account are required' USING ERRCODE = '42501';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(p_church_id, 'accounting.reconciliation.manage');

    SELECT a.account_kind, a.currency, a.is_active, s.functional_currency
      INTO v_account_kind, v_account_currency, v_account_active, v_functional_currency
      FROM public.accounting_reconciliation_accounts a
      JOIN public.accounting_settings s ON s.church_id = a.church_id
     WHERE a.church_id = p_church_id
       AND a.id = p_reconciliation_account_id
     FOR UPDATE OF a;

    IF NOT FOUND OR v_account_active IS NOT TRUE THEN
        RAISE EXCEPTION 'Active reconciliation account was not found for this church' USING ERRCODE = 'P0002';
    END IF;

    IF v_account_currency IS DISTINCT FROM v_functional_currency
       OR p_currency IS DISTINCT FROM v_account_currency THEN
        RAISE EXCEPTION 'Statement currency must match the registered account and church functional currency (%)', v_functional_currency USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_statements pending_s
         WHERE pending_s.church_id = p_church_id
           AND pending_s.reconciliation_account_id = p_reconciliation_account_id
           AND pending_s.status = 'imported'
    ) OR EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations active_r
         WHERE active_r.church_id = p_church_id
           AND active_r.reconciliation_account_id = p_reconciliation_account_id
           AND active_r.status IN ('draft', 'submitted', 'returned', 'approved')
    ) THEN
        RAISE EXCEPTION 'Complete or void the previous imported/reconciliation workflow for this account before importing another statement' USING ERRCODE = '55000';
    END IF;

    IF p_statement_type IS NULL
       OR p_statement_type NOT IN ('bank_statement', 'mobile_money_statement', 'cash_count')
       OR (v_account_kind = 'bank' AND p_statement_type <> 'bank_statement')
       OR (v_account_kind = 'mobile_money' AND p_statement_type <> 'mobile_money_statement')
       OR (v_account_kind = 'cash' AND p_statement_type <> 'cash_count') THEN
        RAISE EXCEPTION 'Statement type does not match the registered reconciliation account kind' USING ERRCODE = '23514';
    END IF;

    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_statement_number, ''))) NOT BETWEEN 1 AND 120
       OR p_statement_start_date IS NULL OR p_statement_end_date IS NULL
       OR p_statement_end_date < p_statement_start_date THEN
        RAISE EXCEPTION 'A statement number and valid statement date range are required' USING ERRCODE = '22023';
    END IF;

    IF p_opening_balance IS NULL OR p_closing_balance IS NULL
       OR p_opening_balance::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR p_closing_balance::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR p_opening_balance <> pg_catalog.round(p_opening_balance, 4)
       OR p_closing_balance <> pg_catalog.round(p_closing_balance, 4) THEN
        RAISE EXCEPTION 'Finite opening and closing balances are required' USING ERRCODE = '22023';
    END IF;

    IF p_statement_type = 'cash_count' AND p_closing_balance < 0 THEN
        RAISE EXCEPTION 'Physical cash count cannot be negative' USING ERRCODE = '22023';
    END IF;

    IF p_currency = 'UGX' AND (p_opening_balance <> pg_catalog.trunc(p_opening_balance)
                               OR p_closing_balance <> pg_catalog.trunc(p_closing_balance)) THEN
        RAISE EXCEPTION 'UGX statement balances must use whole shillings' USING ERRCODE = '22023';
    ELSIF p_currency = 'USD' AND (p_opening_balance <> pg_catalog.round(p_opening_balance, 2)
                                  OR p_closing_balance <> pg_catalog.round(p_closing_balance, 2)) THEN
        RAISE EXCEPTION 'USD statement balances cannot have more than two decimal places' USING ERRCODE = '22023';
    END IF;

    IF p_import_file_name IS NOT NULL AND pg_catalog.length(p_import_file_name) > 255 THEN
        RAISE EXCEPTION 'Import file name cannot exceed 255 characters' USING ERRCODE = '22023';
    END IF;
    IF p_import_sha256 IS NOT NULL AND p_import_sha256 !~ '^[0-9a-fA-F]{64}$' THEN
        RAISE EXCEPTION 'Import SHA-256 must contain exactly 64 hexadecimal characters' USING ERRCODE = '22023';
    END IF;

    IF p_statement_type = 'cash_count' THEN
        IF p_cash_count_details IS NULL
           OR pg_catalog.jsonb_typeof(p_cash_count_details) <> 'object'
           OR pg_catalog.jsonb_typeof(p_cash_count_details -> 'items') <> 'array'
           OR pg_catalog.jsonb_array_length(p_cash_count_details -> 'items') < 1
           OR p_lines IS NULL OR pg_catalog.jsonb_typeof(p_lines) <> 'array'
           OR pg_catalog.jsonb_array_length(p_lines) <> 0
           OR p_statement_start_date <> p_statement_end_date THEN
            RAISE EXCEPTION 'Cash counts require one date, denomination items, and an empty statement-line array' USING ERRCODE = '22023';
        END IF;

        FOR v_item IN
            SELECT e.value FROM pg_catalog.jsonb_array_elements(p_cash_count_details -> 'items') AS e(value)
        LOOP
            IF pg_catalog.jsonb_typeof(v_item) <> 'object'
               OR pg_catalog.jsonb_typeof(v_item -> 'denomination') <> 'number'
               OR pg_catalog.jsonb_typeof(v_item -> 'quantity') <> 'number' THEN
                RAISE EXCEPTION 'Each cash-count item must contain numeric denomination and quantity values' USING ERRCODE = '22023';
            END IF;

            v_denomination := (v_item ->> 'denomination')::NUMERIC;
            v_quantity := (v_item ->> 'quantity')::NUMERIC;
            IF v_denomination <= 0 OR v_quantity < 0 OR v_quantity <> pg_catalog.trunc(v_quantity)
               OR v_denomination <> pg_catalog.round(v_denomination, 4) THEN
                RAISE EXCEPTION 'Cash denominations must be positive and quantities must be whole non-negative numbers' USING ERRCODE = '22023';
            END IF;
            IF p_currency = 'UGX' AND v_denomination <> pg_catalog.trunc(v_denomination) THEN
                RAISE EXCEPTION 'UGX cash denominations must be whole shillings' USING ERRCODE = '22023';
            ELSIF p_currency = 'USD' AND v_denomination <> pg_catalog.round(v_denomination, 2) THEN
                RAISE EXCEPTION 'USD cash denominations cannot have more than two decimal places' USING ERRCODE = '22023';
            END IF;
            v_counted_total := v_counted_total + (v_denomination * v_quantity);
        END LOOP;

        IF v_counted_total <> p_closing_balance THEN
            RAISE EXCEPTION 'Cash denomination total (%) must equal the physical closing balance (%)', v_counted_total, p_closing_balance USING ERRCODE = '23514';
        END IF;
    ELSE
        IF p_cash_count_details IS NOT NULL
           OR p_lines IS NULL OR pg_catalog.jsonb_typeof(p_lines) <> 'array'
           OR pg_catalog.jsonb_array_length(p_lines) > 5000 THEN
            RAISE EXCEPTION 'Bank/mobile-money imports require a statement-line array (maximum 5,000 rows) and no cash-count details' USING ERRCODE = '22023';
        END IF;

        FOR v_item IN
            SELECT e.value FROM pg_catalog.jsonb_array_elements(p_lines) AS e(value)
        LOOP
            IF pg_catalog.jsonb_typeof(v_item) <> 'object'
               OR pg_catalog.jsonb_typeof(v_item -> 'line_number') <> 'number'
               OR pg_catalog.jsonb_typeof(v_item -> 'transaction_date') <> 'string'
               OR pg_catalog.jsonb_typeof(v_item -> 'direction') <> 'string'
               OR pg_catalog.jsonb_typeof(v_item -> 'description') <> 'string'
               OR pg_catalog.jsonb_typeof(v_item -> 'amount') <> 'number' THEN
                RAISE EXCEPTION 'Each statement line requires numeric line_number/amount and transaction_date/direction/description strings' USING ERRCODE = '22023';
            END IF;

            IF (v_item ->> 'line_number')::NUMERIC <> pg_catalog.trunc((v_item ->> 'line_number')::NUMERIC) THEN
                RAISE EXCEPTION 'Statement line number must be a whole number' USING ERRCODE = '22023';
            END IF;

            v_line_number := (v_item ->> 'line_number')::INTEGER;
            v_transaction_date := (v_item ->> 'transaction_date')::DATE;
            v_value_date := NULLIF(v_item ->> 'value_date', '')::DATE;
            v_direction := v_item ->> 'direction';
            v_description := v_item ->> 'description';
            v_reference := v_item ->> 'reference';
            v_amount := (v_item ->> 'amount')::NUMERIC;
            v_running_balance := NULLIF(v_item ->> 'running_balance', '')::NUMERIC;
            v_source_line_key := NULLIF(v_item ->> 'source_line_key', '');
            IF v_item ? 'is_opening_balance' AND pg_catalog.jsonb_typeof(v_item -> 'is_opening_balance') NOT IN ('boolean', 'null') THEN
                RAISE EXCEPTION 'is_opening_balance must be a boolean when supplied' USING ERRCODE = '22023';
            END IF;
            v_is_opening_balance := COALESCE((v_item ->> 'is_opening_balance')::BOOLEAN, FALSE);

            IF v_line_number <= 0
               OR (v_is_opening_balance IS NOT TRUE
                   AND (v_transaction_date < p_statement_start_date OR v_transaction_date > p_statement_end_date))
               OR v_direction NOT IN ('debit', 'credit')
               OR pg_catalog.length(pg_catalog.btrim(v_description)) NOT BETWEEN 1 AND 500
               OR v_amount <= 0
               OR v_amount::TEXT IN ('NaN', 'Infinity', '-Infinity')
               OR v_amount <> pg_catalog.round(v_amount, 4)
               OR (v_reference IS NOT NULL AND pg_catalog.length(v_reference) > 160)
               OR (v_source_line_key IS NOT NULL AND pg_catalog.length(v_source_line_key) NOT BETWEEN 1 AND 160)
               OR (v_running_balance IS NOT NULL AND (v_running_balance::TEXT IN ('NaN', 'Infinity', '-Infinity')
                    OR v_running_balance <> pg_catalog.round(v_running_balance, 4))) THEN
                RAISE EXCEPTION 'Statement line % contains an invalid number, date, direction, description, reference, or source key', v_line_number USING ERRCODE = '22023';
            END IF;

            IF p_currency = 'UGX'
               AND (v_amount <> pg_catalog.trunc(v_amount)
                    OR (v_running_balance IS NOT NULL AND v_running_balance <> pg_catalog.trunc(v_running_balance))) THEN
                RAISE EXCEPTION 'UGX statement line amounts and running balances must use whole shillings' USING ERRCODE = '22023';
            ELSIF p_currency = 'USD'
               AND (v_amount <> pg_catalog.round(v_amount, 2)
                    OR (v_running_balance IS NOT NULL AND v_running_balance <> pg_catalog.round(v_running_balance, 2))) THEN
                RAISE EXCEPTION 'USD statement line amounts and running balances cannot have more than two decimal places' USING ERRCODE = '22023';
            END IF;

            IF v_is_opening_balance THEN
                IF v_transaction_date <> (p_statement_start_date - 1)
                   OR v_amount <> pg_catalog.abs(p_opening_balance)
                   OR (p_opening_balance > 0 AND v_direction <> 'credit')
                   OR (p_opening_balance < 0 AND v_direction <> 'debit')
                   OR p_opening_balance = 0 THEN
                    RAISE EXCEPTION 'Opening-balance line must be dated one day before the statement start date and equal the absolute opening balance with the correct direction' USING ERRCODE = '23514';
                END IF;
                v_opening_line_count := v_opening_line_count + 1;
            ELSE
                v_statement_change := v_statement_change
                    + CASE WHEN v_direction = 'credit' THEN v_amount ELSE -v_amount END;
            END IF;
            v_line_count := v_line_count + 1;
        END LOOP;

        IF v_opening_line_count > 1 THEN
            RAISE EXCEPTION 'A statement can contain only one opening-balance line' USING ERRCODE = '23514';
        END IF;

        SELECT prior_s.statement_end_date, prior_s.closing_balance
          INTO v_prior_statement_end, v_prior_statement_closing
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = p_church_id
           AND prior_r.reconciliation_account_id = p_reconciliation_account_id
           AND prior_r.status = 'completed'
         ORDER BY prior_s.statement_end_date DESC
         LIMIT 1;

        IF FOUND THEN
            IF p_statement_start_date <> v_prior_statement_end + 1
               OR p_opening_balance <> v_prior_statement_closing
               OR v_opening_line_count <> 0 THEN
                RAISE EXCEPTION 'After the first completed reconciliation, statement dates must be consecutive and the new opening balance must equal the prior completed closing balance; do not import another opening-balance line' USING ERRCODE = '23514';
            END IF;
        ELSIF p_opening_balance <> 0 AND v_opening_line_count <> 1 THEN
            RAISE EXCEPTION 'The first non-zero statement opening balance requires one opening-balance line that can be matched to the ledger opening journal' USING ERRCODE = '23514';
        ELSIF p_opening_balance = 0 AND v_opening_line_count <> 0 THEN
            RAISE EXCEPTION 'A zero opening balance must not have an opening-balance line' USING ERRCODE = '23514';
        END IF;

        IF p_opening_balance + v_statement_change <> p_closing_balance THEN
            RAISE EXCEPTION 'Statement lines do not reconcile to the supplied closing balance. Expected %, supplied %',
                p_opening_balance + v_statement_change, p_closing_balance USING ERRCODE = '23514';
        END IF;
    END IF;

    INSERT INTO public.accounting_reconciliation_statements (
        church_id, reconciliation_account_id, statement_type, statement_number,
        statement_start_date, statement_end_date, opening_balance, closing_balance,
        currency, import_file_name, import_sha256, cash_count_details, status,
        imported_by
    ) VALUES (
        p_church_id, p_reconciliation_account_id, p_statement_type,
        pg_catalog.btrim(p_statement_number), p_statement_start_date,
        p_statement_end_date, p_opening_balance, p_closing_balance,
        p_currency, p_import_file_name, pg_catalog.lower(p_import_sha256),
        p_cash_count_details, 'imported', v_actor
    ) RETURNING id INTO v_statement_id;

    IF p_statement_type <> 'cash_count' THEN
        FOR v_item IN
            SELECT e.value FROM pg_catalog.jsonb_array_elements(p_lines) AS e(value)
        LOOP
            INSERT INTO public.accounting_reconciliation_statement_lines (
                church_id, statement_id, line_number, transaction_date, value_date,
                direction, description, reference, amount, running_balance, source_line_key, is_opening_balance
            ) VALUES (
                p_church_id, v_statement_id,
                (v_item ->> 'line_number')::INTEGER,
                (v_item ->> 'transaction_date')::DATE,
                NULLIF(v_item ->> 'value_date', '')::DATE,
                v_item ->> 'direction',
                pg_catalog.btrim(v_item ->> 'description'),
                NULLIF(v_item ->> 'reference', ''),
                (v_item ->> 'amount')::NUMERIC,
                NULLIF(v_item ->> 'running_balance', '')::NUMERIC,
                NULLIF(v_item ->> 'source_line_key', ''),
                COALESCE((v_item ->> 'is_opening_balance')::BOOLEAN, FALSE)
            );
        END LOOP;
    END IF;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        p_church_id, v_actor, 'reconciliation_statement_imported', 'reconciliation_statement', v_statement_id,
        'Bank, mobile-money, or cash-count statement imported.',
        pg_catalog.jsonb_build_object(
            'reconciliation_account_id', p_reconciliation_account_id,
            'statement_type', p_statement_type,
            'statement_number', pg_catalog.btrim(p_statement_number),
            'start_date', p_statement_start_date,
            'end_date', p_statement_end_date,
            'line_count', v_line_count,
            'opening_balance', p_opening_balance,
            'closing_balance', p_closing_balance,
            'currency', p_currency
        )
    );

    RETURN v_statement_id;
END;
$function$
;

ALTER FUNCTION public.accounting_import_reconciliation_statement(uuid, uuid, text, text, date, date, numeric, numeric, text, text, text, jsonb, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_import_reconciliation_statement(uuid, uuid, text, text, date, date, numeric, numeric, text, text, text, jsonb, jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_import_reconciliation_statement(uuid, uuid, text, text, date, date, numeric, numeric, text, text, text, jsonb, jsonb) TO authenticated;

-- accounting_import_reconciliation_statement_v2(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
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
        IF (v_item->>'line_number')::numeric<>pg_catalog.trunc((v_item->>'line_number')::numeric) THEN
          RAISE EXCEPTION 'Statement line number must be a whole number.' USING ERRCODE='22023';
        END IF;
        v_line_no:=(v_item->>'line_number')::integer;
        v_tx_date:=(v_item->>'transaction_date')::date;
        v_value_date:=NULLIF(v_item->>'value_date','')::date;
        v_direction:=v_item->>'direction';
        v_description:=v_item->>'description';
        v_reference:=v_item->>'reference';
        v_amount:=(v_item->>'amount')::numeric;
        v_running:=NULLIF(v_item->>'running_balance','')::numeric;
        v_source_key:=NULLIF(v_item->>'source_line_key','');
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

-- accounting_list_reconciliation_accounts_v2(p_church_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliation_accounts_v2(p_church_id uuid)
 RETURNS TABLE(reconciliation_account_id uuid, ledger_account_id uuid, account_kind text, display_name text, institution_name text, account_identifier_last4 text, native_currency text, functional_currency text, ledger_account_code text, ledger_account_name text, is_active boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL THEN RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501'; END IF;
    IF NOT (public.has_church_financial_permission(p_church_id,'accounting.reconciliation.read')
        OR public.has_church_financial_permission(p_church_id,'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(p_church_id,'accounting.reconciliation.approve')) THEN
      RAISE EXCEPTION 'Reconciliation read permission is required.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT ra.id,ra.ledger_account_id,ra.account_kind,ra.display_name,ra.institution_name,
           ra.account_identifier_last4,ra.currency,s.functional_currency,a.account_code,a.account_name,ra.is_active
      FROM public.accounting_reconciliation_accounts ra
      JOIN public.accounting_accounts a ON a.church_id=ra.church_id AND a.id=ra.ledger_account_id
      JOIN public.accounting_settings s ON s.church_id=ra.church_id
     WHERE ra.church_id=p_church_id
     ORDER BY ra.is_active DESC,ra.account_kind,ra.display_name;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliation_accounts_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliation_accounts_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliation_accounts_v2(uuid) TO authenticated;

-- accounting_list_reconciliation_statements_v2(p_church_id uuid, p_reconciliation_account_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliation_statements_v2(p_church_id uuid, p_reconciliation_account_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(statement_id uuid, reconciliation_account_id uuid, statement_type text, statement_number text, statement_start_date date, statement_end_date date, opening_balance_native numeric, closing_balance_native numeric, native_currency text, status text, imported_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL THEN RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501'; END IF;
    IF NOT (public.has_church_financial_permission(p_church_id,'accounting.reconciliation.read')
        OR public.has_church_financial_permission(p_church_id,'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(p_church_id,'accounting.reconciliation.approve')) THEN
      RAISE EXCEPTION 'Reconciliation read permission is required.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT s.id,s.reconciliation_account_id,s.statement_type,s.statement_number,
           s.statement_start_date,s.statement_end_date,s.opening_balance,s.closing_balance,
           s.currency,s.status,s.imported_at
      FROM public.accounting_reconciliation_statements s
     WHERE s.church_id=p_church_id
       AND (p_reconciliation_account_id IS NULL OR s.reconciliation_account_id=p_reconciliation_account_id)
     ORDER BY s.statement_start_date DESC,s.imported_at DESC;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliation_statements_v2(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliation_statements_v2(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliation_statements_v2(uuid, uuid) TO authenticated;

-- accounting_update_reconciliation_account_v2(p_account_id uuid, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_is_active boolean, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_update_reconciliation_account_v2(p_account_id uuid, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_is_active boolean, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church_id uuid; v_kind text; v_old_active boolean;
BEGIN
    IF v_actor IS NULL OR p_account_id IS NULL OR p_is_active IS NULL THEN
      RAISE EXCEPTION 'Authentication, account, and active state are required.' USING ERRCODE='42501';
    END IF;
    SELECT ra.church_id INTO v_church_id FROM public.accounting_reconciliation_accounts ra WHERE ra.id=p_account_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation account was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_account_id::text,0));
    SELECT ra.account_kind,ra.is_active INTO v_kind,v_old_active
      FROM public.accounting_reconciliation_accounts ra
     WHERE ra.church_id=v_church_id AND ra.id=p_account_id FOR UPDATE;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_display_name,''))) NOT BETWEEN 1 AND 120
       OR (p_institution_name IS NOT NULL AND pg_catalog.length(pg_catalog.btrim(p_institution_name))>120) THEN
      RAISE EXCEPTION 'Display name or institution name has invalid length.' USING ERRCODE='22023';
    END IF;
    IF v_kind='bank' AND (NULLIF(pg_catalog.btrim(COALESCE(p_institution_name,'')),'') IS NULL
       OR p_account_identifier_last4 IS NULL OR p_account_identifier_last4 !~ '^[0-9]{4}$') THEN
      RAISE EXCEPTION 'Bank accounts require institution name and final four digits.' USING ERRCODE='22023';
    END IF;
    IF p_account_identifier_last4 IS NOT NULL AND p_account_identifier_last4 !~ '^[0-9]{4}$' THEN
      RAISE EXCEPTION 'Account identifier must contain the final four digits only.' USING ERRCODE='22023';
    END IF;
    IF v_old_active IS TRUE AND p_is_active IS FALSE THEN
      IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A 10–500 character reason is required to deactivate an account.' USING ERRCODE='22023';
      END IF;
      IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_statements s
                 WHERE s.church_id=v_church_id AND s.reconciliation_account_id=p_account_id
                   AND s.status='imported')
         OR EXISTS (SELECT 1 FROM public.accounting_reconciliations r
                    WHERE r.church_id=v_church_id AND r.reconciliation_account_id=p_account_id
                      AND r.status IN ('draft','submitted','returned','approved')) THEN
        RAISE EXCEPTION 'Complete, cancel, or void the active reconciliation workflow before deactivating this account.' USING ERRCODE='55000';
      END IF;
    END IF;
    UPDATE public.accounting_reconciliation_accounts
       SET display_name=pg_catalog.btrim(p_display_name),
           institution_name=NULLIF(pg_catalog.btrim(COALESCE(p_institution_name,'')),''),
           account_identifier_last4=NULLIF(p_account_identifier_last4,''),
           is_active=p_is_active,updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church_id AND id=p_account_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church_id,v_actor,
      CASE WHEN v_old_active IS TRUE AND p_is_active IS FALSE
           THEN 'reconciliation_account_deactivated' ELSE 'reconciliation_account_updated' END,
      'reconciliation_account',p_account_id,
      CASE WHEN v_old_active IS TRUE AND p_is_active IS FALSE
           THEN 'Reconciliation account deactivated.' ELSE 'Reconciliation account display details updated.' END,
      pg_catalog.jsonb_build_object('is_active',p_is_active,'reason',NULLIF(pg_catalog.btrim(COALESCE(p_reason,'')),'')));
END;
$function$
;

ALTER FUNCTION public.accounting_update_reconciliation_account_v2(uuid, text, text, text, boolean, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_update_reconciliation_account_v2(uuid, text, text, text, boolean, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_update_reconciliation_account_v2(uuid, text, text, text, boolean, text) TO authenticated;

-- accounting_void_reconciliation_statement(p_statement_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_void_reconciliation_statement(p_statement_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_account_id UUID;
BEGIN
    IF v_actor IS NULL OR p_statement_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and statement are required' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Void reason must contain 10 to 500 characters' USING ERRCODE = '22023';
    END IF;

    SELECT s.church_id INTO v_church_id
      FROM public.accounting_reconciliation_statements s
     WHERE s.id = p_statement_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT s.status, s.reconciliation_account_id
      INTO v_status, v_account_id
      FROM public.accounting_reconciliation_statements s
     WHERE s.church_id = v_church_id AND s.id = p_statement_id
     FOR UPDATE;

    IF v_status <> 'imported' THEN
        RAISE EXCEPTION 'Only an imported statement can be voided' USING ERRCODE = '55000';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.accounting_reconciliations r
        WHERE r.church_id = v_church_id AND r.statement_id = p_statement_id
    ) THEN
        RAISE EXCEPTION 'A statement attached to a reconciliation cannot be voided; cancel the draft/returned reconciliation first' USING ERRCODE = '55000';
    END IF;

    UPDATE public.accounting_reconciliation_statements
       SET status = 'voided'
     WHERE church_id = v_church_id AND id = p_statement_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_statement_voided', 'reconciliation_statement', p_statement_id,
        'Imported reconciliation statement voided by an authorized finance user.',
        pg_catalog.jsonb_build_object(
            'reconciliation_account_id', v_account_id,
            'reason', pg_catalog.btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_void_reconciliation_statement(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_void_reconciliation_statement(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_void_reconciliation_statement(uuid, text) TO authenticated;

-- accounting_void_reconciliation_statement_v2(p_statement_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_void_reconciliation_statement_v2(p_statement_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church_id uuid; v_account_id uuid; v_status text;
BEGIN
    IF v_actor IS NULL OR p_statement_id IS NULL THEN RAISE EXCEPTION 'Authentication and statement are required.' USING ERRCODE='42501'; END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
      RAISE EXCEPTION 'Void reason must contain 10–500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT s.church_id INTO v_church_id FROM public.accounting_reconciliation_statements s WHERE s.id=p_statement_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.reconciliation.manage');
    SELECT s.reconciliation_account_id INTO v_account_id
      FROM public.accounting_reconciliation_statements s
     WHERE s.church_id=v_church_id AND s.id=p_statement_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account_id::text,0));
    SELECT s.status INTO v_status FROM public.accounting_reconciliation_statements s
     WHERE s.church_id=v_church_id AND s.id=p_statement_id FOR UPDATE;
    IF v_status<>'imported' OR EXISTS (SELECT 1 FROM public.accounting_reconciliations r
       WHERE r.church_id=v_church_id AND r.statement_id=p_statement_id) THEN
      RAISE EXCEPTION 'Only an unattached imported statement can be voided; cancel an editable draft first.' USING ERRCODE='55000';
    END IF;
    UPDATE public.accounting_reconciliation_statements SET status='voided'
     WHERE church_id=v_church_id AND id=p_statement_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church_id,v_actor,'reconciliation_statement_voided','reconciliation_statement',p_statement_id,
      'Imported native-currency reconciliation statement voided.',
      pg_catalog.jsonb_build_object('reconciliation_account_id',v_account_id,'reason',pg_catalog.btrim(p_reason)));
END;
$function$
;

ALTER FUNCTION public.accounting_void_reconciliation_statement_v2(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_void_reconciliation_statement_v2(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_void_reconciliation_statement_v2(uuid, text) TO authenticated;
