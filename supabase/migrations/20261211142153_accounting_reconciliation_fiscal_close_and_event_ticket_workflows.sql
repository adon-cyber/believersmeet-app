-- BelieversMeet Accounting: reconciliation, fiscal close, event-ticket
-- accounting, reporting currency and multicurrency-aware Trial Balance RPCs.
-- These live Staging definitions were recovered from read-only catalogue
-- inspection and are installed only after the native ledger/FX schema and
-- journal lifecycle migrations.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '180s';
SET LOCAL search_path = pg_catalog, public;

DO $preflight$
BEGIN
    IF pg_catalog.to_regclass('public.accounting_reconciliation_accounts') IS NULL
       OR pg_catalog.to_regclass('public.accounting_reconciliation_statements') IS NULL
       OR pg_catalog.to_regclass('public.accounting_reconciliations') IS NULL
       OR pg_catalog.to_regclass('public.accounting_fiscal_year_close_runs') IS NULL
       OR pg_catalog.to_regclass('public.accounting_fiscal_year_close_items') IS NULL
       OR pg_catalog.to_regclass('public.accounting_event_ticket_accounting_snapshots') IS NULL
       OR pg_catalog.to_regclass('public.accounting_event_ticket_mappings') IS NULL
       OR pg_catalog.to_regclass('public.accounting_fx_account_fund_positions') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_assert_journal_native_snapshots(uuid)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_post_journal(uuid)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_validate_fx_valuation_snapshot(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Accounting workflow recovery preflight failed: support tables or native journal/FX workflow functions are missing.';
    END IF;
    IF pg_catalog.to_regprocedure('public.accounting_create_reconciliation_account(uuid,text,text,text,text)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_event_ticket_try_recognize_order(uuid)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_update_reporting_currency(uuid,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Accounting workflow recovery preflight failed: one or more recovered workflows are already installed; inspect migration history.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_attribute a
        WHERE a.attrelid='public.accounting_source_events'::regclass
          AND a.attname='source_currency_minor_unit_exponent'
          AND a.attnum>0 AND NOT a.attisdropped
    ) OR EXISTS (
        SELECT 1 FROM pg_catalog.pg_trigger t
        WHERE t.tgrelid='public.accounting_source_events'::regclass
          AND t.tgname='accounting_source_events_currency_precision_guard_trg'
          AND NOT t.tgisinternal
    ) THEN
        RAISE EXCEPTION 'Accounting workflow recovery preflight failed: source-event currency precision extension is already present.';
    END IF;
    IF pg_catalog.to_regprocedure('public.accounting_currency_minor_unit(text)') IS NULL THEN
        RAISE EXCEPTION 'Accounting workflow recovery preflight failed: ISO 4217 minor-unit helper is missing.';
    END IF;
END;
$preflight$;

-- Extend the immutable accounting source-event currency snapshot. Ordinary
-- donation/payment events use the canonical ISO 4217 catalogue. Ticket events
-- use the immutable precision captured on their originating ticket order.
ALTER TABLE public.accounting_source_events
    ADD COLUMN source_currency_minor_unit_exponent smallint;

UPDATE public.accounting_source_events e
   SET source_currency_minor_unit_exponent =
       public.accounting_currency_minor_unit(e.source_currency)
 WHERE e.event_type IN ('payment_completed','payment_reversed');

UPDATE public.accounting_source_events e
   SET source_currency_minor_unit_exponent = o.currency_minor_unit_exponent
  FROM public.event_ticket_orders o
 WHERE e.event_type IN (
       'ticket_payment_completed',
       'ticket_payment_reversed',
       'ticket_revenue_recognized'
 )
   AND o.church_id=e.church_id
   AND o.transaction_id=e.source_transaction_id
   AND (
       SELECT pg_catalog.count(*)
         FROM public.event_ticket_orders o2
        WHERE o2.church_id=e.church_id
          AND o2.transaction_id=e.source_transaction_id
   )=1;

DO $source_event_precision_backfill_check$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.source_currency_minor_unit_exponent IS NULL
            OR e.source_currency_minor_unit_exponent NOT BETWEEN 0 AND 4
            OR e.source_amount IS NULL
            OR e.source_amount<=0
            OR e.source_amount::text IN ('NaN','Infinity','-Infinity')
            OR e.source_amount<>pg_catalog.round(
                e.source_amount,e.source_currency_minor_unit_exponent
            )
    ) THEN
        RAISE EXCEPTION 'Source-event precision backfill aborted: one or more events lack a single authoritative ISO/ticket-order precision snapshot.';
    END IF;
END;
$source_event_precision_backfill_check$;

ALTER TABLE public.accounting_source_events
    ALTER COLUMN source_currency_minor_unit_exponent SET NOT NULL;

ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT accounting_source_events_event_chk,
    DROP CONSTRAINT accounting_source_events_source_currency_chk,
    DROP CONSTRAINT accounting_source_events_source_precision_chk,
    ADD CONSTRAINT accounting_source_events_event_chk
      CHECK (event_type = ANY (ARRAY[
        'payment_completed','payment_reversed',
        'ticket_payment_completed','ticket_payment_reversed',
        'ticket_revenue_recognized'
      ])),
    ADD CONSTRAINT accounting_source_events_source_currency_chk
      CHECK (
        (
          event_type = ANY (ARRAY[
            'ticket_payment_completed','ticket_payment_reversed','ticket_revenue_recognized'
          ])
          AND source_currency ~ '^[A-Z]{3} supabase/recovery/native-multicurrency-staging-snapshot/14b-source-event-currency-precision-guard-reference.sql
-- Live Staging source-event precision guard.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false

CREATE OR REPLACE FUNCTION public.accounting_source_event_currency_precision_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_minor_unit SMALLINT;
    v_order_amount NUMERIC;
    v_order_currency TEXT;
    v_verified_event_at TIMESTAMPTZ;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        -- Source identity and payment-time amount/currency are evidence, not
        -- mutable processing state. Only workflow fields may evolve. The one
        -- deliberate exception is a first-time provider timestamp fill for a
        -- donation/payment source event: the existing donation processor uses
        -- COALESCE(source_event_at, verified_provider_timestamp) when an earlier
        -- callback arrived before Pesapal supplied its completion/reversal time.
        IF NEW.church_id IS DISTINCT FROM OLD.church_id
           OR NEW.source_type IS DISTINCT FROM OLD.source_type
           OR NEW.source_transaction_id IS DISTINCT FROM OLD.source_transaction_id
           OR NEW.event_type IS DISTINCT FROM OLD.event_type
           OR NEW.source_reference IS DISTINCT FROM OLD.source_reference
           OR NEW.source_amount IS DISTINCT FROM OLD.source_amount
           OR NEW.source_currency IS DISTINCT FROM OLD.source_currency
           OR NEW.source_currency_minor_unit_exponent IS DISTINCT FROM OLD.source_currency_minor_unit_exponent THEN
            RAISE EXCEPTION 'Accounting source-event identity, amount, currency and precision snapshots are immutable.'
                USING ERRCODE = '55000';
        END IF;

        IF NEW.source_event_at IS DISTINCT FROM OLD.source_event_at THEN
            IF OLD.source_event_at IS NOT NULL
               OR NEW.source_event_at IS NULL
               OR NEW.event_type NOT IN ('payment_completed', 'payment_reversed') THEN
                RAISE EXCEPTION 'A source-event timestamp is immutable once set; only its first verified donation/payment timestamp may be filled.'
                    USING ERRCODE = '55000';
            END IF;

            SELECT CASE NEW.event_type
                       WHEN 'payment_completed' THEN t.pesapal_completed_at
                       WHEN 'payment_reversed' THEN t.pesapal_reversed_at
                   END
              INTO v_verified_event_at
              FROM public.transactions t
             WHERE t.church_id = NEW.church_id
               AND t.id = NEW.source_transaction_id
               AND pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
               AND t.payment_type IS DISTINCT FROM 'event_ticket';

            IF NOT FOUND
               OR v_verified_event_at IS NULL
               OR NEW.source_event_at IS DISTINCT FROM v_verified_event_at THEN
                RAISE EXCEPTION 'The first source-event timestamp must match the transaction''s verified Pesapal timestamp.'
                    USING ERRCODE = '23514';
            END IF;
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.event_type IN (
        'ticket_payment_completed',
        'ticket_payment_reversed',
        'ticket_revenue_recognized'
    ) THEN
        SELECT o.currency_minor_unit_exponent, o.amount, o.currency_code
          INTO v_minor_unit, v_order_amount, v_order_currency
          FROM public.event_ticket_orders o
         WHERE o.church_id = NEW.church_id
           AND o.transaction_id = NEW.source_transaction_id
         FOR SHARE;

        IF NOT FOUND OR v_minor_unit IS NULL THEN
            RAISE EXCEPTION 'A ticket source event requires its immutable ticket-order currency precision snapshot.'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.source_currency IS DISTINCT FROM v_order_currency
           OR NEW.source_amount IS DISTINCT FROM v_order_amount THEN
            RAISE EXCEPTION 'Ticket source-event amount and currency must match the immutable ticket order.'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        -- Existing giving/payment source-event types remain UGX/USD-only under
        -- the source-event constraint; this helper only adds their precision snapshot.
        v_minor_unit := public.accounting_currency_minor_unit(NEW.source_currency);
    END IF;

    IF NEW.source_currency_minor_unit_exponent IS NULL THEN
        NEW.source_currency_minor_unit_exponent := v_minor_unit;
    ELSIF NEW.source_currency_minor_unit_exponent IS DISTINCT FROM v_minor_unit THEN
        RAISE EXCEPTION 'Source-event precision does not match the authoritative currency precision snapshot.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_amount IS NULL OR NEW.source_amount <= 0
       OR NEW.source_amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR NEW.source_currency_minor_unit_exponent < 0
       OR NEW.source_currency_minor_unit_exponent > 4
       OR NEW.source_amount <> pg_catalog.round(
            NEW.source_amount, NEW.source_currency_minor_unit_exponent
       ) THEN
        RAISE EXCEPTION 'Source-event amount does not match its ISO currency minor-unit precision.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_source_event_currency_precision_guard() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_source_event_currency_precision_guard() FROM PUBLIC, anon, authenticated, service_role;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15a-reconciliation-account-and-statement-functions-reference.sql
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

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15b-reconciliation-workflow-functions-reference.sql
-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_approve_reconciliation(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_approve_reconciliation(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_prepared_by UUID;
    v_submitted_by UUID;
    v_statement_id UUID;
    v_ledger_account_id UUID;
    v_account_kind TEXT;
    v_statement_type TEXT;
    v_start_date DATE;
    v_end_date DATE;
    v_statement_opening NUMERIC(20,4);
    v_statement_closing NUMERIC(20,4);
    v_has_prior_completed BOOLEAN := FALSE;
    v_saved_opening NUMERIC(20,4);
    v_saved_closing NUMERIC(20,4);
    v_current_opening NUMERIC(20,4);
    v_current_closing NUMERIC(20,4);
    v_outstanding_ledger_balance NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.approve');

    SELECT r.status, r.prepared_by, r.submitted_by, r.statement_id,
           a.ledger_account_id, a.account_kind, s.statement_type,
           s.statement_start_date, s.statement_end_date, s.opening_balance, s.closing_balance,
           r.ledger_opening_balance, r.ledger_closing_balance
      INTO v_status, v_prepared_by, v_submitted_by, v_statement_id,
           v_ledger_account_id, v_account_kind, v_statement_type,
           v_start_date, v_end_date, v_statement_opening, v_statement_closing,
           v_saved_opening, v_saved_closing
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE OF r, s;

    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = (
               SELECT r.reconciliation_account_id
                 FROM public.accounting_reconciliations r
                WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
           )
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date = v_start_date - 1
    ) INTO v_has_prior_completed;

    IF v_status <> 'submitted' THEN
        RAISE EXCEPTION 'Only submitted reconciliations can be approved' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by = v_actor OR v_submitted_by = v_actor THEN
        RAISE EXCEPTION 'The preparer/submitter cannot approve their own reconciliation' USING ERRCODE = '42501';
    END IF;

    IF v_statement_type IN ('bank_statement', 'mobile_money_statement') AND EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_statement_lines sl
          LEFT JOIN public.accounting_reconciliation_matches m
            ON m.church_id = sl.church_id
           AND m.statement_line_id = sl.id
           AND m.reconciliation_id = p_reconciliation_id
         WHERE sl.church_id = v_church_id AND sl.statement_id = v_statement_id
         GROUP BY sl.id, sl.amount
        HAVING COALESCE(pg_catalog.sum(m.matched_amount), 0) <> sl.amount
    ) THEN
        RAISE EXCEPTION 'Statement matching changed or is incomplete; return the reconciliation for correction' USING ERRCODE = '23514';
    END IF;

    v_current_opening := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_start_date, TRUE
    );
    v_current_closing := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_end_date, FALSE
    );

    IF v_account_kind IN ('bank', 'mobile_money') THEN
        SELECT COALESCE(pg_catalog.sum(
            CASE WHEN jl.debit_amount > 0
                 THEN jl.debit_amount - COALESCE(used_matches.matched_amount, 0)
                 ELSE -(jl.credit_amount - COALESCE(used_matches.matched_amount, 0))
            END
        ), 0)::NUMERIC(20,4)
          INTO v_outstanding_ledger_balance
          FROM public.accounting_journal_lines jl
          JOIN public.accounting_journals j
            ON j.church_id = jl.church_id AND j.id = jl.journal_id
          LEFT JOIN (
              SELECT m.church_id, m.journal_line_id,
                     pg_catalog.sum(m.matched_amount) AS matched_amount
                FROM public.accounting_reconciliation_matches m
                JOIN public.accounting_reconciliations mr
                  ON mr.church_id = m.church_id AND mr.id = m.reconciliation_id
               WHERE m.church_id = v_church_id
                 AND mr.status <> 'cancelled'
               GROUP BY m.church_id, m.journal_line_id
          ) used_matches
            ON used_matches.church_id = jl.church_id
           AND used_matches.journal_line_id = jl.id
         WHERE jl.church_id = v_church_id
           AND jl.account_id = v_ledger_account_id
           AND j.status IN ('posted', 'reversed')
           AND j.journal_date <= v_end_date;
    END IF;

    IF v_current_opening IS DISTINCT FROM v_saved_opening
       OR v_current_closing IS DISTINCT FROM v_saved_closing THEN
        RAISE EXCEPTION 'The posted ledger changed after submission. Return and resubmit the reconciliation so its balances can be refreshed.' USING ERRCODE = '23514';
    END IF;

    IF v_account_kind IN ('bank', 'mobile_money')
       AND (v_current_closing - v_statement_closing)
             IS DISTINCT FROM v_outstanding_ledger_balance THEN
        RAISE EXCEPTION 'Closing ledger-to-bank difference (%) no longer equals the signed net of outstanding ledger items (%). Return and resubmit after correcting the reconciliation.',
            (v_current_closing - v_statement_closing), v_outstanding_ledger_balance
            USING ERRCODE = '23514';
    END IF;

    IF v_account_kind IN ('bank', 'mobile_money')
       AND v_has_prior_completed IS NOT TRUE
       AND v_current_opening IS DISTINCT FROM v_statement_opening THEN
        RAISE EXCEPTION 'The first reconciliation opening balance no longer agrees with the posted ledger. Return and correct the opening journal before approval.' USING ERRCODE = '23514';
    END IF;

    IF v_account_kind = 'cash' AND v_current_closing <> v_statement_closing THEN
        RAISE EXCEPTION 'Cash count no longer agrees with the posted ledger closing balance' USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'approved',
           approved_by = v_actor,
           approved_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    UPDATE public.accounting_reconciliation_statements
       SET status = 'reconciled'
     WHERE church_id = v_church_id AND id = v_statement_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_approved', 'reconciliation', p_reconciliation_id,
        'Reconciliation approved by an independent Financial Approver.',
        pg_catalog.jsonb_build_object(
            'ledger_opening_balance', v_current_opening,
            'statement_opening_balance', v_statement_opening,
            'opening_difference', v_current_opening - v_statement_opening,
            'ledger_closing_balance', v_current_closing,
            'statement_closing_balance', v_statement_closing,
            'closing_difference', v_current_closing - v_statement_closing,
            'net_outstanding_ledger_balance', v_outstanding_ledger_balance
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_approve_reconciliation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_reconciliation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_reconciliation(uuid) TO authenticated;

-- accounting_approve_reconciliation_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_approve_reconciliation_v2(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text;
    v_prepared uuid; v_submitted uuid; v_statement uuid; v_ledger uuid; v_kind text; v_type text;
    v_currency text; v_functional text; v_start date; v_end date;
    v_statement_open numeric(20,4); v_statement_close numeric(20,4);
    v_saved_open_native numeric(20,4); v_saved_close_native numeric(20,4);
    v_saved_open_functional numeric(20,4); v_saved_close_functional numeric(20,4);
    v_open_native numeric(20,4); v_close_native numeric(20,4);
    v_open_functional numeric(20,4); v_close_functional numeric(20,4);
    v_outstanding numeric(20,4):=0; v_prior_end date; v_prior_close numeric(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.approve');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.reconciliation_account_id,r.status,r.prepared_by,r.submitted_by,r.statement_id,
           ra.ledger_account_id,ra.account_kind,ra.currency,s.statement_type,
           s.statement_start_date,s.statement_end_date,s.opening_balance,s.closing_balance,
           cfg.functional_currency,r.ledger_opening_balance,r.ledger_closing_balance,
           r.functional_ledger_opening_balance,r.functional_ledger_closing_balance
      INTO v_account,v_status,v_prepared,v_submitted,v_statement,v_ledger,v_kind,v_currency,v_type,
           v_start,v_end,v_statement_open,v_statement_close,v_functional,
           v_saved_open_native,v_saved_close_native,v_saved_open_functional,v_saved_close_functional
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE OF r,s;
    IF v_status<>'submitted' THEN RAISE EXCEPTION 'Only submitted reconciliations can be approved.' USING ERRCODE='55000'; END IF;
    IF v_actor=v_prepared OR v_actor=v_submitted THEN RAISE EXCEPTION 'The preparer/submitter cannot approve their own reconciliation.' USING ERRCODE='42501'; END IF;
    IF v_type IN ('bank_statement','mobile_money_statement') AND EXISTS(
      SELECT 1 FROM public.accounting_reconciliation_statement_lines sl
      LEFT JOIN public.accounting_reconciliation_matches m
        ON m.church_id=sl.church_id AND m.reconciliation_id=p_reconciliation_id AND m.statement_line_id=sl.id
      WHERE sl.church_id=v_church AND sl.statement_id=v_statement
      GROUP BY sl.id,sl.amount
      HAVING COALESCE(pg_catalog.sum(m.matched_amount),0)<>sl.amount
    ) THEN RAISE EXCEPTION 'Statement matching is incomplete or has changed; return the reconciliation for correction.' USING ERRCODE='23514'; END IF;

    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements s ON s.church_id=pr.church_id AND s.id=pr.statement_id
     WHERE pr.church_id=v_church AND pr.reconciliation_account_id=v_account AND pr.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;
    v_open_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);
    v_open_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);
    IF v_open_native IS DISTINCT FROM v_saved_open_native OR v_close_native IS DISTINCT FROM v_saved_close_native
       OR v_open_functional IS DISTINCT FROM v_saved_open_functional OR v_close_functional IS DISTINCT FROM v_saved_close_functional THEN
      RAISE EXCEPTION 'Native or functional ledger changed after submission. Return and resubmit to refresh the snapshots.' USING ERRCODE='23514';
    END IF;
    IF v_kind IN ('bank','mobile_money') THEN
      IF v_prior_end IS NULL AND v_open_native IS DISTINCT FROM v_statement_open THEN
        RAISE EXCEPTION 'First statement opening balance no longer agrees with native ledger opening.' USING ERRCODE='23514';
      ELSIF v_prior_end IS NOT NULL AND (v_start<>v_prior_end+1 OR v_statement_open IS DISTINCT FROM v_prior_close OR v_open_native IS DISTINCT FROM v_statement_open) THEN
        RAISE EXCEPTION 'Prior completed statement continuity or native opening balance no longer agrees.' USING ERRCODE='23514';
      END IF;
      SELECT COALESCE(pg_catalog.sum(CASE WHEN jl.account_debit_amount>0
          THEN jl.account_debit_amount-COALESCE(used.amount,0)
          ELSE -(jl.account_credit_amount-COALESCE(used.amount,0)) END),0)::numeric(20,4)
        INTO v_outstanding
        FROM public.accounting_journal_lines jl
        JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
        LEFT JOIN LATERAL (SELECT public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id) AS amount) used ON TRUE
       WHERE jl.church_id=v_church AND jl.account_id=v_ledger
         AND j.status IN ('posted','reversed') AND j.journal_date<=v_end
         AND jl.account_movement_basis<>'fx_revaluation'
         AND (jl.account_debit_amount>0 OR jl.account_credit_amount>0);
      IF (v_close_native-v_statement_close) IS DISTINCT FROM v_outstanding THEN
        RAISE EXCEPTION 'Native closing difference (%) does not equal remaining signed native ledger movements (%).',
          v_close_native-v_statement_close,v_outstanding USING ERRCODE='23514';
      END IF;
    ELSIF v_kind='cash' AND v_close_native IS DISTINCT FROM v_statement_close THEN
      RAISE EXCEPTION 'Cash count no longer agrees with native ledger closing balance.' USING ERRCODE='23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status='approved',approved_by=v_actor,approved_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    UPDATE public.accounting_reconciliation_statements SET status='reconciled'
     WHERE church_id=v_church AND id=v_statement;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_approved','reconciliation',p_reconciliation_id,
      'Native-currency reconciliation independently approved; completion remains a separate step.',
      pg_catalog.jsonb_build_object('native_currency',v_currency,'functional_currency',v_functional,
        'statement_opening_native',v_statement_open,'statement_closing_native',v_statement_close,
        'ledger_opening_native',v_open_native,'ledger_closing_native',v_close_native,
        'ledger_opening_functional',v_open_functional,'ledger_closing_functional',v_close_functional,
        'signed_unmatched_native_movements',v_outstanding,
        'native_opening_difference',v_open_native-v_statement_open,
        'native_closing_difference',v_close_native-v_statement_close));
END;
$function$
;

ALTER FUNCTION public.accounting_approve_reconciliation_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_reconciliation_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_reconciliation_v2(uuid) TO authenticated;

-- accounting_cancel_reconciliation(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_cancel_reconciliation(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_statement_id UUID;
    v_prepared_by UUID;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Cancellation reason must contain 10 to 500 characters' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT r.status, r.statement_id, r.prepared_by
      INTO v_status, v_statement_id, v_prepared_by
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Only draft or returned reconciliations can be cancelled' USING ERRCODE = '55000';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'cancelled',
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    UPDATE public.accounting_reconciliation_statements
       SET status = 'voided'
     WHERE church_id = v_church_id AND id = v_statement_id AND status = 'imported';

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_cancelled', 'reconciliation', p_reconciliation_id,
        'Draft/returned reconciliation cancelled by an authorized finance user.',
        pg_catalog.jsonb_build_object(
            'statement_id', v_statement_id,
            'prepared_by', v_prepared_by,
            'reason', pg_catalog.btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_cancel_reconciliation(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_cancel_reconciliation(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_cancel_reconciliation(uuid, text) TO authenticated;

-- accounting_cancel_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_cancel_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_statement uuid; v_prepared uuid;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
      RAISE EXCEPTION 'Cancellation reason must contain 10–500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.statement_id,r.prepared_by INTO v_status,v_statement,v_prepared
      FROM public.accounting_reconciliations r WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status NOT IN ('draft','returned') THEN
      RAISE EXCEPTION 'Only draft or returned reconciliations can be cancelled. A submitted item must first be returned by an independent approver.' USING ERRCODE='55000';
    END IF;
    UPDATE public.accounting_reconciliations SET status='cancelled',updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    UPDATE public.accounting_reconciliation_statements SET status='voided'
     WHERE church_id=v_church AND id=v_statement AND status='imported';
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_cancelled','reconciliation',p_reconciliation_id,
      'Draft/returned native-currency reconciliation cancelled; match history retained for audit.',
      pg_catalog.jsonb_build_object('statement_id',v_statement,'prepared_by',v_prepared,'reason',pg_catalog.btrim(p_reason)));
END;
$function$
;

ALTER FUNCTION public.accounting_cancel_reconciliation_v2(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_cancel_reconciliation_v2(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_cancel_reconciliation_v2(uuid, text) TO authenticated;

-- accounting_complete_reconciliation(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_complete_reconciliation(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_prepared_by UUID;
    v_approved_by UUID;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    SELECT r.status, r.prepared_by, r.approved_by
      INTO v_status, v_prepared_by, v_approved_by
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE;

    IF v_status <> 'approved' THEN
        RAISE EXCEPTION 'Only an approved reconciliation can be completed' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by = v_actor THEN
        RAISE EXCEPTION 'The preparer cannot complete their own reconciliation' USING ERRCODE = '42501';
    END IF;
    IF v_approved_by = v_actor
       AND public.has_church_financial_permission(v_church_id, 'accounting.reconciliation.approve') THEN
        PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.approve');
    ELSE
        PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'completed',
           completed_by = v_actor,
           completed_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_completed', 'reconciliation', p_reconciliation_id,
        'Approved reconciliation finalized and locked.',
        pg_catalog.jsonb_build_object('completed_by', v_actor)
    );
END;
$function$
;

ALTER FUNCTION public.accounting_complete_reconciliation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_complete_reconciliation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_complete_reconciliation(uuid) TO authenticated;

-- accounting_complete_reconciliation_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_complete_reconciliation_v2(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_prepared uuid; v_approved uuid;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.prepared_by,r.approved_by INTO v_status,v_prepared,v_approved
      FROM public.accounting_reconciliations r WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status<>'approved' THEN RAISE EXCEPTION 'Only an approved reconciliation can be completed.' USING ERRCODE='55000'; END IF;
    IF v_prepared=v_actor THEN RAISE EXCEPTION 'The preparer cannot complete their own reconciliation.' USING ERRCODE='42501'; END IF;
    IF v_approved=v_actor AND public.has_church_financial_permission(v_church,'accounting.reconciliation.approve') THEN
      PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.approve');
    ELSE
      PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    END IF;
    UPDATE public.accounting_reconciliations
       SET status='completed',completed_by=v_actor,completed_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_completed','reconciliation',p_reconciliation_id,
      'Approved native-currency reconciliation completed and locked.',pg_catalog.jsonb_build_object('completed_by',v_actor));
END;
$function$
;

ALTER FUNCTION public.accounting_complete_reconciliation_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_complete_reconciliation_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_complete_reconciliation_v2(uuid) TO authenticated;

-- accounting_create_reconciliation(p_statement_id uuid, p_period_id uuid, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_reconciliation(p_statement_id uuid, p_period_id uuid, p_notes text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_account_id UUID;
    v_statement_status TEXT;
    v_statement_start DATE;
    v_statement_end DATE;
    v_statement_opening NUMERIC(20,4);
    v_statement_closing NUMERIC(20,4);
    v_statement_type TEXT;
    v_statement_currency TEXT;
    v_account_currency TEXT;
    v_account_active BOOLEAN;
    v_period_start DATE;
    v_period_end DATE;
    v_functional_currency TEXT;
    v_new_id UUID;
BEGIN
    IF v_actor IS NULL OR p_statement_id IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, statement, and accounting period are required' USING ERRCODE = '42501';
    END IF;

    SELECT s.church_id INTO v_church_id
      FROM public.accounting_reconciliation_statements s
     WHERE s.id = p_statement_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT s.reconciliation_account_id, s.status, s.statement_start_date,
           s.statement_end_date, s.opening_balance, s.closing_balance,
           s.statement_type, s.currency, a.currency, a.is_active
      INTO v_account_id, v_statement_status, v_statement_start,
           v_statement_end, v_statement_opening, v_statement_closing,
           v_statement_type, v_statement_currency, v_account_currency, v_account_active
      FROM public.accounting_reconciliation_statements s
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = s.church_id AND a.id = s.reconciliation_account_id
     WHERE s.church_id = v_church_id AND s.id = p_statement_id
     FOR UPDATE OF s, a;

    IF v_statement_status <> 'imported' OR v_account_active IS NOT TRUE THEN
        RAISE EXCEPTION 'Only an imported statement for an active reconciliation account can be reconciled' USING ERRCODE = '55000';
    END IF;

    IF v_statement_currency IS DISTINCT FROM v_account_currency THEN
        RAISE EXCEPTION 'Statement and reconciliation account currencies do not match' USING ERRCODE = '23514';
    END IF;

    SELECT p.start_date, p.end_date
      INTO v_period_start, v_period_end
      FROM public.accounting_periods p
     WHERE p.church_id = v_church_id AND p.id = p_period_id
     FOR SHARE;

    IF NOT FOUND OR v_period_start > v_statement_start OR v_period_end < v_statement_end THEN
        RAISE EXCEPTION 'One accounting period must fully contain the statement date range' USING ERRCODE = '23514';
    END IF;

    SELECT s.functional_currency INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id = v_church_id;

    IF v_statement_currency IS DISTINCT FROM v_functional_currency THEN
        RAISE EXCEPTION 'Statement currency must match the church functional currency' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_statements earlier_s
         WHERE earlier_s.church_id = v_church_id
           AND earlier_s.reconciliation_account_id = v_account_id
           AND earlier_s.status = 'imported'
           AND earlier_s.id <> p_statement_id
           AND earlier_s.statement_start_date < v_statement_start
    ) THEN
        RAISE EXCEPTION 'Complete or void the earlier imported statement for this account first' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = v_account_id
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date >= v_statement_start
    ) THEN
        RAISE EXCEPTION 'Reconciliations for this account must be completed in chronological order without overlapping statement dates' USING ERRCODE = '23514';
    END IF;

    IF p_notes IS NOT NULL AND pg_catalog.length(p_notes) > 2000 THEN
        RAISE EXCEPTION 'Notes cannot exceed 2,000 characters' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.accounting_reconciliations (
        church_id, reconciliation_account_id, statement_id, period_id,
        status, statement_opening_balance, statement_closing_balance,
        prepared_by, notes
    ) VALUES (
        v_church_id, v_account_id, p_statement_id, p_period_id,
        'draft', v_statement_opening, v_statement_closing,
        v_actor, NULLIF(pg_catalog.btrim(COALESCE(p_notes, '')), '')
    ) RETURNING id INTO v_new_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_created', 'reconciliation', v_new_id,
        'Reconciliation draft created from an imported statement.',
        pg_catalog.jsonb_build_object(
            'statement_id', p_statement_id,
            'reconciliation_account_id', v_account_id,
            'period_id', p_period_id,
            'statement_type', v_statement_type
        )
    );

    RETURN v_new_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_reconciliation(uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_reconciliation(uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_reconciliation(uuid, uuid, text) TO authenticated;

-- accounting_create_reconciliation_v2(p_statement_id uuid, p_period_id uuid, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_reconciliation_v2(p_statement_id uuid, p_period_id uuid, p_notes text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church_id uuid; v_account_id uuid; v_status text;
    v_start date; v_end date; v_opening numeric(20,4); v_closing numeric(20,4);
    v_currency text; v_account_currency text; v_active boolean;
    v_period_start date; v_period_end date; v_period_status text;
    v_prior_end date; v_prior_close numeric(20,4); v_functional text; v_new_id uuid;
BEGIN
    IF v_actor IS NULL OR p_statement_id IS NULL OR p_period_id IS NULL THEN
      RAISE EXCEPTION 'Authentication, statement, and accounting period are required.' USING ERRCODE='42501';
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
    SELECT s.reconciliation_account_id,s.status,s.statement_start_date,s.statement_end_date,
           s.opening_balance,s.closing_balance,s.currency,ra.currency,ra.is_active
      INTO v_account_id,v_status,v_start,v_end,v_opening,v_closing,
           v_currency,v_account_currency,v_active
      FROM public.accounting_reconciliation_statements s
      JOIN public.accounting_reconciliation_accounts ra
        ON ra.church_id=s.church_id AND ra.id=s.reconciliation_account_id
     WHERE s.church_id=v_church_id AND s.id=p_statement_id
     FOR UPDATE OF s,ra;
    IF v_status<>'imported' OR v_active IS NOT TRUE THEN
      RAISE EXCEPTION 'Only an imported statement for an active reconciliation account can be reconciled.' USING ERRCODE='55000';
    END IF;
    IF v_currency IS DISTINCT FROM v_account_currency THEN
      RAISE EXCEPTION 'Statement and ledger account native currencies differ.' USING ERRCODE='23514';
    END IF;
    SELECT p.start_date,p.end_date,p.status INTO v_period_start,v_period_end,v_period_status
      FROM public.accounting_periods p
     WHERE p.church_id=v_church_id AND p.id=p_period_id FOR SHARE;
    IF NOT FOUND OR v_period_start>v_start OR v_period_end<v_end OR v_period_status<>'open' THEN
      RAISE EXCEPTION 'One open accounting period must fully contain the statement date range.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliations r
               WHERE r.church_id=v_church_id AND r.reconciliation_account_id=v_account_id
                 AND r.status IN ('draft','submitted','returned','approved')) THEN
      RAISE EXCEPTION 'Another reconciliation workflow for this account is still active.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_statements s
               WHERE s.church_id=v_church_id AND s.reconciliation_account_id=v_account_id
                 AND s.status='imported' AND s.id<>p_statement_id
                 AND s.statement_start_date<v_start) THEN
      RAISE EXCEPTION 'An earlier imported statement must be reconciled or voided first.' USING ERRCODE='55000';
    END IF;
    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.church_id=v_church_id AND r.reconciliation_account_id=v_account_id AND r.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;
    IF v_prior_end IS NOT NULL AND v_start<>v_prior_end+1 THEN
      RAISE EXCEPTION 'Reconciliation periods must follow the previous completed statement without gaps or overlap.' USING ERRCODE='23514';
    END IF;
    IF v_prior_end IS NOT NULL AND v_opening IS DISTINCT FROM v_prior_close THEN
      RAISE EXCEPTION 'The statement opening balance must equal the previous completed statement closing balance.' USING ERRCODE='23514';
    END IF;
    IF p_notes IS NOT NULL AND pg_catalog.length(p_notes)>2000 THEN
      RAISE EXCEPTION 'Notes cannot exceed 2,000 characters.' USING ERRCODE='22023';
    END IF;
    SELECT s.functional_currency INTO v_functional FROM public.accounting_settings s WHERE s.church_id=v_church_id;
    INSERT INTO public.accounting_reconciliations(
      church_id,reconciliation_account_id,statement_id,period_id,status,
      statement_opening_balance,statement_closing_balance,currency,prepared_by,notes
    ) VALUES(
      v_church_id,v_account_id,p_statement_id,p_period_id,'draft',
      v_opening,v_closing,v_currency,v_actor,NULLIF(pg_catalog.btrim(COALESCE(p_notes,'')),'')
    ) RETURNING id INTO v_new_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church_id,v_actor,'reconciliation_created','reconciliation',v_new_id,
      'Native-currency reconciliation draft created.',
      pg_catalog.jsonb_build_object('statement_id',p_statement_id,'reconciliation_account_id',v_account_id,
        'period_id',p_period_id,'native_currency',v_currency,'functional_currency',v_functional,
        'statement_opening_native',v_opening,'statement_closing_native',v_closing));
    RETURN v_new_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_reconciliation_v2(uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_reconciliation_v2(uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_reconciliation_v2(uuid, uuid, text) TO authenticated;

-- accounting_get_reconciliation_detail_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_get_reconciliation_detail_v2(p_reconciliation_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_church_id uuid; v_result jsonb;
BEGIN
    IF auth.uid() IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church_id FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    IF NOT (public.has_church_financial_permission(v_church_id,'accounting.reconciliation.read')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.approve')) THEN
      RAISE EXCEPTION 'Reconciliation read permission is required.' USING ERRCODE='42501';
    END IF;
    SELECT pg_catalog.jsonb_build_object(
      'reconciliation',pg_catalog.to_jsonb(r)||pg_catalog.jsonb_build_object(
        'functional_currency',cfg.functional_currency,
        'native_currency',r.currency,
        'ledger_opening_native',r.ledger_opening_balance,
        'ledger_closing_native',r.ledger_closing_balance,
        'ledger_opening_functional',r.functional_ledger_opening_balance,
        'ledger_closing_functional',r.functional_ledger_closing_balance),
      'account',pg_catalog.to_jsonb(ra)||pg_catalog.jsonb_build_object(
        'ledger_account_code',la.account_code,'ledger_account_name',la.account_name,
        'ledger_currency',la.currency_code),
      'statement',pg_catalog.to_jsonb(s),
      'statement_lines',COALESCE((SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(sl)||pg_catalog.jsonb_build_object(
          'native_currency',s.currency,
          'matches',COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(m)||pg_catalog.jsonb_build_object(
            'native_currency',m.currency,'functional_equivalent',m.functional_matched_amount,
            'journal_line',pg_catalog.jsonb_build_object('debit_functional',jl.debit_amount,
              'credit_functional',jl.credit_amount,'debit_native',jl.account_debit_amount,
              'credit_native',jl.account_credit_amount,'native_currency',jl.account_currency)))
            FROM public.accounting_reconciliation_matches m
            JOIN public.accounting_journal_lines jl ON jl.church_id=m.church_id AND jl.id=m.journal_line_id
           WHERE m.church_id=sl.church_id AND m.reconciliation_id=r.id AND m.statement_line_id=sl.id), '[]'::jsonb))
        ORDER BY sl.line_number) FROM public.accounting_reconciliation_statement_lines sl
        WHERE sl.church_id=r.church_id AND sl.statement_id=s.id), '[]'::jsonb)
    ) INTO v_result
    FROM public.accounting_reconciliations r
    JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
    JOIN public.accounting_accounts la ON la.church_id=ra.church_id AND la.id=ra.ledger_account_id
    JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
    JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
    WHERE r.church_id=v_church_id AND r.id=p_reconciliation_id;
    RETURN v_result;
END;
$function$
;

ALTER FUNCTION public.accounting_get_reconciliation_detail_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_get_reconciliation_detail_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_get_reconciliation_detail_v2(uuid) TO authenticated;

-- accounting_list_reconciliation_candidate_lines(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliation_candidate_lines(p_reconciliation_id uuid)
 RETURNS TABLE(journal_line_id uuid, journal_id uuid, journal_number text, journal_date date, journal_description text, line_number integer, line_description text, debit_amount numeric, credit_amount numeric, matched_amount numeric, remaining_amount numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_church_id UUID;
    v_ledger_account_id UUID;
    v_statement_end DATE;
BEGIN
    IF auth.uid() IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id, a.ledger_account_id, s.statement_end_date
      INTO v_church_id, v_ledger_account_id, v_statement_end
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.id = p_reconciliation_id;

    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;
    IF NOT (
        public.has_church_financial_permission(v_church_id, 'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(v_church_id, 'accounting.reconciliation.approve')
    ) THEN
        RAISE EXCEPTION 'Reconciliation management or approval permission is required to view unmatched ledger candidates' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT jl.id,
           j.id,
           j.journal_number,
           j.journal_date,
           j.description,
           jl.line_number,
           jl.line_description,
           jl.debit_amount,
           jl.credit_amount,
           COALESCE(match_totals.matched_amount, 0)::NUMERIC(20,4),
           (CASE WHEN jl.debit_amount > 0 THEN jl.debit_amount ELSE jl.credit_amount END
              - COALESCE(match_totals.matched_amount, 0))::NUMERIC(20,4)
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j
        ON j.church_id = jl.church_id AND j.id = jl.journal_id
      LEFT JOIN LATERAL (
          SELECT pg_catalog.sum(m.matched_amount) AS matched_amount
            FROM public.accounting_reconciliation_matches m
            JOIN public.accounting_reconciliations mr
              ON mr.church_id = m.church_id AND mr.id = m.reconciliation_id
           WHERE m.church_id = jl.church_id
             AND m.journal_line_id = jl.id
             AND mr.status <> 'cancelled'
      ) match_totals ON TRUE
     WHERE jl.church_id = v_church_id
       AND jl.account_id = v_ledger_account_id
       AND j.status IN ('posted', 'reversed')
       AND j.journal_date <= v_statement_end
       AND (CASE WHEN jl.debit_amount > 0 THEN jl.debit_amount ELSE jl.credit_amount END)
             > COALESCE(match_totals.matched_amount, 0)
     ORDER BY j.journal_date DESC, j.journal_number DESC, jl.line_number
     LIMIT 1000;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliation_candidate_lines(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliation_candidate_lines(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliation_candidate_lines(uuid) TO authenticated;

-- accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer, p_offset integer)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer DEFAULT 500, p_offset integer DEFAULT 0)
 RETURNS TABLE(journal_line_id uuid, journal_id uuid, journal_number text, journal_date date, journal_description text, line_number integer, line_description text, native_currency text, account_debit_amount numeric, account_credit_amount numeric, functional_currency text, debit_amount_functional numeric, credit_amount_functional numeric, movement_basis text, matched_amount_native numeric, remaining_amount_native numeric, candidate_total_count bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_church_id uuid; v_account_id uuid; v_ledger_id uuid; v_start date; v_end date; v_has_prior boolean;
BEGIN
    IF auth.uid() IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id,r.reconciliation_account_id,ra.ledger_account_id,s.statement_start_date,s.statement_end_date
      INTO v_church_id,v_account_id,v_ledger_id,v_start,v_end
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 1000
       OR p_offset IS NULL OR p_offset NOT BETWEEN 0 AND 1000000 THEN
      RAISE EXCEPTION 'Candidate page limit must be 1–1,000 and offset 0–1,000,000.' USING ERRCODE='22023';
    END IF;
    IF NOT (public.has_church_financial_permission(v_church_id,'accounting.reconciliation.read')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.approve')) THEN
      RAISE EXCEPTION 'Reconciliation read permission is required.' USING ERRCODE='42501';
    END IF;
    SELECT EXISTS(SELECT 1 FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements ps ON ps.church_id=pr.church_id AND ps.id=pr.statement_id
      WHERE pr.church_id=v_church_id AND pr.reconciliation_account_id=v_account_id
        AND pr.status='completed' AND ps.statement_end_date=v_start-1) INTO v_has_prior;
    RETURN QUERY
    SELECT jl.id,j.id,j.journal_number,j.journal_date,j.description,jl.line_number,jl.line_description,
           jl.account_currency,jl.account_debit_amount,jl.account_credit_amount,
           j.functional_currency,jl.debit_amount,jl.credit_amount,jl.account_movement_basis,
           COALESCE(public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id),0)::numeric(20,4),
           (pg_catalog.abs(jl.account_debit_amount-jl.account_credit_amount)
             -COALESCE(public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id),0))::numeric(20,4),
           pg_catalog.count(*) OVER()::bigint
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
     WHERE jl.church_id=v_church_id AND jl.account_id=v_ledger_id
       AND j.status IN ('posted','reversed') AND j.journal_date<=v_end
       AND (j.journal_date>=v_start OR v_has_prior IS TRUE OR EXISTS(
            SELECT 1 FROM public.accounting_reconciliation_statement_lines opening_sl
            JOIN public.accounting_reconciliations opening_r
              ON opening_r.church_id=v_church_id AND opening_r.id=p_reconciliation_id
            WHERE opening_sl.church_id=v_church_id AND opening_sl.statement_id=opening_r.statement_id
              AND opening_sl.is_opening_balance IS TRUE))
       AND jl.account_movement_basis<>'fx_revaluation'
       AND (jl.account_debit_amount>0 OR jl.account_credit_amount>0)
       AND pg_catalog.abs(jl.account_debit_amount-jl.account_credit_amount)
          >COALESCE(public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id),0)
     ORDER BY j.journal_date DESC,j.journal_number DESC,jl.line_number,jl.id
     LIMIT p_limit OFFSET p_offset;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(uuid, integer, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(uuid, integer, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(uuid, integer, integer) TO authenticated;

-- accounting_list_reconciliations_v2(p_church_id uuid, p_limit integer)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliations_v2(p_church_id uuid, p_limit integer DEFAULT 100)
 RETURNS TABLE(reconciliation_id uuid, reconciliation_account_id uuid, statement_id uuid, statement_start_date date, statement_end_date date, account_display_name text, native_currency text, functional_currency text, status text, statement_opening_native numeric, statement_closing_native numeric, ledger_opening_native numeric, ledger_closing_native numeric, ledger_opening_functional numeric, ledger_closing_functional numeric, prepared_by uuid, submitted_by uuid, approved_by uuid, completed_by uuid, prepared_at timestamp with time zone, submitted_at timestamp with time zone, approved_at timestamp with time zone, completed_at timestamp with time zone)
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
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Limit must be from 1 to 500.' USING ERRCODE='22023'; END IF;
    RETURN QUERY
    SELECT r.id,r.reconciliation_account_id,r.statement_id,s.statement_start_date,s.statement_end_date,
           ra.display_name,r.currency,st.functional_currency,r.status,
           r.statement_opening_balance,r.statement_closing_balance,r.ledger_opening_balance,r.ledger_closing_balance,
           r.functional_ledger_opening_balance,r.functional_ledger_closing_balance,
           r.prepared_by,r.submitted_by,r.approved_by,r.completed_by,
           r.prepared_at,r.submitted_at,r.approved_at,r.completed_at
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings st ON st.church_id=r.church_id
     WHERE r.church_id=p_church_id
     ORDER BY r.prepared_at DESC
     LIMIT p_limit;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliations_v2(uuid, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliations_v2(uuid, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliations_v2(uuid, integer) TO authenticated;

-- accounting_match_reconciliation_line(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_match_reconciliation_line(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_statement_id UUID;
    v_ledger_account_id UUID;
    v_statement_start DATE;
    v_statement_end DATE;
    v_statement_kind TEXT;
    v_currency TEXT;
    v_has_prior_completed BOOLEAN := FALSE;
    v_statement_line_amount NUMERIC(20,4);
    v_direction TEXT;
    v_statement_line_date DATE;
    v_is_opening_balance BOOLEAN;
    v_journal_account_id UUID;
    v_debit_amount NUMERIC(20,4);
    v_credit_amount NUMERIC(20,4);
    v_journal_status TEXT;
    v_journal_date DATE;
    v_line_capacity NUMERIC(20,4);
    v_statement_matched NUMERIC(20,4);
    v_journal_matched NUMERIC(20,4);
    v_match_id UUID;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL OR p_statement_line_id IS NULL
       OR p_journal_line_id IS NULL OR p_matched_amount IS NULL OR p_matched_amount <= 0 THEN
        RAISE EXCEPTION 'Authentication, reconciliation, both lines, and a positive matched amount are required' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT r.status, r.statement_id, a.ledger_account_id,
           s.statement_start_date, s.statement_end_date, a.account_kind, a.currency
      INTO v_status, v_statement_id, v_ledger_account_id,
           v_statement_start, v_statement_end, v_statement_kind, v_currency
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE OF r;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Matches can only be changed on a draft or returned reconciliation' USING ERRCODE = '55000';
    END IF;
    IF v_statement_kind = 'cash' THEN
        RAISE EXCEPTION 'Cash-count reconciliations do not use statement-line matching' USING ERRCODE = '22023';
    END IF;

    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = (
               SELECT r.reconciliation_account_id
                 FROM public.accounting_reconciliations r
                WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
           )
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date = v_statement_start - 1
    ) INTO v_has_prior_completed;

    SELECT l.amount, l.direction, l.transaction_date, l.is_opening_balance
      INTO v_statement_line_amount, v_direction, v_statement_line_date, v_is_opening_balance
      FROM public.accounting_reconciliation_statement_lines l
     WHERE l.church_id = v_church_id
       AND l.statement_id = v_statement_id
       AND l.id = p_statement_line_id
     FOR UPDATE;

    IF NOT FOUND THEN RAISE EXCEPTION 'Statement line does not belong to this reconciliation statement' USING ERRCODE = '23514'; END IF;

    SELECT jl.account_id, jl.debit_amount, jl.credit_amount,
           j.status, j.journal_date
      INTO v_journal_account_id, v_debit_amount, v_credit_amount,
           v_journal_status, v_journal_date
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j
        ON j.church_id = jl.church_id AND j.id = jl.journal_id
     WHERE jl.church_id = v_church_id AND jl.id = p_journal_line_id
     FOR UPDATE OF jl, j;

    IF NOT FOUND OR v_journal_status NOT IN ('posted', 'reversed') THEN
        RAISE EXCEPTION 'Only a line from a posted ledger journal can be matched' USING ERRCODE = '23514';
    END IF;
    IF v_journal_account_id IS DISTINCT FROM v_ledger_account_id THEN
        RAISE EXCEPTION 'Journal line belongs to a different ledger account' USING ERRCODE = '23514';
    END IF;
    IF (v_is_opening_balance IS TRUE
            AND (v_statement_line_date <> (v_statement_start - 1)
                 OR v_journal_date > v_statement_line_date))
       OR (v_is_opening_balance IS NOT TRUE
            AND (v_statement_line_date < v_statement_start
                 OR v_statement_line_date > v_statement_end
                 OR v_journal_date > v_statement_end
                 OR (v_journal_date < v_statement_start AND v_has_prior_completed IS NOT TRUE))) THEN
        RAISE EXCEPTION 'The opening balance may match a pre-period journal line. Ordinary statement lines must be in-period; older ledger lines may be matched only after the preceding reconciliation has been completed.' USING ERRCODE = '23514';
    END IF;

    IF (v_direction = 'credit' AND NOT (v_debit_amount > 0 AND v_credit_amount = 0))
       OR (v_direction = 'debit' AND NOT (v_credit_amount > 0 AND v_debit_amount = 0)) THEN
        RAISE EXCEPTION 'Statement direction does not match the ledger journal line side' USING ERRCODE = '23514';
    END IF;

    IF p_matched_amount <> pg_catalog.round(p_matched_amount, 4)
       OR (v_currency = 'UGX' AND p_matched_amount <> pg_catalog.trunc(p_matched_amount))
       OR (v_currency = 'USD' AND p_matched_amount <> pg_catalog.round(p_matched_amount, 2)) THEN
        RAISE EXCEPTION 'Matched amount uses an invalid precision for currency %', v_currency USING ERRCODE = '22023';
    END IF;

    v_line_capacity := CASE WHEN v_debit_amount > 0 THEN v_debit_amount ELSE v_credit_amount END;

    IF EXISTS (
        SELECT 1 FROM public.accounting_reconciliation_matches m
        WHERE m.church_id = v_church_id
          AND m.reconciliation_id = p_reconciliation_id
          AND m.statement_line_id = p_statement_line_id
          AND m.journal_line_id = p_journal_line_id
    ) THEN
        RAISE EXCEPTION 'These two lines are already matched; remove the existing match before replacing it' USING ERRCODE = '23505';
    END IF;

    SELECT COALESCE(pg_catalog.sum(m.matched_amount), 0)
      INTO v_statement_matched
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r
        ON r.church_id = m.church_id AND r.id = m.reconciliation_id
     WHERE m.church_id = v_church_id
       AND m.statement_line_id = p_statement_line_id
       AND r.status <> 'cancelled';

    SELECT COALESCE(pg_catalog.sum(m.matched_amount), 0)
      INTO v_journal_matched
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r
        ON r.church_id = m.church_id AND r.id = m.reconciliation_id
     WHERE m.church_id = v_church_id
       AND m.journal_line_id = p_journal_line_id
       AND r.status <> 'cancelled';

    IF v_statement_matched + p_matched_amount > v_statement_line_amount
       OR v_journal_matched + p_matched_amount > v_line_capacity THEN
        RAISE EXCEPTION 'Matched amount exceeds the remaining amount on the statement or journal line' USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_reconciliation_matches (
        church_id, reconciliation_id, statement_line_id, journal_line_id,
        matched_amount, matched_by
    ) VALUES (
        v_church_id, p_reconciliation_id, p_statement_line_id, p_journal_line_id,
        p_matched_amount, v_actor
    ) RETURNING id INTO v_match_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_match_created', 'reconciliation_match', v_match_id,
        'Statement line matched to a posted ledger journal line.',
        pg_catalog.jsonb_build_object(
            'reconciliation_id', p_reconciliation_id,
            'statement_line_id', p_statement_line_id,
            'journal_line_id', p_journal_line_id,
            'matched_amount', p_matched_amount
        )
    );

    RETURN v_match_id;
END;
$function$
;

ALTER FUNCTION public.accounting_match_reconciliation_line(uuid, uuid, uuid, numeric) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_match_reconciliation_line(uuid, uuid, uuid, numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_match_reconciliation_line(uuid, uuid, uuid, numeric) TO authenticated;

-- accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_ledger uuid; v_status text;
    v_statement uuid; v_start date; v_end date; v_kind text; v_currency text; v_functional text;
    v_line_amount numeric(20,4); v_direction text; v_line_date date; v_opening boolean;
    v_native_debit numeric(20,4); v_native_credit numeric(20,4); v_functional_debit numeric(20,4); v_functional_credit numeric(20,4);
    v_movement text; v_journal_account uuid; v_journal_status text; v_journal_date date;
    v_capacity numeric(20,4); v_stmt_used numeric(20,4); v_journal_used numeric(20,4);
    v_minor smallint; v_functional_minor smallint; v_functional_equiv numeric(20,4); v_match_id uuid;
    v_prior boolean;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL OR p_statement_line_id IS NULL
       OR p_journal_line_id IS NULL OR p_matched_amount IS NULL OR p_matched_amount<=0
       OR p_matched_amount::text IN ('NaN','Infinity','-Infinity') THEN
      RAISE EXCEPTION 'Authentication, reconciliation, both lines, and a positive native matched amount are required.' USING ERRCODE='22023';
    END IF;
    SELECT r.church_id,r.reconciliation_account_id,r.status,r.statement_id,
           ra.ledger_account_id,ra.account_kind,ra.currency,cfg.functional_currency,
           s.statement_start_date,s.statement_end_date
      INTO v_church,v_account,v_status,v_statement,v_ledger,v_kind,v_currency,v_functional,v_start,v_end
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
     WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status INTO v_status FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status NOT IN ('draft','returned') THEN RAISE EXCEPTION 'Matches can only change on draft or returned reconciliations.' USING ERRCODE='55000'; END IF;
    IF v_kind='cash' THEN RAISE EXCEPTION 'Cash-count reconciliations do not use statement-line matching.' USING ERRCODE='22023'; END IF;

    SELECT sl.amount,sl.direction,sl.transaction_date,sl.is_opening_balance
      INTO v_line_amount,v_direction,v_line_date,v_opening
      FROM public.accounting_reconciliation_statement_lines sl
     WHERE sl.church_id=v_church AND sl.statement_id=v_statement AND sl.id=p_statement_line_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement line does not belong to this reconciliation.' USING ERRCODE='23514'; END IF;
    SELECT jl.account_id,jl.account_currency,jl.account_debit_amount,jl.account_credit_amount,
           jl.debit_amount,jl.credit_amount,jl.account_movement_basis,j.status,j.journal_date
      INTO v_journal_account,v_currency,v_native_debit,v_native_credit,
           v_functional_debit,v_functional_credit,v_movement,v_journal_status,v_journal_date
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
     WHERE jl.church_id=v_church AND jl.id=p_journal_line_id FOR UPDATE OF jl,j;
    IF NOT FOUND OR v_journal_status NOT IN ('posted','reversed') THEN
      RAISE EXCEPTION 'Only a posted/reversed journal movement may be matched.' USING ERRCODE='23514';
    END IF;
    IF v_journal_account IS DISTINCT FROM v_ledger THEN RAISE EXCEPTION 'Journal line belongs to a different ledger account.' USING ERRCODE='23514'; END IF;
    IF v_currency IS DISTINCT FROM (SELECT ra.currency FROM public.accounting_reconciliation_accounts ra WHERE ra.church_id=v_church AND ra.id=v_account) THEN
      RAISE EXCEPTION 'Journal line native currency does not match the reconciliation account.' USING ERRCODE='23514';
    END IF;
    IF v_movement='fx_revaluation' OR (v_native_debit=0 AND v_native_credit=0) THEN
      RAISE EXCEPTION 'FX revaluation-only lines have zero native movement and cannot match a statement transaction.' USING ERRCODE='23514';
    END IF;
    SELECT EXISTS(SELECT 1 FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements ps ON ps.church_id=pr.church_id AND ps.id=pr.statement_id
      WHERE pr.church_id=v_church AND pr.reconciliation_account_id=v_account
        AND pr.status='completed' AND ps.statement_end_date=v_start-1) INTO v_prior;
    IF (v_opening IS TRUE AND (v_line_date<>v_start-1 OR v_journal_date>v_line_date))
       OR (v_opening IS NOT TRUE AND (v_line_date<v_start OR v_line_date>v_end OR v_journal_date>v_end
           OR (v_journal_date<v_start AND v_prior IS NOT TRUE))) THEN
      RAISE EXCEPTION 'Opening balance can match a pre-period item one day before start; ordinary items must be in-period, except prior-period outstanding items from the contiguous completed history.' USING ERRCODE='23514';
    END IF;
    IF (v_direction='credit' AND NOT (v_native_debit>0 AND v_native_credit=0))
       OR (v_direction='debit' AND NOT (v_native_credit>0 AND v_native_debit=0)) THEN
      RAISE EXCEPTION 'Statement direction does not match the native ledger movement side.' USING ERRCODE='23514';
    END IF;
    v_minor:=public.accounting_currency_minor_unit(v_currency);
    v_functional_minor:=public.accounting_currency_minor_unit(v_functional);
    IF pg_catalog.round(p_matched_amount,v_minor)<>p_matched_amount THEN
      RAISE EXCEPTION 'Matched amount exceeds the % minor-unit precision.',v_currency USING ERRCODE='22023';
    END IF;
    v_capacity:=pg_catalog.abs(v_native_debit-v_native_credit);
    SELECT COALESCE(pg_catalog.sum(m.matched_amount),0)::numeric(20,4) INTO v_stmt_used
      FROM public.accounting_reconciliation_matches m
     WHERE m.church_id=v_church AND m.reconciliation_id=p_reconciliation_id AND m.statement_line_id=p_statement_line_id;
    v_journal_used:=public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,p_journal_line_id);
    IF v_stmt_used+p_matched_amount>v_line_amount OR v_journal_used+p_matched_amount>v_capacity THEN
      RAISE EXCEPTION 'Matched amount exceeds remaining statement-line or native journal-line capacity.' USING ERRCODE='23514';
    END IF;
    IF EXISTS(SELECT 1 FROM public.accounting_reconciliation_matches m
      WHERE m.church_id=v_church AND m.reconciliation_id=p_reconciliation_id
        AND m.statement_line_id=p_statement_line_id AND m.journal_line_id=p_journal_line_id) THEN
      RAISE EXCEPTION 'These two lines are already matched; remove the existing match before replacing it.' USING ERRCODE='23505';
    END IF;
    v_functional_equiv:=CASE WHEN v_native_debit>0
      THEN pg_catalog.round(v_functional_debit*(p_matched_amount/v_capacity),v_functional_minor)
      ELSE pg_catalog.round(v_functional_credit*(p_matched_amount/v_capacity),v_functional_minor) END;
    INSERT INTO public.accounting_reconciliation_matches(
      church_id,reconciliation_id,statement_line_id,journal_line_id,matched_amount,
      currency,functional_matched_amount,matched_by
    ) VALUES(v_church,p_reconciliation_id,p_statement_line_id,p_journal_line_id,
      p_matched_amount,v_currency,v_functional_equiv,v_actor) RETURNING id INTO v_match_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_match_created','reconciliation_match',v_match_id,
      'Native-currency statement amount matched to a posted native ledger movement.',
      pg_catalog.jsonb_build_object('reconciliation_id',p_reconciliation_id,'statement_line_id',p_statement_line_id,
        'journal_line_id',p_journal_line_id,'native_currency',v_currency,'matched_amount_native',p_matched_amount,
        'functional_currency',v_functional,'functional_matched_amount',v_functional_equiv,
        'native_line_capacity',v_capacity));
    RETURN v_match_id;
END;
$function$
;

ALTER FUNCTION public.accounting_match_reconciliation_line_v2(uuid, uuid, uuid, numeric) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_match_reconciliation_line_v2(uuid, uuid, uuid, numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_match_reconciliation_line_v2(uuid, uuid, uuid, numeric) TO authenticated;

-- accounting_reconciliation_functional_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_functional_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT COALESCE(pg_catalog.sum(jl.debit_amount-jl.credit_amount),0)::numeric(20,4)
    FROM public.accounting_journal_lines jl
    JOIN public.accounting_journals j
      ON j.church_id=jl.church_id AND j.id=jl.journal_id
    WHERE jl.church_id=p_church_id AND jl.account_id=p_ledger_account_id
      AND j.status IN ('posted','reversed')
      AND ((p_before_cutoff IS TRUE AND j.journal_date<p_cutoff_date)
        OR (p_before_cutoff IS FALSE AND j.journal_date<=p_cutoff_date));
$function$
;

ALTER FUNCTION public.accounting_reconciliation_functional_ledger_balance_v2(uuid, uuid, date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_functional_ledger_balance_v2(uuid, uuid, date, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_reconciliation_ledger_balance(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_ledger_balance(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT COALESCE(pg_catalog.sum(jl.debit_amount - jl.credit_amount), 0)::NUMERIC(20,4)
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j
        ON j.church_id = jl.church_id AND j.id = jl.journal_id
     WHERE jl.church_id = p_church_id
       AND jl.account_id = p_ledger_account_id
       AND j.status IN ('posted', 'reversed')
       AND ((p_before_cutoff IS TRUE AND j.journal_date < p_cutoff_date)
         OR (p_before_cutoff IS FALSE AND j.journal_date <= p_cutoff_date));
$function$
;

ALTER FUNCTION public.accounting_reconciliation_ledger_balance(uuid, uuid, date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_ledger_balance(uuid, uuid, date, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_reconciliation_native_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_native_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT COALESCE(pg_catalog.sum(jl.account_debit_amount-jl.account_credit_amount),0)::numeric(20,4)
    FROM public.accounting_journal_lines jl
    JOIN public.accounting_journals j
      ON j.church_id=jl.church_id AND j.id=jl.journal_id
    WHERE jl.church_id=p_church_id AND jl.account_id=p_ledger_account_id
      AND j.status IN ('posted','reversed')
      AND ((p_before_cutoff IS TRUE AND j.journal_date<p_cutoff_date)
        OR (p_before_cutoff IS FALSE AND j.journal_date<=p_cutoff_date));
$function$
;

ALTER FUNCTION public.accounting_reconciliation_native_ledger_balance_v2(uuid, uuid, date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_native_ledger_balance_v2(uuid, uuid, date, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_reconciliation_used_match_amount_v2(p_reconciliation_id uuid, p_journal_line_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id uuid, p_journal_line_id uuid)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_account_id uuid;
    v_statement_start date;
    v_total numeric(20,4);
BEGIN
    SELECT r.church_id,r.reconciliation_account_id,s.statement_start_date
      INTO v_church_id,v_account_id,v_statement_start
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE='P0002'; END IF;

    SELECT COALESCE(pg_catalog.sum(m.matched_amount),0)::numeric(20,4)
      INTO v_total
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations mr
        ON mr.church_id=m.church_id AND mr.id=m.reconciliation_id
      LEFT JOIN public.accounting_reconciliation_statements ms
        ON ms.church_id=mr.church_id AND ms.id=mr.statement_id
     WHERE m.church_id=v_church_id AND m.journal_line_id=p_journal_line_id
       AND (
          mr.id=p_reconciliation_id
          OR (mr.status='completed'
              AND mr.reconciliation_account_id=v_account_id
              AND ms.statement_end_date<v_statement_start)
       );
    RETURN v_total;
END;
$function$
;

ALTER FUNCTION public.accounting_reconciliation_used_match_amount_v2(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_used_match_amount_v2(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_return_reconciliation(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_return_reconciliation(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_prepared_by UUID;
    v_status TEXT;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Return reason must contain 10 to 500 characters' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.approve');

    SELECT r.status, r.prepared_by
      INTO v_status, v_prepared_by
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE;

    IF v_status <> 'submitted' THEN
        RAISE EXCEPTION 'Only submitted reconciliations can be returned' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by = v_actor THEN
        RAISE EXCEPTION 'The preparer cannot return their own reconciliation' USING ERRCODE = '42501';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'returned',
           return_reason = pg_catalog.btrim(p_reason),
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_returned', 'reconciliation', p_reconciliation_id,
        'Reconciliation returned to its preparer for correction.',
        pg_catalog.jsonb_build_object('reason', pg_catalog.btrim(p_reason))
    );
END;
$function$
;

ALTER FUNCTION public.accounting_return_reconciliation(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_return_reconciliation(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_return_reconciliation(uuid, text) TO authenticated;

-- accounting_return_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_return_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_prepared uuid; v_submitted uuid;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
      RAISE EXCEPTION 'Return reason must contain 10–500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.approve');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.prepared_by,r.submitted_by INTO v_status,v_prepared,v_submitted
      FROM public.accounting_reconciliations r WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status<>'submitted' THEN RAISE EXCEPTION 'Only a submitted reconciliation can be returned.' USING ERRCODE='55000'; END IF;
    IF v_actor=v_prepared OR v_actor=v_submitted THEN RAISE EXCEPTION 'The preparer/submitter cannot return their own reconciliation.' USING ERRCODE='42501'; END IF;
    UPDATE public.accounting_reconciliations
       SET status='returned',return_reason=pg_catalog.btrim(p_reason),updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_returned','reconciliation',p_reconciliation_id,
      'Submitted reconciliation returned to the preparer for correction.',
      pg_catalog.jsonb_build_object('reason',pg_catalog.btrim(p_reason),'submitted_by',v_submitted,'prepared_by',v_prepared));
END;
$function$
;

ALTER FUNCTION public.accounting_return_reconciliation_v2(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_return_reconciliation_v2(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_return_reconciliation_v2(uuid, text) TO authenticated;

-- accounting_submit_reconciliation(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_submit_reconciliation(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_prepared_by UUID;
    v_statement_id UUID;
    v_account_id UUID;
    v_ledger_account_id UUID;
    v_account_kind TEXT;
    v_statement_type TEXT;
    v_start_date DATE;
    v_end_date DATE;
    v_statement_opening NUMERIC(20,4);
    v_statement_closing NUMERIC(20,4);
    v_has_prior_completed BOOLEAN := FALSE;
    v_ledger_opening NUMERIC(20,4);
    v_ledger_closing NUMERIC(20,4);
    v_outstanding_ledger_balance NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT r.status, r.prepared_by, r.statement_id, r.reconciliation_account_id,
           a.ledger_account_id, a.account_kind, s.statement_type,
           s.statement_start_date, s.statement_end_date, s.opening_balance, s.closing_balance
      INTO v_status, v_prepared_by, v_statement_id, v_account_id,
           v_ledger_account_id, v_account_kind, v_statement_type,
           v_start_date, v_end_date, v_statement_opening, v_statement_closing
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE OF r, s;

    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = v_account_id
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date = v_start_date - 1
    ) INTO v_has_prior_completed;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Only a draft or returned reconciliation can be submitted' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by IS DISTINCT FROM v_actor THEN
        RAISE EXCEPTION 'Only the reconciliation preparer may submit this reconciliation' USING ERRCODE = '42501';
    END IF;

    IF v_statement_type IN ('bank_statement', 'mobile_money_statement') THEN
        IF EXISTS (
            SELECT 1
              FROM public.accounting_reconciliation_statement_lines sl
              LEFT JOIN public.accounting_reconciliation_matches m
                ON m.church_id = sl.church_id
               AND m.statement_line_id = sl.id
               AND m.reconciliation_id = p_reconciliation_id
             WHERE sl.church_id = v_church_id AND sl.statement_id = v_statement_id
             GROUP BY sl.id, sl.amount
            HAVING COALESCE(pg_catalog.sum(m.matched_amount), 0) <> sl.amount
        ) THEN
            RAISE EXCEPTION 'Every bank/mobile-money statement line must be fully matched before submission. Record missing ledger transactions first.' USING ERRCODE = '23514';
        END IF;
    END IF;

    v_ledger_opening := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_start_date, TRUE
    );
    v_ledger_closing := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_end_date, FALSE
    );

    IF v_account_kind IN ('bank', 'mobile_money') THEN
        SELECT COALESCE(pg_catalog.sum(
            CASE WHEN jl.debit_amount > 0
                 THEN jl.debit_amount - COALESCE(used_matches.matched_amount, 0)
                 ELSE -(jl.credit_amount - COALESCE(used_matches.matched_amount, 0))
            END
        ), 0)::NUMERIC(20,4)
          INTO v_outstanding_ledger_balance
          FROM public.accounting_journal_lines jl
          JOIN public.accounting_journals j
            ON j.church_id = jl.church_id AND j.id = jl.journal_id
          LEFT JOIN (
              SELECT m.church_id, m.journal_line_id,
                     pg_catalog.sum(m.matched_amount) AS matched_amount
                FROM public.accounting_reconciliation_matches m
                JOIN public.accounting_reconciliations mr
                  ON mr.church_id = m.church_id AND mr.id = m.reconciliation_id
               WHERE m.church_id = v_church_id
                 AND mr.status <> 'cancelled'
               GROUP BY m.church_id, m.journal_line_id
          ) used_matches
            ON used_matches.church_id = jl.church_id
           AND used_matches.journal_line_id = jl.id
         WHERE jl.church_id = v_church_id
           AND jl.account_id = v_ledger_account_id
           AND j.status IN ('posted', 'reversed')
           AND j.journal_date <= v_end_date;

        IF (v_ledger_closing - v_statement_closing)
             IS DISTINCT FROM v_outstanding_ledger_balance THEN
            RAISE EXCEPTION 'Closing ledger-to-bank difference (%) must equal the signed net of outstanding ledger items (%). Investigate missing, duplicated, or incorrectly matched entries before submission.',
                (v_ledger_closing - v_statement_closing), v_outstanding_ledger_balance
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF v_account_kind IN ('bank', 'mobile_money')
       AND v_has_prior_completed IS NOT TRUE
       AND v_ledger_opening IS DISTINCT FROM v_statement_opening THEN
        RAISE EXCEPTION 'The first reconciliation must start with matching posted-ledger and bank/mobile statement opening balances (ledger %, statement %). Correct the opening journal or choose the proper first statement period before submission.',
            v_ledger_opening, v_statement_opening USING ERRCODE = '23514';
    END IF;

    IF v_account_kind = 'cash' AND v_ledger_closing <> v_statement_closing THEN
        RAISE EXCEPTION 'Cash count (%) does not equal the posted ledger closing balance (%). Post and approve an adjustment journal, then recount.',
            v_statement_closing, v_ledger_closing USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'submitted',
           submitted_by = v_actor,
           submitted_at = pg_catalog.clock_timestamp(),
           ledger_opening_balance = v_ledger_opening,
           ledger_closing_balance = v_ledger_closing,
           return_reason = NULL,
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_submitted', 'reconciliation', p_reconciliation_id,
        'Reconciliation submitted for independent approval.',
        pg_catalog.jsonb_build_object(
            'statement_id', v_statement_id,
            'statement_type', v_statement_type,
            'ledger_opening_balance', v_ledger_opening,
            'statement_opening_balance', v_statement_opening,
            'opening_difference', v_ledger_opening - v_statement_opening,
            'ledger_closing_balance', v_ledger_closing,
            'statement_closing_balance', v_statement_closing,
            'closing_difference', v_ledger_closing - v_statement_closing,
            'net_outstanding_ledger_balance', v_outstanding_ledger_balance
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_submit_reconciliation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_reconciliation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_reconciliation(uuid) TO authenticated;

-- accounting_submit_reconciliation_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_submit_reconciliation_v2(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_prepared uuid;
    v_statement uuid; v_ledger uuid; v_kind text; v_type text; v_currency text; v_functional text;
    v_start date; v_end date; v_statement_open numeric(20,4); v_statement_close numeric(20,4);
    v_open_native numeric(20,4); v_close_native numeric(20,4);
    v_open_functional numeric(20,4); v_close_functional numeric(20,4);
    v_outstanding numeric(20,4):=0; v_prior_end date; v_prior_close numeric(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.prepared_by,r.statement_id,r.reconciliation_account_id,ra.ledger_account_id,
           ra.account_kind,ra.currency,s.statement_type,s.statement_start_date,s.statement_end_date,
           s.opening_balance,s.closing_balance,cfg.functional_currency
      INTO v_status,v_prepared,v_statement,v_account,v_ledger,v_kind,v_currency,v_type,
           v_start,v_end,v_statement_open,v_statement_close,v_functional
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE OF r,s;
    IF v_status NOT IN ('draft','returned') THEN RAISE EXCEPTION 'Only a draft or returned reconciliation can be submitted.' USING ERRCODE='55000'; END IF;
    IF v_prepared IS DISTINCT FROM v_actor THEN RAISE EXCEPTION 'Only the preparer may submit this reconciliation.' USING ERRCODE='42501'; END IF;

    IF v_type IN ('bank_statement','mobile_money_statement') AND EXISTS(
      SELECT 1 FROM public.accounting_reconciliation_statement_lines sl
      LEFT JOIN public.accounting_reconciliation_matches m
        ON m.church_id=sl.church_id AND m.reconciliation_id=p_reconciliation_id AND m.statement_line_id=sl.id
      WHERE sl.church_id=v_church AND sl.statement_id=v_statement
      GROUP BY sl.id,sl.amount
      HAVING COALESCE(pg_catalog.sum(m.matched_amount),0)<>sl.amount
    ) THEN
      RAISE EXCEPTION 'Every bank/mobile-money statement line, including any opening-balance line, must be fully matched before submission.' USING ERRCODE='23514';
    END IF;

    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements s ON s.church_id=pr.church_id AND s.id=pr.statement_id
     WHERE pr.church_id=v_church AND pr.reconciliation_account_id=v_account AND pr.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;

    v_open_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);
    v_open_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);

    IF v_kind IN ('bank','mobile_money') THEN
      IF v_prior_end IS NULL AND v_open_native IS DISTINCT FROM v_statement_open THEN
        RAISE EXCEPTION 'First statement opening balance (%) must agree with native ledger opening balance (%).',v_statement_open,v_open_native USING ERRCODE='23514';
      ELSIF v_prior_end IS NOT NULL AND (v_start<>v_prior_end+1 OR v_statement_open IS DISTINCT FROM v_prior_close
            OR v_open_native IS DISTINCT FROM v_statement_open) THEN
        RAISE EXCEPTION 'Statement opening balance must continue the last completed native statement and agree with the ledger.' USING ERRCODE='23514';
      END IF;

      SELECT COALESCE(pg_catalog.sum(
        CASE WHEN jl.account_debit_amount>0
          THEN jl.account_debit_amount-COALESCE(used.amount,0)
          ELSE -(jl.account_credit_amount-COALESCE(used.amount,0)) END
      ),0)::numeric(20,4)
      INTO v_outstanding
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
      LEFT JOIN LATERAL (
        SELECT public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id) AS amount
      ) used ON TRUE
      WHERE jl.church_id=v_church AND jl.account_id=v_ledger
        AND j.status IN ('posted','reversed') AND j.journal_date<=v_end
        AND jl.account_movement_basis<>'fx_revaluation'
        AND (jl.account_debit_amount>0 OR jl.account_credit_amount>0);
      IF (v_close_native-v_statement_close) IS DISTINCT FROM v_outstanding THEN
        RAISE EXCEPTION 'Native ledger closing difference (%) does not equal signed unmatched native ledger movements (%).',
          (v_close_native-v_statement_close),v_outstanding USING ERRCODE='23514';
      END IF;
    ELSIF v_kind='cash' AND v_close_native IS DISTINCT FROM v_statement_close THEN
      RAISE EXCEPTION 'Physical cash count (%) does not equal native ledger closing balance (%).',v_statement_close,v_close_native USING ERRCODE='23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status='submitted',submitted_by=v_actor,submitted_at=pg_catalog.clock_timestamp(),
           ledger_opening_balance=v_open_native,ledger_closing_balance=v_close_native,
           functional_ledger_opening_balance=v_open_functional,
           functional_ledger_closing_balance=v_close_functional,
           return_reason=NULL,updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_submitted','reconciliation',p_reconciliation_id,
      'Native-currency reconciliation submitted for independent approval.',
      pg_catalog.jsonb_build_object('statement_id',v_statement,'native_currency',v_currency,
        'functional_currency',v_functional,'statement_opening_native',v_statement_open,
        'statement_closing_native',v_statement_close,'ledger_opening_native',v_open_native,
        'ledger_closing_native',v_close_native,'ledger_opening_functional',v_open_functional,
        'ledger_closing_functional',v_close_functional,'signed_unmatched_native_movements',v_outstanding,
        'closing_native_difference',v_close_native-v_statement_close));
END;
$function$
;

ALTER FUNCTION public.accounting_submit_reconciliation_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_reconciliation_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_reconciliation_v2(uuid) TO authenticated;

-- accounting_unmatch_reconciliation_line(p_match_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_unmatch_reconciliation_line(p_match_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_reconciliation_id UUID;
    v_status TEXT;
    v_statement_line_id UUID;
    v_journal_line_id UUID;
    v_amount NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_match_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and match are required' USING ERRCODE = '42501';
    END IF;

    SELECT m.church_id INTO v_church_id
      FROM public.accounting_reconciliation_matches m
     WHERE m.id = p_match_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation match was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT m.reconciliation_id, m.statement_line_id, m.journal_line_id, m.matched_amount
      INTO v_reconciliation_id, v_statement_line_id, v_journal_line_id, v_amount
      FROM public.accounting_reconciliation_matches m
     WHERE m.church_id = v_church_id AND m.id = p_match_id
     FOR UPDATE;

    SELECT r.status INTO v_status
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = v_reconciliation_id
     FOR UPDATE;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Matches can only be removed from a draft or returned reconciliation' USING ERRCODE = '55000';
    END IF;

    DELETE FROM public.accounting_reconciliation_matches
     WHERE church_id = v_church_id AND id = p_match_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_match_removed', 'reconciliation_match', p_match_id,
        'Statement-to-ledger match removed from an editable reconciliation.',
        pg_catalog.jsonb_build_object(
            'reconciliation_id', v_reconciliation_id,
            'statement_line_id', v_statement_line_id,
            'journal_line_id', v_journal_line_id,
            'matched_amount', v_amount
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_unmatch_reconciliation_line(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_unmatch_reconciliation_line(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_unmatch_reconciliation_line(uuid) TO authenticated;

-- accounting_unmatch_reconciliation_line_v2(p_match_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_unmatch_reconciliation_line_v2(p_match_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_rec uuid; v_status text;
        v_stmt_line uuid; v_journal_line uuid; v_amount numeric(20,4); v_currency text; v_functional numeric(20,4);
BEGIN
    IF v_actor IS NULL OR p_match_id IS NULL THEN RAISE EXCEPTION 'Authentication and match are required.' USING ERRCODE='42501'; END IF;
    SELECT m.church_id,r.reconciliation_account_id INTO v_church,v_account
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r ON r.church_id=m.church_id AND r.id=m.reconciliation_id
     WHERE m.id=p_match_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation match was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT m.reconciliation_id,m.statement_line_id,m.journal_line_id,m.matched_amount,m.currency,
           m.functional_matched_amount,r.status
      INTO v_rec,v_stmt_line,v_journal_line,v_amount,v_currency,v_functional,v_status
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r ON r.church_id=m.church_id AND r.id=m.reconciliation_id
     WHERE m.church_id=v_church AND m.id=p_match_id FOR UPDATE OF m,r;
    IF v_status NOT IN ('draft','returned') THEN RAISE EXCEPTION 'Matches can only be removed from draft or returned reconciliations.' USING ERRCODE='55000'; END IF;
    DELETE FROM public.accounting_reconciliation_matches WHERE church_id=v_church AND id=p_match_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_match_removed','reconciliation_match',p_match_id,
      'Native-currency statement-to-ledger match removed from an editable reconciliation.',
      pg_catalog.jsonb_build_object('reconciliation_id',v_rec,'statement_line_id',v_stmt_line,
        'journal_line_id',v_journal_line,'native_currency',v_currency,
        'matched_amount_native',v_amount,'functional_matched_amount',v_functional));
END;
$function$
;

ALTER FUNCTION public.accounting_unmatch_reconciliation_line_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_unmatch_reconciliation_line_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_unmatch_reconciliation_line_v2(uuid) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15c-fiscal-close-and-fund-mapping-functions-reference.sql
-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_assert_period_close_ready(p_church_id uuid, p_period_id uuid, p_period_start date, p_period_end date, p_functional_currency text, p_timezone_name text, p_excluded_journal_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_assert_period_close_ready(p_church_id uuid, p_period_id uuid, p_period_start date, p_period_end date, p_functional_currency text, p_timezone_name text, p_excluded_journal_id uuid DEFAULT NULL::uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = p_church_id
           AND j.period_id = p_period_id
           AND j.status IN ('draft','submitted','approved')
           AND (p_excluded_journal_id IS NULL OR j.id <> p_excluded_journal_id)
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: draft, submitted or approved journals remain unresolved.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.church_id = p_church_id
           AND COALESCE(
               (e.source_event_at AT TIME ZONE p_timezone_name)::DATE,
               (e.created_at AT TIME ZONE p_timezone_name)::DATE
           ) BETWEEN p_period_start AND p_period_end
           AND e.status IN ('requires_review','journal_created')
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: unresolved accounting source events remain.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_accounts ra
         WHERE ra.church_id = p_church_id
           AND ra.is_active IS TRUE
           AND NOT EXISTS (
               SELECT 1
                 FROM public.accounting_reconciliations r
                 JOIN public.accounting_reconciliation_statements st
                   ON st.church_id = r.church_id
                  AND st.id = r.statement_id
                WHERE r.church_id = p_church_id
                  AND r.reconciliation_account_id = ra.id
                  AND r.status = 'completed'
                  AND st.status = 'reconciled'
                  AND st.statement_start_date <= p_period_end
                  AND st.statement_end_date >= p_period_end
           )
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: every active reconciliation account needs a completed reconciliation statement covering the period end date.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id = p_church_id
           AND p.currency_code <> p_functional_currency
           AND p.native_balance <> 0
    ) AND NOT EXISTS (
        SELECT 1
          FROM public.accounting_fx_valuation_runs vr
         WHERE vr.church_id = p_church_id
           AND vr.accounting_period_id = p_period_id
           AND vr.status IN ('posted','no_adjustment')
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: foreign-currency monetary positions require a completed period-end FX valuation.'
            USING ERRCODE = '23514';
    END IF;
END;
$function$
;

ALTER FUNCTION public.accounting_assert_period_close_ready(uuid, uuid, date, date, text, text, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_assert_period_close_ready(uuid, uuid, date, date, text, text, uuid) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_close_period(p_period_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_close_period(p_period_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_start DATE;
    v_end DATE;
    v_status TEXT;
    v_timezone TEXT;
    v_currency TEXT;
    v_local_today DATE;
BEGIN
    IF v_actor IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and period are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Close reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id, p.start_date, p.end_date, p.status
      INTO v_church_id, v_start, v_end, v_status
      FROM public.accounting_periods p
     WHERE p.id = p_period_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting period was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_church_id::TEXT, 0)
    );
    PERFORM public.assert_church_accounting_permission(
        v_church_id, 'accounting.periods.manage'
    );

    IF v_status <> 'open' THEN
        RAISE EXCEPTION 'Only an open accounting period can be closed.'
            USING ERRCODE = '55000';
    END IF;

    SELECT s.functional_currency, s.timezone_name,
           pg_catalog.timezone(s.timezone_name, clock_timestamp())::DATE
      INTO v_currency, v_timezone, v_local_today
      FROM public.accounting_settings s
     WHERE s.church_id = v_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting settings were not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_end >= v_local_today THEN
        RAISE EXCEPTION 'A period can only be closed after its end date has fully elapsed in the church timezone.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = v_church_id
           AND fr.final_period_id = p_period_id
           AND fr.status = 'prepared'
    ) THEN
        RAISE EXCEPTION 'This is the final period of a prepared fiscal-year close; finalize it through the fiscal-year close workflow.'
            USING ERRCODE = '55000';
    END IF;

    PERFORM public.accounting_assert_period_close_ready(
        v_church_id, p_period_id, v_start, v_end,
        v_currency, v_timezone, NULL
    );

    UPDATE public.accounting_periods
       SET status = 'closed',
           closed_at = clock_timestamp(),
           closed_by = v_actor
     WHERE church_id = v_church_id
       AND id = p_period_id
       AND status = 'open';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Period state changed during close; retry after refreshing.'
            USING ERRCODE = '40001';
    END IF;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'accounting_period_closed',
        'accounting_period', p_period_id,
        'Accounting period closed after readiness checks passed.',
        pg_catalog.jsonb_build_object(
            'start_date', v_start,
            'end_date', v_end,
            'reason', btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_close_period(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_close_period(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_close_period(uuid, text) TO authenticated;

-- accounting_finalize_fiscal_year_close(p_close_run_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_finalize_fiscal_year_close(p_close_run_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_run RECORD;
    v_period_status TEXT;
    v_timezone TEXT;
    v_currency TEXT;
    v_local_today DATE;
    v_journal RECORD;
    v_opening_nonzero BOOLEAN;
    v_period_start DATE;
    v_month_count INTEGER;
BEGIN
    IF v_actor IS NULL OR p_close_run_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and fiscal-year close run are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Finalization reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT fr.*
      INTO v_run
      FROM public.accounting_fiscal_year_close_runs fr
     WHERE fr.id = p_close_run_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Fiscal-year close run was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_run.church_id::TEXT, 0)
    );
    PERFORM public.assert_church_accounting_permission(
        v_run.church_id, 'accounting.fiscal_year.close'
    );

    IF v_run.status <> 'prepared' THEN
        RAISE EXCEPTION 'Only a prepared fiscal-year close can be finalized.'
            USING ERRCODE = '55000';
    END IF;
    IF v_run.prepared_by = v_actor THEN
        RAISE EXCEPTION 'The fiscal-year close preparer cannot independently finalize the close.'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.timezone_name, s.functional_currency,
           pg_catalog.timezone(s.timezone_name, clock_timestamp())::DATE
      INTO v_timezone, v_currency, v_local_today
      FROM public.accounting_settings s
     WHERE s.church_id = v_run.church_id;

    IF NOT FOUND OR v_currency <> v_run.functional_currency THEN
        RAISE EXCEPTION 'Accounting settings are missing or the functional currency changed after preparation.'
            USING ERRCODE = '23514';
    END IF;
    IF v_run.fiscal_year_end >= v_local_today THEN
        RAISE EXCEPTION 'Fiscal year has not fully elapsed in the church timezone.'
            USING ERRCODE = '23514';
    END IF;

    SELECT p.status, p.start_date
      INTO v_period_status, v_period_start
      FROM public.accounting_periods p
     WHERE p.church_id = v_run.church_id
       AND p.id = v_run.final_period_id
     FOR UPDATE;

    IF NOT FOUND OR v_period_status <> 'open' THEN
        RAISE EXCEPTION 'The fiscal-year final period must remain open until this close is finalized.'
            USING ERRCODE = '23514';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_month_count
      FROM pg_catalog.generate_series(0, 11) AS gs(month_offset)
      JOIN public.accounting_periods p
        ON p.church_id = v_run.church_id
       AND p.period_type = 'monthly'
       AND p.start_date =
           (v_run.fiscal_year_start + pg_catalog.make_interval(months => gs.month_offset))::DATE
       AND p.end_date =
           (v_run.fiscal_year_start + pg_catalog.make_interval(months => gs.month_offset)
                                   + INTERVAL '1 month' - INTERVAL '1 day')::DATE
       AND p.status = CASE WHEN gs.month_offset = 11 THEN 'open' ELSE 'closed' END;

    IF v_month_count <> 12 THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: the 12 monthly periods are no longer in the required state (first 11 closed, final month open).'
            USING ERRCODE = '23514';
    END IF;

    IF v_run.journal_id IS NOT NULL THEN
        SELECT j.status, j.approved_by, j.created_by, j.posted_by,
               j.journal_date, j.period_id, j.source_type,
               j.functional_currency
          INTO v_journal
          FROM public.accounting_journals j
         WHERE j.church_id = v_run.church_id
           AND j.id = v_run.journal_id
         FOR UPDATE;

        IF NOT FOUND
           OR v_journal.status <> 'posted'
           OR v_journal.approved_by IS NULL
           OR v_journal.approved_by = v_journal.created_by
           OR v_journal.created_by <> v_run.prepared_by
           OR v_journal.source_type <> 'manual'
           OR v_journal.journal_date <> v_run.fiscal_year_end
           OR v_journal.period_id <> v_run.final_period_id
           OR v_journal.functional_currency <> v_run.functional_currency THEN
            RAISE EXCEPTION 'Fiscal-year closing journal must be posted through the standard independently approved manual-journal workflow.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    -- Re-run end-date readiness checks, excluding only the close journal
    -- associated with this run.
    PERFORM public.accounting_assert_period_close_ready(
        v_run.church_id,
        v_run.final_period_id,
        v_period_start,
        v_run.fiscal_year_end,
        v_run.functional_currency,
        v_timezone,
        v_run.journal_id
    );

    -- Recheck unresolved journals across the entire fiscal year.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = v_run.church_id
           AND j.journal_date BETWEEN v_run.fiscal_year_start AND v_run.fiscal_year_end
           AND j.status IN ('draft','submitted','approved')
           AND (v_run.journal_id IS NULL OR j.id <> v_run.journal_id)
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: unresolved journals remain in the fiscal year.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.church_id = v_run.church_id
           AND COALESCE(
               (e.source_event_at AT TIME ZONE v_timezone)::DATE,
               (e.created_at AT TIME ZONE v_timezone)::DATE
           ) BETWEEN v_run.fiscal_year_start AND v_run.fiscal_year_end
           AND e.status IN ('requires_review','journal_created')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: unresolved accounting source events were created or returned after preparation.'
            USING ERRCODE = '23514';
    END IF;

    -- Opening temporary-account balances must still be zero.
    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l
            ON l.church_id = j.church_id AND l.journal_id = j.id
          JOIN public.accounting_accounts a
            ON a.church_id = l.church_id AND a.id = l.account_id
         WHERE j.church_id = v_run.church_id
           AND j.journal_date < v_run.fiscal_year_start
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id, l.fund_id
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ) INTO v_opening_nonzero;

    IF v_opening_nonzero THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: prior-year income/expense opening balances are nonzero.'
            USING ERRCODE = '23514';
    END IF;

    -- After the closing journal posts, all income/expense balances for this
    -- fiscal year must net to zero by account and fund.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l
            ON l.church_id = j.church_id AND l.journal_id = j.id
          JOIN public.accounting_accounts a
            ON a.church_id = l.church_id AND a.id = l.account_id
         WHERE j.church_id = v_run.church_id
           AND j.journal_date BETWEEN v_run.fiscal_year_start AND v_run.fiscal_year_end
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id, l.fund_id
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: income/expense accounts still have nonzero balances after the closing journal.'
            USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_periods
       SET status = 'closed',
           closed_at = clock_timestamp(),
           closed_by = v_actor
     WHERE church_id = v_run.church_id
       AND id = v_run.final_period_id
       AND status = 'open';

    UPDATE public.accounting_fiscal_year_close_runs
       SET status = 'closed',
           closed_by = v_actor,
           closed_at = clock_timestamp(),
           updated_at = clock_timestamp()
     WHERE church_id = v_run.church_id
       AND id = p_close_run_id
       AND status = 'prepared';

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_run.church_id, v_actor, 'accounting_period_closed',
        'accounting_period', v_run.final_period_id,
        'Final fiscal-year accounting period closed after the approved closing journal was posted.',
        pg_catalog.jsonb_build_object(
            'fiscal_year_close_run_id', p_close_run_id,
            'fiscal_year_end', v_run.fiscal_year_end,
            'reason', btrim(p_reason)
        )
    );

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_run.church_id, v_actor, 'fiscal_year_closed',
        'fiscal_year_close', p_close_run_id,
        'Fiscal year closed after independent preparation, journal approval, posting and final readiness checks.',
        pg_catalog.jsonb_build_object(
            'fiscal_year_start', v_run.fiscal_year_start,
            'fiscal_year_end', v_run.fiscal_year_end,
            'final_period_id', v_run.final_period_id,
            'journal_id', v_run.journal_id,
            'prepared_by', v_run.prepared_by,
            'closed_by', v_actor,
            'reason', btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_finalize_fiscal_year_close(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_finalize_fiscal_year_close(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_finalize_fiscal_year_close(uuid, text) TO authenticated;

-- accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_start DATE := p_fiscal_year_start;
    v_end DATE;
    v_period_start DATE;
    v_final_period_id UUID;
    v_currency TEXT;
    v_timezone TEXT;
    v_start_month SMALLINT;
    v_local_today DATE;
    v_month_count INTEGER;
    v_opening_nonzero BOOLEAN;
    v_run_id UUID;
    v_journal_id UUID;
    v_line_count INTEGER;
    v_lines JSONB;
    v_description TEXT;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR v_start IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and fiscal-year start are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Preparation reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        p_church_id, 'accounting.fiscal_year.prepare'
    );
    PERFORM public.assert_church_accounting_permission(
        p_church_id, 'accounting.journals.create'
    );
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::TEXT, 0)
    );

    SELECT s.functional_currency, s.timezone_name, s.fiscal_year_start_month,
           pg_catalog.timezone(s.timezone_name, clock_timestamp())::DATE
      INTO v_currency, v_timezone, v_start_month, v_local_today
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id
       AND s.setup_completed_at IS NOT NULL
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Completed accounting setup is required before fiscal-year closing.'
            USING ERRCODE = '55000';
    END IF;

    IF EXTRACT(MONTH FROM v_start)::INTEGER <> v_start_month
       OR pg_catalog.date_trunc('month', v_start)::DATE <> v_start THEN
        RAISE EXCEPTION 'Fiscal-year start must be the first day of the configured fiscal-year start month.'
            USING ERRCODE = '22023';
    END IF;

    v_end := (v_start + INTERVAL '1 year' - INTERVAL '1 day')::DATE;

    IF v_end >= v_local_today THEN
        RAISE EXCEPTION 'A fiscal year can only be closed after its end date has fully elapsed in the church timezone.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = p_church_id
           AND fr.fiscal_year_start = v_start
    ) THEN
        RAISE EXCEPTION 'A fiscal-year close run already exists for this fiscal year; duplicate preparation is blocked.'
            USING ERRCODE = '23505';
    END IF;

    -- Require all 12 monthly periods, with the first 11 closed and the final
    -- month open so the standard journal workflow can post the close journal.
    SELECT pg_catalog.count(*)::INTEGER
      INTO v_month_count
      FROM pg_catalog.generate_series(0, 11) AS gs(month_offset)
      JOIN public.accounting_periods p
        ON p.church_id = p_church_id
       AND p.period_type = 'monthly'
       AND p.start_date =
           (v_start + pg_catalog.make_interval(months => gs.month_offset))::DATE
       AND p.end_date =
           (v_start + pg_catalog.make_interval(months => gs.month_offset)
                    + INTERVAL '1 month' - INTERVAL '1 day')::DATE
       AND p.status = CASE WHEN gs.month_offset = 11 THEN 'open' ELSE 'closed' END;

    IF v_month_count <> 12 THEN
        RAISE EXCEPTION 'Fiscal-year preparation requires 12 contiguous monthly periods: the first 11 closed and the final month open.'
            USING ERRCODE = '23514';
    END IF;

    SELECT p.id, p.start_date
      INTO v_final_period_id, v_period_start
      FROM public.accounting_periods p
     WHERE p.church_id = p_church_id
       AND p.period_type = 'monthly'
       AND p.start_date = pg_catalog.date_trunc('month', v_end)::DATE
       AND p.end_date = v_end
       AND p.status = 'open'
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The final fiscal-year accounting period is not open.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = p_church_id
           AND j.journal_date BETWEEN v_start AND v_end
           AND j.status IN ('draft','submitted','approved')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: unresolved draft, submitted or approved journals remain in the fiscal year.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.church_id = p_church_id
           AND COALESCE(
               (e.source_event_at AT TIME ZONE v_timezone)::DATE,
               (e.created_at AT TIME ZONE v_timezone)::DATE
           ) BETWEEN v_start AND v_end
           AND e.status IN ('requires_review','journal_created')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: unresolved accounting source events remain.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_accounts ra
         WHERE ra.church_id = p_church_id
           AND ra.is_active IS TRUE
           AND NOT EXISTS (
               SELECT 1
                 FROM public.accounting_reconciliations r
                 JOIN public.accounting_reconciliation_statements st
                   ON st.church_id = r.church_id
                  AND st.id = r.statement_id
                WHERE r.church_id = p_church_id
                  AND r.reconciliation_account_id = ra.id
                  AND r.status = 'completed'
                  AND st.status = 'reconciled'
                  AND st.statement_start_date <= v_end
                  AND st.statement_end_date >= v_end
           )
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: every active reconciliation account needs a completed statement covering the fiscal-year end date.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id = p_church_id
           AND p.currency_code <> v_currency
           AND p.native_balance <> 0
    ) AND NOT EXISTS (
        SELECT 1
          FROM public.accounting_fx_valuation_runs vr
         WHERE vr.church_id = p_church_id
           AND vr.accounting_period_id = v_final_period_id
           AND vr.status IN ('posted','no_adjustment')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: foreign-currency monetary positions require a completed final-period FX valuation.'
            USING ERRCODE = '23514';
    END IF;

    -- Opening income/expense balances must already be zero. Otherwise the
    -- current year close would accidentally absorb prior-year retained results.
    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l
            ON l.church_id = j.church_id AND l.journal_id = j.id
          JOIN public.accounting_accounts a
            ON a.church_id = l.church_id AND a.id = l.account_id
         WHERE j.church_id = p_church_id
           AND j.journal_date < v_start
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id, l.fund_id
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ) INTO v_opening_nonzero;

    IF v_opening_nonzero THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: income or expense accounts have nonzero opening balances. Resolve prior-year closing history first.'
            USING ERRCODE = '23514';
    END IF;

    -- Existing posted journal balances must use the current functional currency.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = p_church_id
           AND j.journal_date <= v_end
           AND j.status IN ('posted','reversed')
           AND j.functional_currency <> v_currency
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: posted journal history contains a different functional currency.'
            USING ERRCODE = '23514';
    END IF;

    -- Every posting account with activity must still be eligible for a new
    -- controlled closing entry, and every affected fund must remain active.
    IF EXISTS (
        WITH movement AS (
            SELECT l.fund_id, l.account_id, l.department_id
              FROM public.accounting_journals j
              JOIN public.accounting_journal_lines l
                ON l.church_id = j.church_id AND l.journal_id = j.id
              JOIN public.accounting_accounts a
                ON a.church_id = l.church_id AND a.id = l.account_id
             WHERE j.church_id = p_church_id
               AND j.journal_date BETWEEN v_start AND v_end
               AND j.status IN ('posted','reversed')
               AND a.account_type IN ('income','expense')
             GROUP BY l.fund_id, l.account_id, l.department_id
            HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
        )
        SELECT 1
          FROM movement m
          JOIN public.accounting_accounts a
            ON a.church_id = p_church_id AND a.id = m.account_id
          LEFT JOIN public.accounting_funds f
            ON f.church_id = p_church_id AND f.id = m.fund_id
         WHERE a.is_active IS NOT TRUE
            OR a.allow_direct_posting IS NOT TRUE
            OR a.currency_code <> v_currency
            OR f.id IS NULL
            OR f.is_active IS NOT TRUE
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: an income/expense account or fund with a nonzero closing balance is inactive, non-postable or uses a different currency.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        WITH movement AS (
            SELECT l.fund_id, l.account_id, l.department_id
              FROM public.accounting_journals j
              JOIN public.accounting_journal_lines l
                ON l.church_id = j.church_id AND l.journal_id = j.id
              JOIN public.accounting_accounts a
                ON a.church_id = l.church_id AND a.id = l.account_id
             WHERE j.church_id = p_church_id
               AND j.journal_date BETWEEN v_start AND v_end
               AND j.status IN ('posted','reversed')
               AND a.account_type IN ('income','expense')
               AND l.department_id IS NOT NULL
             GROUP BY l.fund_id, l.account_id, l.department_id
            HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
        )
        SELECT 1
          FROM movement m
          JOIN public.accounting_departments d
            ON d.church_id = p_church_id AND d.id = m.department_id
         WHERE d.is_active IS NOT TRUE
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: an inactive department has income/expense activity. Restore the department or resolve the historical dimension before closing.'
            USING ERRCODE = '23514';
    END IF;

    -- A fund with nonzero P&L movement must have an explicit valid mapping.
    IF EXISTS (
        WITH movement AS (
            SELECT l.fund_id
              FROM public.accounting_journals j
              JOIN public.accounting_journal_lines l
                ON l.church_id = j.church_id AND l.journal_id = j.id
              JOIN public.accounting_accounts a
                ON a.church_id = l.church_id AND a.id = l.account_id
             WHERE j.church_id = p_church_id
               AND j.journal_date BETWEEN v_start AND v_end
               AND j.status IN ('posted','reversed')
               AND a.account_type IN ('income','expense')
             GROUP BY l.fund_id, l.account_id, l.department_id
            HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
        )
        SELECT 1
          FROM movement m
          LEFT JOIN public.accounting_funds f
            ON f.church_id = p_church_id AND f.id = m.fund_id
          LEFT JOIN public.accounting_fund_net_asset_mappings mp
            ON mp.church_id = p_church_id AND mp.fund_id = m.fund_id
          LEFT JOIN public.accounting_accounts na
            ON na.church_id = p_church_id AND na.id = mp.net_asset_account_id
         WHERE f.id IS NULL
            OR mp.id IS NULL
            OR na.id IS NULL
            OR na.account_type <> 'net_assets'
            OR na.normal_balance <> 'credit'
            OR na.is_active IS NOT TRUE
            OR na.allow_direct_posting IS NOT TRUE
            OR na.currency_code <> v_currency
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: one or more funds with operating activity lack a valid explicit net-asset mapping.'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_fiscal_year_close_runs (
        church_id, fiscal_year_start, fiscal_year_end, final_period_id,
        functional_currency, status, reason, prepared_by
    ) VALUES (
        p_church_id, v_start, v_end, v_final_period_id,
        v_currency, 'prepared', btrim(p_reason), v_actor
    )
    RETURNING id INTO v_run_id;

    -- Store a deterministic snapshot by account/fund/department. Closing
    -- balances are in the functional currency only.
    WITH movement AS (
        SELECT
            l.fund_id,
            l.account_id,
            l.department_id,
            a.account_code,
            a.account_name,
            f.fund_code,
            pg_catalog.sum(l.debit_amount - l.credit_amount)::NUMERIC(20,4)
                AS signed_balance
        FROM public.accounting_journals j
        JOIN public.accounting_journal_lines l
          ON l.church_id = j.church_id AND l.journal_id = j.id
        JOIN public.accounting_accounts a
          ON a.church_id = l.church_id AND a.id = l.account_id
        JOIN public.accounting_funds f
          ON f.church_id = l.church_id AND f.id = l.fund_id
        WHERE j.church_id = p_church_id
          AND j.journal_date BETWEEN v_start AND v_end
          AND j.status IN ('posted','reversed')
          AND a.account_type IN ('income','expense')
        GROUP BY l.fund_id, l.account_id, l.department_id,
                 a.account_code, a.account_name, f.fund_code
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ),
    fund_totals AS (
        SELECT fund_id, pg_catalog.sum(signed_balance)::NUMERIC(20,4) AS signed_total
          FROM movement
         GROUP BY fund_id
    ),
    candidates AS (
        SELECT
            'temporary_account'::TEXT AS line_kind,
            m.fund_id,
            m.account_id,
            m.department_id,
            m.account_code,
            m.account_name,
            m.signed_balance,
            GREATEST(-m.signed_balance, 0)::NUMERIC(20,4) AS debit_amount,
            GREATEST(m.signed_balance, 0)::NUMERIC(20,4) AS credit_amount,
            pg_catalog.left(
                'Fiscal-year close - ' || m.account_code || ' ' || m.account_name,
                500
            ) AS line_description,
            m.fund_code,
            1 AS sort_group
        FROM movement m

        UNION ALL

        SELECT
            'net_asset_offset'::TEXT,
            ft.fund_id,
            mp.net_asset_account_id,
            NULL::UUID,
            na.account_code,
            na.account_name,
            ft.signed_total,
            GREATEST(ft.signed_total, 0)::NUMERIC(20,4),
            GREATEST(-ft.signed_total, 0)::NUMERIC(20,4),
            pg_catalog.left(
                'Fiscal-year net result transfer - ' || f.fund_code,
                500
            ),
            f.fund_code,
            2
        FROM fund_totals ft
        JOIN public.accounting_funds f
          ON f.church_id = p_church_id AND f.id = ft.fund_id
        JOIN public.accounting_fund_net_asset_mappings mp
          ON mp.church_id = p_church_id AND mp.fund_id = ft.fund_id
        JOIN public.accounting_accounts na
          ON na.church_id = p_church_id AND na.id = mp.net_asset_account_id
        WHERE ft.signed_total <> 0
    ),
    numbered AS (
        SELECT
            row_number() OVER (
                ORDER BY fund_code, sort_group, account_code, account_name,
                         department_id NULLS FIRST
            )::INTEGER AS line_number,
            *
        FROM candidates
    )
    INSERT INTO public.accounting_fiscal_year_close_items (
        church_id, close_run_id, line_number, line_kind, fund_id,
        account_id, department_id, account_code_snapshot,
        account_name_snapshot, line_description_snapshot,
        signed_balance_snapshot, debit_amount, credit_amount
    )
    SELECT
        p_church_id, v_run_id, line_number, line_kind, fund_id,
        account_id, department_id, account_code, account_name,
        line_description, signed_balance, debit_amount, credit_amount
    FROM numbered;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_line_count
      FROM public.accounting_fiscal_year_close_items i
     WHERE i.church_id = p_church_id
       AND i.close_run_id = v_run_id;

    IF v_line_count = 1 OR v_line_count > 500 THEN
        RAISE EXCEPTION 'Fiscal-year closing journal requires between 2 and 500 lines; generated line count was %.', v_line_count
            USING ERRCODE = '23514';
    END IF;

    IF v_line_count >= 2 THEN
        SELECT pg_catalog.jsonb_agg(
                   pg_catalog.jsonb_build_object(
                       'account_id', i.account_id,
                       'fund_id', i.fund_id,
                       'department_id', i.department_id,
                       'debit_amount', i.debit_amount,
                       'credit_amount', i.credit_amount,
                       'description', i.line_description_snapshot
                   )
                   ORDER BY i.line_number
               )
          INTO v_lines
          FROM public.accounting_fiscal_year_close_items i
         WHERE i.church_id = p_church_id
           AND i.close_run_id = v_run_id;

        v_description := pg_catalog.left(
            'Fiscal-year closing entries for ' ||
            pg_catalog.to_char(v_start, 'YYYY-MM-DD') || ' to ' ||
            pg_catalog.to_char(v_end, 'YYYY-MM-DD') || '. ' ||
            btrim(p_reason),
            500
        );

        -- Uses the existing secure journal creation pipeline. The resulting
        -- journal is a normal manual draft; ordinary submit/approve/post
        -- controls, including independent approval and reconciliation
        -- cutoffs, remain authoritative.
        v_journal_id := public.accounting_create_journal(
            p_church_id, v_final_period_id, v_end, v_description, v_lines
        );

        UPDATE public.accounting_fiscal_year_close_runs
           SET journal_id = v_journal_id,
               updated_at = clock_timestamp()
         WHERE church_id = p_church_id AND id = v_run_id;

        UPDATE public.accounting_fiscal_year_close_items i
           SET journal_line_id = jl.id
          FROM public.accounting_journal_lines jl
         WHERE i.church_id = p_church_id
           AND i.close_run_id = v_run_id
           AND jl.church_id = p_church_id
           AND jl.journal_id = v_journal_id
           AND jl.line_number = i.line_number;
    END IF;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        p_church_id, v_actor, 'fiscal_year_close_prepared',
        'fiscal_year_close', v_run_id,
        'Fiscal-year closing snapshot prepared; generated journal, when needed, remains subject to the standard journal workflow.',
        pg_catalog.jsonb_build_object(
            'fiscal_year_start', v_start,
            'fiscal_year_end', v_end,
            'final_period_id', v_final_period_id,
            'functional_currency', v_currency,
            'journal_id', v_journal_id,
            'line_count', v_line_count,
            'reason', btrim(p_reason)
        )
    );

    RETURN v_run_id;
END;
$function$
;

ALTER FUNCTION public.accounting_prepare_fiscal_year_close(uuid, date, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_prepare_fiscal_year_close(uuid, date, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_prepare_fiscal_year_close(uuid, date, text) TO authenticated;

-- accounting_reopen_period(p_period_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reopen_period(p_period_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_start DATE;
    v_end DATE;
    v_status TEXT;
    v_closed_by UUID;
BEGIN
    IF v_actor IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and period are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Reopen reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id, p.start_date, p.end_date, p.status, p.closed_by
      INTO v_church_id, v_start, v_end, v_status, v_closed_by
      FROM public.accounting_periods p
     WHERE p.id = p_period_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting period was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_church_id::TEXT, 0)
    );
    PERFORM public.assert_church_accounting_permission(
        v_church_id, 'accounting.periods.reopen'
    );

    IF v_status <> 'closed' THEN
        RAISE EXCEPTION 'Only a closed period can be reopened. Locked periods require a separately governed unlock process.'
            USING ERRCODE = '55000';
    END IF;

    IF v_closed_by IS NOT NULL AND v_closed_by = v_actor THEN
        RAISE EXCEPTION 'The user who closed the period cannot independently reopen it.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_periods later_period
         WHERE later_period.church_id = v_church_id
           AND later_period.start_date > v_end
           AND later_period.status IN ('closed','locked')
    ) THEN
        RAISE EXCEPTION 'A later period is already closed or locked; reopen periods in reverse chronological order.'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = v_church_id
           AND fr.status = 'closed'
           AND fr.fiscal_year_start <= v_start
           AND fr.fiscal_year_end >= v_end
    ) THEN
        RAISE EXCEPTION 'A completed fiscal-year close covers this period; use the fiscal-year correction workflow.'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = v_church_id
           AND fr.status = 'prepared'
           AND fr.fiscal_year_start <= v_start
           AND fr.fiscal_year_end >= v_end
    ) THEN
        RAISE EXCEPTION 'A prepared fiscal-year close covers this period; finish or resolve that close before reopening an earlier period.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.accounting_periods
       SET status = 'open',
           closed_at = NULL,
           closed_by = NULL
     WHERE church_id = v_church_id
       AND id = p_period_id
       AND status = 'closed';

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'accounting_period_reopened',
        'accounting_period', p_period_id,
        'Accounting period reopened by an independent authorized user.',
        pg_catalog.jsonb_build_object(
            'start_date', v_start,
            'end_date', v_end,
            'previous_closed_by', v_closed_by,
            'reason', btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_reopen_period(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reopen_period(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_reopen_period(uuid, text) TO authenticated;

-- accounting_set_fund_net_asset_mapping(p_church_id uuid, p_fund_id uuid, p_net_asset_account_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_set_fund_net_asset_mapping(p_church_id uuid, p_fund_id uuid, p_net_asset_account_id uuid, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_functional_currency TEXT;
    v_fund_type TEXT;
    v_mapping_id UUID;
    v_account_type TEXT;
    v_account_normal_balance TEXT;
    v_account_active BOOLEAN;
    v_direct_posting BOOLEAN;
    v_account_currency TEXT;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL
       OR p_fund_id IS NULL OR p_net_asset_account_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, church, fund and net-asset account are required.'
            USING ERRCODE = '42501';
    END IF;

    IF length(btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Mapping reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        p_church_id, 'accounting.fiscal_year.configure'
    );
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::TEXT, 0)
    );

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting settings were not found for this church.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT f.fund_type
      INTO v_fund_type
      FROM public.accounting_funds f
     WHERE f.church_id = p_church_id
       AND f.id = p_fund_id
       AND f.is_active IS TRUE
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active fund belonging to this church is required.'
            USING ERRCODE = '23503';
    END IF;

    SELECT a.account_type, a.normal_balance, a.is_active, a.allow_direct_posting, a.currency_code
      INTO v_account_type, v_account_normal_balance, v_account_active, v_direct_posting, v_account_currency
      FROM public.accounting_accounts a
     WHERE a.church_id = p_church_id
       AND a.id = p_net_asset_account_id
     FOR SHARE;

    IF NOT FOUND
       OR v_account_type <> 'net_assets'
       OR v_account_normal_balance <> 'credit'
       OR v_account_active IS NOT TRUE
       OR v_direct_posting IS NOT TRUE
       OR v_account_currency <> v_functional_currency THEN
        RAISE EXCEPTION
            'Mapping target must be an active, direct-posting net-assets account in the church functional currency.'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_fund_net_asset_mappings (
        church_id, fund_id, net_asset_account_id, change_reason,
        created_by, updated_by
    ) VALUES (
        p_church_id, p_fund_id, p_net_asset_account_id, btrim(p_reason),
        v_actor, v_actor
    )
    ON CONFLICT (church_id, fund_id)
    DO UPDATE SET
        net_asset_account_id = EXCLUDED.net_asset_account_id,
        change_reason = EXCLUDED.change_reason,
        updated_by = EXCLUDED.updated_by,
        updated_at = clock_timestamp()
    RETURNING id INTO v_mapping_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        p_church_id, v_actor, 'fund_net_asset_mapping_updated',
        'fund_net_asset_mapping', v_mapping_id,
        'Fund net-asset account mapping was created or updated.',
        pg_catalog.jsonb_build_object(
            'fund_id', p_fund_id,
            'fund_type', v_fund_type,
            'net_asset_account_id', p_net_asset_account_id,
            'reason', btrim(p_reason)
        )
    );

    RETURN v_mapping_id;
END;
$function$
;

ALTER FUNCTION public.accounting_set_fund_net_asset_mapping(uuid, uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_set_fund_net_asset_mapping(uuid, uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_set_fund_net_asset_mapping(uuid, uuid, uuid, text) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15d-event-ticket-accounting-functions-reference.sql
-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_confirm_event_ticket_delivery(p_event_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_confirm_event_ticket_delivery(p_event_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_event RECORD;
    v_confirmation RECORD;
    v_tx RECORD;
    v_result JSONB;
    v_created_count INTEGER := 0;
    v_waiting_count INTEGER := 0;
    v_review_count INTEGER := 0;
    v_blocking_count INTEGER := 0;
    v_confirmation_inserted BOOLEAN := FALSE;
    v_inserted_rows INTEGER := 0;
BEGIN
    IF v_actor IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and event are required to confirm delivery.' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Provide a delivery confirmation reason between 10 and 500 characters.' USING ERRCODE = '22023';
    END IF;

    SELECT e.id, e.church_id, e.title, e.pricing_type
      INTO v_event
      FROM public.events e
     WHERE e.id = p_event_id AND public.can_manage_event(e.id)
     FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'You are not authorized to confirm delivery for this event.' USING ERRCODE = '42501';
    END IF;
    IF v_event.pricing_type IS DISTINCT FROM 'paid' THEN
        RAISE EXCEPTION 'Delivery accounting confirmation is only available for paid events.' USING ERRCODE = '55000';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER INTO v_blocking_count
      FROM public.event_ticket_orders o
     WHERE o.event_id = p_event_id
       AND o.payment_status = 'COMPLETED'
       AND o.ticket_status <> 'ISSUED';
    IF v_blocking_count > 0 THEN
        RAISE EXCEPTION 'Delivery cannot be confirmed while completed ticket payments remain unfulfilled. Resolve ticket fulfillment first.' USING ERRCODE = '55000';
    END IF;

    INSERT INTO public.event_ticket_delivery_confirmations (
        church_id, event_id, confirmed_by, reason
    ) VALUES (
        v_event.church_id, p_event_id, v_actor, pg_catalog.btrim(p_reason)
    )
    ON CONFLICT (event_id) DO NOTHING;
    GET DIAGNOSTICS v_inserted_rows = ROW_COUNT;
    v_confirmation_inserted := v_inserted_rows = 1;

    SELECT d.id, d.confirmed_by, d.confirmed_at, d.reason
      INTO v_confirmation
      FROM public.event_ticket_delivery_confirmations d
     WHERE d.event_id = p_event_id
     FOR SHARE;

    FOR v_tx IN
        SELECT o.transaction_id
          FROM public.event_ticket_orders o
         WHERE o.event_id = p_event_id
           AND o.payment_status = 'COMPLETED'
           AND o.ticket_status = 'ISSUED'
           AND o.transaction_id IS NOT NULL
         ORDER BY o.created_at, o.id
    LOOP
        BEGIN
            v_result := public.accounting_event_ticket_try_recognize_order(v_tx.transaction_id);
            IF v_result->>'status' = 'journal_created' THEN
                v_created_count := v_created_count + 1;
            ELSIF v_result->>'status' IN (
                'waiting_for_payment_journal_posting',
                'waiting_for_payment_accounting_capture'
            ) THEN
                v_waiting_count := v_waiting_count + 1;
            ELSIF v_result->>'status' = 'requires_review' THEN
                v_review_count := v_review_count + 1;
            END IF;
        EXCEPTION WHEN OTHERS THEN
            v_review_count := v_review_count + 1;
            RAISE WARNING 'Event-ticket revenue recognition failed for transaction %: %',
                v_tx.transaction_id, SQLERRM;
        END;
    END LOOP;

    RETURN pg_catalog.jsonb_build_object(
        'event_id',p_event_id,
        'confirmation_id',v_confirmation.id,
        'confirmed_at',v_confirmation.confirmed_at,
        'confirmed_by',v_confirmation.confirmed_by,
        'idempotent_confirmation',NOT v_confirmation_inserted,
        'recognition_journals_created',v_created_count,
        'waiting_for_receipt_posting_or_capture',v_waiting_count,
        'requires_review',v_review_count
    );
END;
$function$
;

ALTER FUNCTION public.accounting_confirm_event_ticket_delivery(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_confirm_event_ticket_delivery(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_confirm_event_ticket_delivery(uuid, text) TO authenticated;

-- accounting_event_ticket_checkout_is_ready(p_church_id uuid, p_source_currency text, p_source_amount numeric)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=true
CREATE OR REPLACE FUNCTION public.accounting_event_ticket_checkout_is_ready(p_church_id uuid, p_source_currency text, p_source_amount numeric)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_settings RECORD;
    v_mapping RECORD;
    v_source_currency TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_source_currency, '')));
    v_functional_currency TEXT;
    v_business_date DATE;
    v_source_scale SMALLINT;
    v_functional_scale SMALLINT;
    v_rate NUMERIC(20, 10) := 1;
    v_rate_id UUID;
    v_functional_amount NUMERIC;
BEGIN
    IF p_church_id IS NULL
       OR v_source_currency !~ '^[A-Z]{3}$'
       OR p_source_amount IS NULL
       OR p_source_amount <= 0
       OR p_source_amount > 1000000000
       OR p_source_amount::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RETURN FALSE;
    END IF;

    SELECT s.functional_currency, s.timezone_name, s.setup_completed_at
      INTO v_settings
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id
     FOR SHARE;

    IF NOT FOUND
       OR v_settings.setup_completed_at IS NULL
       OR v_settings.functional_currency NOT IN ('UGX', 'USD')
       OR NULLIF(pg_catalog.btrim(v_settings.timezone_name), '') IS NULL THEN
        RETURN FALSE;
    END IF;

    v_functional_currency := pg_catalog.upper(v_settings.functional_currency);
    v_business_date := (
        pg_catalog.clock_timestamp() AT TIME ZONE v_settings.timezone_name
    )::DATE;

    v_source_scale := public.accounting_currency_minor_unit(v_source_currency);
    v_functional_scale := public.accounting_currency_minor_unit(v_functional_currency);

    IF v_source_scale IS NULL OR v_source_scale < 0 OR v_source_scale > 4
       OR v_functional_scale IS NULL OR v_functional_scale < 0 OR v_functional_scale > 4
       OR p_source_amount <> pg_catalog.round(p_source_amount, v_source_scale) THEN
        RETURN FALSE;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.accounting_church_currencies AS cc
         WHERE cc.church_id = p_church_id
           AND cc.currency_code = v_source_currency
           AND cc.is_enabled IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_church_currencies AS cc
         WHERE cc.church_id = p_church_id
           AND cc.currency_code = v_functional_currency
           AND cc.is_enabled IS TRUE
    ) THEN
        RETURN FALSE;
    END IF;

    IF v_source_currency <> v_functional_currency THEN
        SELECT r.rate_id, r.rate_value
          INTO v_rate_id, v_rate
          FROM public.accounting_select_approved_exchange_rate(
              p_church_id,
              v_source_currency,
              v_functional_currency,
              v_business_date,
              'spot'
          ) AS r;

        IF NOT FOUND
           OR v_rate IS NULL
           OR v_rate <= 0
           OR v_rate::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RETURN FALSE;
        END IF;
    END IF;

    v_functional_amount := pg_catalog.round(
        p_source_amount * v_rate,
        v_functional_scale
    );

    IF v_functional_amount IS NULL
       OR v_functional_amount <= 0
       OR v_functional_amount::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RETURN FALSE;
    END IF;

    SELECT m.*
      INTO v_mapping
      FROM public.accounting_event_ticket_mappings AS m
     WHERE m.church_id = p_church_id
       AND m.is_active IS TRUE
     FOR SHARE;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    -- The eventual deferred-revenue journal must belong to exactly one open
    -- period on the church-local business date; preflight this before payment.
    IF (
        SELECT pg_catalog.count(*)
          FROM public.accounting_periods AS p
         WHERE p.church_id = p_church_id
           AND p.status = 'open'
           AND p.start_date <= v_business_date
           AND p.end_date >= v_business_date
    ) <> 1 THEN
        RETURN FALSE;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.accounting_accounts AS a
         WHERE a.church_id = p_church_id
           AND a.id = v_mapping.clearing_account_id
           AND a.account_type = 'asset'
           AND a.normal_balance = 'debit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE
           AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_accounts AS a
         WHERE a.church_id = p_church_id
           AND a.id = v_mapping.deferred_revenue_account_id
           AND a.account_type = 'liability'
           AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE
           AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_accounts AS a
         WHERE a.church_id = p_church_id
           AND a.id = v_mapping.ticket_income_account_id
           AND a.account_type = 'income'
           AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE
           AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_funds AS f
         WHERE f.church_id = p_church_id
           AND f.id = v_mapping.fund_id
           AND f.is_active IS TRUE
    ) OR (
        v_mapping.department_id IS NOT NULL
        AND NOT EXISTS (
            SELECT 1
              FROM public.accounting_departments AS d
             WHERE d.church_id = p_church_id
               AND d.id = v_mapping.department_id
               AND d.is_active IS TRUE
        )
    ) THEN
        RETURN FALSE;
    END IF;

    RETURN TRUE;
EXCEPTION
    -- Missing configuration, stale schema, invalid timezone, or any other
    -- preflight failure must block payment rather than become an unaccounted sale.
    WHEN OTHERS THEN
        RETURN FALSE;
END;
$function$
;

ALTER FUNCTION public.accounting_event_ticket_checkout_is_ready(uuid, text, numeric) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_checkout_is_ready(uuid, text, numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_event_ticket_checkout_is_ready(uuid, text, numeric) TO service_role;

-- accounting_event_ticket_create_journal(p_church_id uuid, p_source_event_id uuid, p_journal_date date, p_functional_currency text, p_amount numeric, p_source_type text, p_debit_account_id uuid, p_credit_account_id uuid, p_fund_id uuid, p_department_id uuid, p_description text, p_debit_description text, p_credit_description text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_event_ticket_create_journal(p_church_id uuid, p_source_event_id uuid, p_journal_date date, p_functional_currency text, p_amount numeric, p_source_type text, p_debit_account_id uuid, p_credit_account_id uuid, p_fund_id uuid, p_department_id uuid, p_description text, p_debit_description text, p_credit_description text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_period_id UUID;
    v_period_count INTEGER;
    v_threshold NUMERIC(20,4);
    v_journal_number TEXT;
    v_prefix TEXT;
    v_next_number BIGINT;
    v_journal_id UUID;
    v_totals RECORD;
BEGIN
    IF p_source_type IS NULL
       OR p_source_type NOT IN ('event_ticket_payment','event_ticket_revenue')
       OR p_church_id IS NULL OR p_source_event_id IS NULL
       OR p_journal_date IS NULL
       OR p_functional_currency IS NULL OR p_functional_currency NOT IN ('UGX','USD')
       OR p_amount IS NULL OR p_amount <= 0
       OR p_amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR (p_functional_currency = 'UGX' AND p_amount <> pg_catalog.trunc(p_amount))
       OR (p_functional_currency = 'USD' AND p_amount <> pg_catalog.round(p_amount,2))
       OR p_debit_account_id IS NULL OR p_credit_account_id IS NULL
       OR p_fund_id IS NULL THEN
        RAISE EXCEPTION 'Invalid internal event-ticket journal arguments.' USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::TEXT, 0));

    SELECT s.journal_approval_threshold
      INTO v_threshold
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id AND s.setup_completed_at IS NOT NULL
     FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Completed church accounting setup is required to create ticket journals.' USING ERRCODE = '55000';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_period_count
      FROM public.accounting_periods p
     WHERE p.church_id = p_church_id
       AND p.status = 'open'
       AND p.start_date <= p_journal_date
       AND p.end_date >= p_journal_date;
    IF v_period_count <> 1 THEN
        RAISE EXCEPTION 'The event-ticket journal date must belong to exactly one open accounting period.' USING ERRCODE = '23514';
    END IF;

    SELECT p.id INTO v_period_id
      FROM public.accounting_periods p
     WHERE p.church_id = p_church_id
       AND p.status = 'open'
       AND p.start_date <= p_journal_date
       AND p.end_date >= p_journal_date
     FOR UPDATE;

    v_prefix := 'PJ-' || pg_catalog.to_char(p_journal_date, 'YYYY') || '-';
    SELECT pg_catalog.count(*) + 1 INTO v_next_number
      FROM public.accounting_journals j
     WHERE j.church_id = p_church_id
       AND j.journal_number LIKE v_prefix || '%';
    v_journal_number := v_prefix || pg_catalog.lpad(v_next_number::TEXT, 6, '0');

    INSERT INTO public.accounting_journals (
        church_id, journal_number, period_id, journal_date, description,
        functional_currency, source_type, source_event_id, status,
        total_debits, total_credits, approval_required, created_by
    ) VALUES (
        p_church_id, v_journal_number, v_period_id, p_journal_date,
        pg_catalog.left(p_description, 500), p_functional_currency,
        p_source_type, p_source_event_id, 'draft', 0, 0, FALSE, NULL
    ) RETURNING id INTO v_journal_id;

    SELECT r.total_debits, r.total_credits, r.line_count
      INTO v_totals
      FROM public.accounting_replace_journal_lines(
        p_church_id,
        v_journal_id,
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'account_id', p_debit_account_id,
                'fund_id', p_fund_id,
                'department_id', p_department_id,
                'description', pg_catalog.left(p_debit_description, 500),
                'debit_amount', p_amount,
                'credit_amount', 0
            ),
            pg_catalog.jsonb_build_object(
                'account_id', p_credit_account_id,
                'fund_id', p_fund_id,
                'department_id', p_department_id,
                'description', pg_catalog.left(p_credit_description, 500),
                'debit_amount', 0,
                'credit_amount', p_amount
            )
        )
      ) r;

    PERFORM public.accounting_assert_journal_native_snapshots(v_journal_id);

    UPDATE public.accounting_journals
       SET status = 'submitted',
           total_debits = v_totals.total_debits,
           total_credits = v_totals.total_credits,
           approval_required = v_totals.total_debits >= v_threshold,
           submitted_at = pg_catalog.clock_timestamp(),
           submitted_by = NULL
     WHERE church_id = p_church_id AND id = v_journal_id;

    UPDATE public.accounting_source_events
       SET status = 'journal_created',
           processed_at = pg_catalog.clock_timestamp(),
           error_message = NULL
     WHERE church_id = p_church_id AND id = p_source_event_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        p_church_id, NULL, 'payment_event_recorded', 'source_event', p_source_event_id,
        'Event-ticket accounting source event converted into a submitted journal.',
        pg_catalog.jsonb_build_object(
            'journal_id', v_journal_id,
            'journal_number', v_journal_number,
            'source_type', p_source_type,
            'journal_date', p_journal_date,
            'functional_currency', p_functional_currency,
            'functional_amount', v_totals.total_debits
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'journal_id', v_journal_id,
        'journal_number', v_journal_number,
        'status', 'journal_created',
        'approval_required', v_totals.total_debits >= v_threshold,
        'total_amount', v_totals.total_debits
    );
END;
$function$
;

ALTER FUNCTION public.accounting_event_ticket_create_journal(uuid, uuid, date, text, numeric, text, uuid, uuid, uuid, uuid, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_create_journal(uuid, uuid, date, text, numeric, text, uuid, uuid, uuid, uuid, text, text, text) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_event_ticket_try_recognize_order(p_transaction_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_event_ticket_try_recognize_order(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_tx RECORD;
    v_order RECORD;
    v_confirmation RECORD;
    v_snapshot RECORD;
    v_payment_event RECORD;
    v_payment_journal RECORD;
    v_revenue_event_id UUID;
    v_revenue_event_status TEXT;
    v_existing_journal_id UUID;
    v_functional_date DATE;
    v_period_count INTEGER;
    v_settings RECORD;
    v_journal_result JSONB;
BEGIN
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A ticket payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND OR v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_tx.payment_method,'')) IS DISTINCT FROM 'pesapal'
       OR v_tx.status IS DISTINCT FROM 'COMPLETED' THEN
        RETURN pg_catalog.jsonb_build_object('status','not_eligible');
    END IF;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED' THEN
        RETURN pg_catalog.jsonb_build_object('status','ticket_not_fulfilled');
    END IF;

    SELECT d.id, d.confirmed_at, d.reason
      INTO v_confirmation
      FROM public.event_ticket_delivery_confirmations d
     WHERE d.church_id = v_order.church_id AND d.event_id = v_order.event_id
     FOR SHARE;
    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status','waiting_for_event_delivery_confirmation');
    END IF;

    SELECT e.id, e.status, e.source_amount, e.source_currency,
           e.functional_currency, e.exchange_rate, e.functional_amount
      INTO v_payment_event
      FROM public.accounting_source_events e
     WHERE e.church_id = v_order.church_id
       AND e.source_type = 'pesapal_transaction'
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = 'ticket_payment_completed'
     FOR SHARE;
    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status','waiting_for_payment_accounting_capture');
    END IF;

    SELECT j.id, j.status
      INTO v_payment_journal
      FROM public.accounting_journals j
     WHERE j.church_id = v_order.church_id
       AND j.source_event_id = v_payment_event.id
       AND j.source_type = 'event_ticket_payment'
     FOR SHARE;
    IF NOT FOUND OR v_payment_journal.status IS DISTINCT FROM 'posted' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status','waiting_for_payment_journal_posting',
            'payment_journal_id',v_payment_journal.id
        );
    END IF;

    SELECT s.* INTO v_snapshot
      FROM public.accounting_event_ticket_accounting_snapshots s
     WHERE s.church_id = v_order.church_id AND s.transaction_id = p_transaction_id
     FOR SHARE;
    IF NOT FOUND THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_payment_event.id,
            'The immutable ticket accounting snapshot is missing; revenue recognition is blocked.',
            'Event-ticket revenue recognition has no payment-time accounting snapshot.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'event_id',v_order.event_id)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review');
    END IF;

    INSERT INTO public.accounting_source_events (
        church_id, source_type, source_transaction_id, event_type,
        source_event_at, status, source_reference, source_amount, source_currency,
        functional_currency, exchange_rate, functional_amount
    ) VALUES (
        v_order.church_id, 'pesapal_transaction', p_transaction_id,
        'ticket_revenue_recognized', v_confirmation.confirmed_at,
        'requires_review', v_tx.merchant_reference, v_snapshot.source_amount,
        v_snapshot.source_currency, v_snapshot.functional_currency,
        v_snapshot.exchange_rate, v_snapshot.functional_amount
    )
    ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

    SELECT e.id, e.status INTO v_revenue_event_id, v_revenue_event_status
      FROM public.accounting_source_events e
     WHERE e.church_id = v_order.church_id
       AND e.source_type = 'pesapal_transaction'
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = 'ticket_revenue_recognized'
     FOR UPDATE;

    IF v_revenue_event_status IN ('journal_created','journal_posted') THEN
        SELECT j.id INTO v_existing_journal_id
          FROM public.accounting_journals j
         WHERE j.church_id = v_order.church_id AND j.source_event_id = v_revenue_event_id;
        RETURN pg_catalog.jsonb_build_object(
            'status',v_revenue_event_status,
            'event_id',v_revenue_event_id,
            'journal_id',v_existing_journal_id,
            'idempotent_replay',TRUE
        );
    END IF;

    -- A source event may have been moved to requires_review after a journal was
    -- created (for example, a later provider reversal). Never create a second
    -- journal for the same recognition event, regardless of its current status.
    SELECT j.id INTO v_existing_journal_id
      FROM public.accounting_journals j
     WHERE j.church_id = v_order.church_id
       AND j.source_event_id = v_revenue_event_id;
    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', v_revenue_event_status,
            'event_id', v_revenue_event_id,
            'journal_id', v_existing_journal_id,
            'idempotent_replay', TRUE,
            'requires_review', v_revenue_event_status = 'requires_review'
        );
    END IF;

    SELECT s.functional_currency, s.timezone_name, s.setup_completed_at
      INTO v_settings
      FROM public.accounting_settings s
     WHERE s.church_id = v_order.church_id
     FOR SHARE;
    IF NOT FOUND OR v_settings.setup_completed_at IS NULL
       OR v_settings.functional_currency IS DISTINCT FROM v_snapshot.functional_currency THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_revenue_event_id,
            'Accounting setup or functional currency no longer matches the immutable payment snapshot.',
            'Event-ticket revenue recognition is blocked by a functional-currency configuration change.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'snapshot_currency',v_snapshot.functional_currency)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review','event_id',v_revenue_event_id);
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = v_order.church_id AND a.id = v_snapshot.deferred_revenue_account_id
           AND a.account_type = 'liability' AND a.normal_balance = 'credit'
           AND a.currency_code = v_snapshot.functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = v_order.church_id AND a.id = v_snapshot.ticket_income_account_id
           AND a.account_type = 'income' AND a.normal_balance = 'credit'
           AND a.currency_code = v_snapshot.functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_funds f
         WHERE f.church_id = v_order.church_id AND f.id = v_snapshot.fund_id AND f.is_active IS TRUE
    ) OR (v_snapshot.department_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounting_departments d
         WHERE d.church_id = v_order.church_id AND d.id = v_snapshot.department_id AND d.is_active IS TRUE
    )) THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_revenue_event_id,
            'One or more snapshotted ticket revenue accounts or dimensions are no longer active and postable.',
            'Event-ticket revenue recognition mapping failed live account/fund/department validation.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'event_id',v_order.event_id)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review','event_id',v_revenue_event_id);
    END IF;

    v_functional_date := (v_confirmation.confirmed_at AT TIME ZONE v_settings.timezone_name)::DATE;
    SELECT pg_catalog.count(*)::INTEGER INTO v_period_count
      FROM public.accounting_periods p
     WHERE p.church_id = v_order.church_id AND p.status = 'open'
       AND p.start_date <= v_functional_date AND p.end_date >= v_functional_date;
    IF v_period_count <> 1 THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_revenue_event_id,
            'The event-delivery confirmation date does not belong to exactly one open accounting period.',
            'Event-ticket revenue recognition requires an open accounting period for the confirmed delivery date.',
            pg_catalog.jsonb_build_object('confirmed_date',v_functional_date,'matching_open_periods',v_period_count)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review','event_id',v_revenue_event_id);
    END IF;

    UPDATE public.accounting_source_events
       SET error_message = NULL, processed_at = NULL
     WHERE church_id = v_order.church_id AND id = v_revenue_event_id;

    v_journal_result := public.accounting_event_ticket_create_journal(
        v_order.church_id,
        v_revenue_event_id,
        v_functional_date,
        v_snapshot.functional_currency,
        v_snapshot.functional_amount,
        'event_ticket_revenue',
        v_snapshot.deferred_revenue_account_id,
        v_snapshot.ticket_income_account_id,
        v_snapshot.fund_id,
        v_snapshot.department_id,
        'Recognize event ticket revenue after confirmed delivery (' || v_tx.merchant_reference || ')',
        'Release deferred ticket revenue for ' || v_tx.merchant_reference,
        'Event ticket income recognized for ' || v_tx.merchant_reference
    );

    RETURN v_journal_result || pg_catalog.jsonb_build_object(
        'event_id',v_revenue_event_id,
        'transaction_id',p_transaction_id
    );
END;
$function$
;

ALTER FUNCTION public.accounting_event_ticket_try_recognize_order(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_try_recognize_order(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_process_event_ticket_transaction(p_transaction_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=true
CREATE OR REPLACE FUNCTION public.accounting_process_event_ticket_transaction(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(auth.role(), pg_catalog.current_setting('request.jwt.claim.role', TRUE), '');
    v_tx RECORD;
    v_order RECORD;
    v_event_type TEXT;
    v_source_event_id UUID;
    v_receipt_source_event_id UUID;
    v_source_event_status TEXT;
    v_event_at TIMESTAMPTZ;
    v_functional_currency TEXT;
    v_timezone TEXT;
    v_threshold NUMERIC(20,4);
    v_rate NUMERIC(20,10);
    v_rate_id UUID;
    v_functional_amount NUMERIC(20,4);
    v_scale SMALLINT;
    v_source_scale SMALLINT;
    v_transaction_date DATE;
    v_mapping RECORD;
    v_snapshot RECORD;
    v_snapshot_exists BOOLEAN := FALSE;
    v_journal_id UUID;
    v_journal_type TEXT;
    v_journal_result JSONB;
    v_setup_completed_at TIMESTAMPTZ;
    v_revenue_journal RECORD;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server payment integration may capture event-ticket accounting events.' USING ERRCODE = '42501';
    END IF;
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           t.pesapal_completed_at, t.pesapal_reversed_at
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The Pesapal transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_tx.payment_method,'')) IS DISTINCT FROM 'pesapal'
       OR v_tx.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'This is not a valid BelieversMeet Pesapal event-ticket transaction.' USING ERRCODE = '23514';
    END IF;

    IF v_tx.status NOT IN ('COMPLETED','REVERSED') THEN
        RAISE EXCEPTION 'Only verified COMPLETED or REVERSED ticket payments can be captured.' USING ERRCODE = '55000';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_tx.church_id::TEXT, 0));

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
           o.amount, o.currency_code, o.currency_minor_unit_exponent,
           o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND
       OR v_order.church_id IS DISTINCT FROM v_tx.church_id
       OR v_order.buyer_user_id IS DISTINCT FROM v_tx.user_id
       OR v_order.merchant_reference IS DISTINCT FROM v_tx.merchant_reference
       OR v_order.amount IS DISTINCT FROM v_tx.amount
       OR v_order.currency_code IS DISTINCT FROM v_tx.currency THEN
        RAISE EXCEPTION 'The Pesapal transaction does not match its event-ticket order.' USING ERRCODE = '23514';
    END IF;

    -- Use the immutable order-time exponent, not today's catalogue value.
    v_source_scale := v_order.currency_minor_unit_exponent;
    IF v_source_scale IS NULL OR v_source_scale < 0 OR v_source_scale > 4
       OR v_tx.amount IS NULL OR v_tx.amount <= 0
       OR v_tx.amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR v_tx.amount <> pg_catalog.round(v_tx.amount, v_source_scale) THEN
        RAISE EXCEPTION 'The ticket transaction amount does not match its order-time ISO currency precision.'
            USING ERRCODE = '23514';
    END IF;

    v_event_type := CASE v_tx.status
        WHEN 'COMPLETED' THEN 'ticket_payment_completed'
        ELSE 'ticket_payment_reversed'
    END;
    v_event_at := CASE v_event_type
        WHEN 'ticket_payment_completed' THEN v_tx.pesapal_completed_at
        ELSE v_tx.pesapal_reversed_at
    END;

    INSERT INTO public.accounting_source_events (
        church_id, source_type, source_transaction_id, event_type,
        source_event_at, status, source_reference, source_amount, source_currency,
        source_currency_minor_unit_exponent
    ) VALUES (
        v_tx.church_id, 'pesapal_transaction', p_transaction_id, v_event_type,
        v_event_at, 'requires_review', v_tx.merchant_reference,
        v_tx.amount, v_tx.currency, v_source_scale
    )
    ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

    SELECT e.id, e.status, e.source_event_at
      INTO v_source_event_id, v_source_event_status, v_event_at
      FROM public.accounting_source_events e
     WHERE e.church_id = v_tx.church_id
       AND e.source_type = 'pesapal_transaction'
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = v_event_type
     FOR UPDATE;

    IF v_tx.status = 'REVERSED' THEN
        SELECT e.id, j.id, j.status
          INTO v_receipt_source_event_id, v_journal_id, v_journal_type
          FROM public.accounting_source_events e
          JOIN public.accounting_journals j
            ON j.church_id = e.church_id AND j.source_event_id = e.id
         WHERE e.church_id = v_tx.church_id
           AND e.source_type = 'pesapal_transaction'
           AND e.source_transaction_id = p_transaction_id
           AND e.event_type = 'ticket_payment_completed'
           AND j.source_type = 'event_ticket_payment'
         FOR UPDATE OF e, j;

        IF v_journal_id IS NULL THEN
            IF v_tx.pesapal_completed_at IS NOT NULL THEN
                INSERT INTO public.accounting_source_events (
                    church_id, source_type, source_transaction_id, event_type,
                    source_event_at, status, source_reference, source_amount,
                    source_currency, source_currency_minor_unit_exponent,
                    error_message, processed_at
                ) VALUES (
                    v_tx.church_id, 'pesapal_transaction', p_transaction_id,
                    'ticket_payment_completed', v_tx.pesapal_completed_at,
                    'requires_review', v_tx.merchant_reference, v_tx.amount,
                    v_tx.currency, v_source_scale,
                    'Payment completion preceded reversal, but no deferred-revenue receipt journal was captured.',
                    pg_catalog.clock_timestamp()
                )
                ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

                SELECT e.id INTO v_receipt_source_event_id
                  FROM public.accounting_source_events e
                 WHERE e.church_id = v_tx.church_id
                   AND e.source_type = 'pesapal_transaction'
                   AND e.source_transaction_id = p_transaction_id
                   AND e.event_type = 'ticket_payment_completed'
                 FOR UPDATE;

                IF v_receipt_source_event_id IS NOT NULL THEN
                    PERFORM public.accounting_mark_source_event_review(
                        v_tx.church_id, v_receipt_source_event_id,
                        'The payment completed before reversal, but its receipt journal is missing. Reconcile the payment and settlement before closing the completion event.',
                        'Completed event-ticket payment has no matching deferred-revenue receipt journal.',
                        pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'merchant_reference',v_tx.merchant_reference)
                    );
                END IF;
            END IF;

            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'A provider-verified ticket payment reversal has no captured receipt journal. Manual payment and settlement reconciliation is required.',
                'Event-ticket Pesapal reversal arrived without a matching receipt journal.',
                pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'merchant_reference',v_tx.merchant_reference)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review','automatic_reversal',FALSE);
        END IF;

        IF v_journal_type IN ('draft','submitted','approved') THEN
            UPDATE public.accounting_journals
               SET status = 'voided',
                   voided_by = NULL,
                   voided_at = pg_catalog.clock_timestamp(),
                   void_reason = 'Provider-verified Pesapal reversal before ledger posting; manual settlement/refund reconciliation remains required.'
             WHERE church_id = v_tx.church_id AND id = v_journal_id;
        END IF;

        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'The ticket payment was reversed by Pesapal. Reconcile provider settlement/refund records; posted receipt or revenue journals must be reversed through the approved accounting workflow.',
            'Provider-verified event-ticket payment reversal requires settlement/refund reconciliation.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'receipt_journal_id',v_journal_id,'receipt_journal_status',v_journal_type,'receipt_source_event_id',v_receipt_source_event_id)
        );

        UPDATE public.accounting_source_events
           SET status = 'requires_review',
               error_message = 'Payment reversal requires manual settlement/refund review.',
               processed_at = pg_catalog.clock_timestamp()
         WHERE church_id = v_tx.church_id
           AND source_type = 'pesapal_transaction'
           AND source_transaction_id = p_transaction_id
           AND event_type = 'ticket_payment_completed';

        -- A reversal must also stop any not-yet-posted revenue-recognition
        -- journal. Merely flagging its source event is insufficient because the
        -- standard journal-posting RPC does not use source-event review state as
        -- a posting gate. Void only draft/submitted/approved recognition journals;
        -- a posted journal is immutable and requires the normal approved reversal.
        FOR v_revenue_journal IN
            SELECT e.id AS source_event_id, j.id AS journal_id, j.status AS journal_status
              FROM public.accounting_source_events e
              JOIN public.accounting_journals j
                ON j.church_id = e.church_id
               AND j.source_event_id = e.id
             WHERE e.church_id = v_tx.church_id
               AND e.source_type = 'pesapal_transaction'
               AND e.source_transaction_id = p_transaction_id
               AND e.event_type = 'ticket_revenue_recognized'
             FOR UPDATE OF e, j
        LOOP
            IF v_revenue_journal.journal_status IN ('draft','submitted','approved') THEN
                UPDATE public.accounting_journals
                   SET status = 'voided',
                       voided_by = NULL,
                       voided_at = pg_catalog.clock_timestamp(),
                       void_reason = 'Provider-verified ticket payment reversal before revenue-recognition journal posting; manual settlement/refund reconciliation remains required.'
                 WHERE church_id = v_tx.church_id
                   AND id = v_revenue_journal.journal_id;

                INSERT INTO public.accounting_audit_log (
                    church_id, actor_user_id, action, entity_type, entity_id,
                    description, metadata
                ) VALUES (
                    v_tx.church_id, NULL, 'journal_voided', 'journal', v_revenue_journal.journal_id,
                    'Unposted event-ticket revenue-recognition journal voided after provider-verified payment reversal.',
                    pg_catalog.jsonb_build_object(
                        'transaction_id', p_transaction_id,
                        'merchant_reference', v_tx.merchant_reference,
                        'source_event_id', v_revenue_journal.source_event_id,
                        'receipt_journal_id', v_journal_id
                    )
                );
            END IF;

            UPDATE public.accounting_source_events
               SET status = 'requires_review',
                   error_message = CASE
                       WHEN v_revenue_journal.journal_status = 'posted'
                           THEN 'Payment reversal occurred after ticket revenue was posted; an approved reversing journal and settlement/refund review are required.'
                       ELSE 'Payment reversal voided the unposted ticket revenue-recognition journal; settlement/refund review is required.'
                   END,
                   processed_at = pg_catalog.clock_timestamp()
             WHERE church_id = v_tx.church_id
               AND id = v_revenue_journal.source_event_id;
        END LOOP;

        RETURN pg_catalog.jsonb_build_object(
            'event_id',v_source_event_id,
            'journal_id',v_journal_id,
            'status','requires_review',
            'automatic_reversal',FALSE
        );
    END IF;

    IF v_event_at IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'No first-verified Pesapal completion timestamp exists. Manual accounting-date review is required.',
            'Event-ticket payment has no reliable provider completion timestamp.',
            pg_catalog.jsonb_build_object('merchant_reference',v_tx.merchant_reference)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    IF v_source_event_status IN ('journal_created','journal_posted') THEN
        SELECT j.id INTO v_journal_id
          FROM public.accounting_journals j
         WHERE j.church_id = v_tx.church_id AND j.source_event_id = v_source_event_id;
        RETURN pg_catalog.jsonb_build_object(
            'event_id',v_source_event_id,
            'journal_id',v_journal_id,
            'status',v_source_event_status,
            'idempotent_replay',TRUE
        );
    END IF;

    SELECT s.functional_currency, s.timezone_name, s.journal_approval_threshold, s.setup_completed_at
      INTO v_functional_currency, v_timezone, v_threshold, v_setup_completed_at
      FROM public.accounting_settings s
     WHERE s.church_id = v_tx.church_id
     FOR SHARE;
    IF NOT FOUND OR v_setup_completed_at IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'Church accounting setup has not been completed.',
            'Verified event-ticket payment requires initialized church accounting.',
            pg_catalog.jsonb_build_object('merchant_reference',v_tx.merchant_reference)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    IF v_functional_currency NOT IN ('UGX','USD')
       OR v_source_scale IS NULL OR v_source_scale < 0 OR v_source_scale > 4
       OR v_tx.amount IS NULL OR v_tx.amount <= 0
       OR v_tx.amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR v_tx.amount <> pg_catalog.round(v_tx.amount, v_source_scale) THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'Ticket payment functional currency or source amount precision is outside the supported accounting scope.',
            'Event-ticket payment failed source currency/amount precision validation.',
            pg_catalog.jsonb_build_object('source_currency',v_tx.currency,'source_amount',v_tx.amount,'functional_currency',v_functional_currency)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    v_transaction_date := (v_event_at AT TIME ZONE v_timezone)::DATE;
    v_scale := public.accounting_currency_minor_unit(v_functional_currency);
    IF v_scale IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'Functional-currency precision metadata is missing.',
            'Event-ticket payment cannot resolve functional-currency precision.',
            pg_catalog.jsonb_build_object('functional_currency',v_functional_currency)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    SELECT s.* INTO v_snapshot
      FROM public.accounting_event_ticket_accounting_snapshots s
     WHERE s.transaction_id = p_transaction_id
     FOR UPDATE;
    v_snapshot_exists := FOUND;

    IF NOT v_snapshot_exists THEN
        SELECT m.* INTO v_mapping
          FROM public.accounting_event_ticket_mappings m
         WHERE m.church_id = v_tx.church_id AND m.is_active IS TRUE
         FOR SHARE;
        IF NOT FOUND THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'No active event-ticket accounting mapping is configured for this church.',
                'Verified event-ticket payment has no active deferred-revenue mapping.',
                pg_catalog.jsonb_build_object('church_id',v_tx.church_id)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
        END IF;

        IF v_tx.currency = v_functional_currency THEN
            v_rate := 1;
            v_rate_id := NULL;
        ELSE
            SELECT r.rate_id, r.rate_value INTO v_rate_id, v_rate
              FROM public.accounting_select_approved_exchange_rate(
                  v_tx.church_id, v_tx.currency, v_functional_currency, v_transaction_date, 'spot'
              ) r;
            IF NOT FOUND OR v_rate IS NULL OR v_rate <= 0
               OR v_rate::TEXT IN ('NaN','Infinity','-Infinity') THEN
                PERFORM public.accounting_mark_source_event_review(
                    v_tx.church_id, v_source_event_id,
                    'No approved effective spot rate exists for the ticket payment currency on its verified payment date.',
                    'Event-ticket payment requires an approved transaction-date spot rate.',
                    pg_catalog.jsonb_build_object('source_currency',v_tx.currency,'functional_currency',v_functional_currency,'transaction_date',v_transaction_date)
                );
                RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
            END IF;
        END IF;

        v_functional_amount := pg_catalog.round(v_tx.amount * v_rate, v_scale);
        IF v_functional_amount <= 0 OR v_functional_amount::TEXT IN ('NaN','Infinity','-Infinity') THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'Converted ticket payment amount is invalid or rounds to zero.',
                'Event-ticket payment produced an invalid functional-currency amount.',
                pg_catalog.jsonb_build_object('source_amount',v_tx.amount,'exchange_rate',v_rate)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
        END IF;

        IF NOT EXISTS (
            SELECT 1 FROM public.accounting_accounts a
             WHERE a.church_id = v_tx.church_id AND a.id = v_mapping.clearing_account_id
               AND a.account_type='asset' AND a.normal_balance='debit'
               AND a.currency_code=v_functional_currency AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
        ) OR NOT EXISTS (
            SELECT 1 FROM public.accounting_accounts a
             WHERE a.church_id = v_tx.church_id AND a.id = v_mapping.deferred_revenue_account_id
               AND a.account_type='liability' AND a.normal_balance='credit'
               AND a.currency_code=v_functional_currency AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
        ) OR NOT EXISTS (
            SELECT 1 FROM public.accounting_accounts a
             WHERE a.church_id = v_tx.church_id AND a.id = v_mapping.ticket_income_account_id
               AND a.account_type='income' AND a.normal_balance='credit'
               AND a.currency_code=v_functional_currency AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
        ) OR NOT EXISTS (
            SELECT 1 FROM public.accounting_funds f
             WHERE f.church_id = v_tx.church_id AND f.id = v_mapping.fund_id AND f.is_active IS TRUE
        ) OR (v_mapping.department_id IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM public.accounting_departments d
             WHERE d.church_id = v_tx.church_id AND d.id = v_mapping.department_id AND d.is_active IS TRUE
        )) THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'The ticket accounting mapping contains an inactive, non-postable or unsuitable account/fund/department.',
                'Event-ticket deferred-revenue mapping failed live ledger validation.',
                pg_catalog.jsonb_build_object('mapping_id',v_mapping.id,'mapping_version',v_mapping.mapping_version)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
        END IF;

        INSERT INTO public.accounting_event_ticket_accounting_snapshots (
            transaction_id, church_id, order_id, payment_source_event_id,
            mapping_id, mapping_version, clearing_account_id,
            deferred_revenue_account_id, ticket_income_account_id,
            fund_id, department_id, source_amount, source_currency,
            source_currency_minor_unit_exponent,
            functional_currency, exchange_rate, exchange_rate_id, functional_amount
        ) VALUES (
            p_transaction_id, v_tx.church_id, v_order.id, v_source_event_id,
            v_mapping.id, v_mapping.mapping_version, v_mapping.clearing_account_id,
            v_mapping.deferred_revenue_account_id, v_mapping.ticket_income_account_id,
            v_mapping.fund_id, v_mapping.department_id, v_tx.amount, v_tx.currency,
            v_source_scale, v_functional_currency, v_rate, v_rate_id, v_functional_amount
        )
        ON CONFLICT (transaction_id) DO NOTHING;

        SELECT s.* INTO v_snapshot
          FROM public.accounting_event_ticket_accounting_snapshots s
         WHERE s.transaction_id = p_transaction_id
         FOR UPDATE;
    END IF;

    IF v_snapshot.church_id IS DISTINCT FROM v_tx.church_id
       OR v_snapshot.order_id IS DISTINCT FROM v_order.id
       OR v_snapshot.payment_source_event_id IS DISTINCT FROM v_source_event_id
       OR v_snapshot.source_amount IS DISTINCT FROM v_tx.amount
       OR v_snapshot.source_currency IS DISTINCT FROM v_tx.currency
       OR (v_snapshot.source_currency_minor_unit_exponent IS NOT NULL
           AND v_snapshot.source_currency_minor_unit_exponent IS DISTINCT FROM v_source_scale)
       OR (v_snapshot.source_currency_minor_unit_exponent IS NULL
           AND v_tx.currency NOT IN ('UGX','USD'))
       OR v_snapshot.functional_currency IS DISTINCT FROM v_functional_currency THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'The immutable ticket accounting snapshot does not match the verified payment transaction.',
            'Event-ticket payment snapshot integrity validation failed.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    UPDATE public.accounting_source_events
       SET functional_currency = v_snapshot.functional_currency,
           exchange_rate = v_snapshot.exchange_rate,
           functional_amount = v_snapshot.functional_amount,
           error_message = NULL
     WHERE church_id = v_tx.church_id AND id = v_source_event_id;

    SELECT j.id, j.source_type INTO v_journal_id, v_journal_type
      FROM public.accounting_journals j
     WHERE j.church_id = v_tx.church_id AND j.source_event_id = v_source_event_id;
    IF FOUND THEN
        IF v_journal_type IS DISTINCT FROM 'event_ticket_payment' THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'An accounting journal exists for this source event but has an unexpected journal source type.',
                'Event-ticket payment source event is linked to an unexpected journal type.',
                pg_catalog.jsonb_build_object('journal_id',v_journal_id,'journal_source_type',v_journal_type)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'journal_id',v_journal_id,'status','requires_review');
        END IF;
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'journal_id',v_journal_id,'status','journal_created','idempotent_replay',TRUE);
    END IF;

    v_journal_result := public.accounting_event_ticket_create_journal(
        v_tx.church_id,
        v_source_event_id,
        v_transaction_date,
        v_snapshot.functional_currency,
        v_snapshot.functional_amount,
        'event_ticket_payment',
        v_snapshot.clearing_account_id,
        v_snapshot.deferred_revenue_account_id,
        v_snapshot.fund_id,
        v_snapshot.department_id,
        'Deferred event ticket receipt (' || v_tx.merchant_reference || ')',
        'Pesapal clearing for event ticket ' || v_tx.merchant_reference,
        'Deferred ticket revenue for ' || v_tx.merchant_reference
    );

    RETURN v_journal_result || pg_catalog.jsonb_build_object(
        'event_id',v_source_event_id,
        'transaction_id',p_transaction_id,
        'accounting_treatment','deferred_ticket_revenue'
    );
END;
$function$
;

ALTER FUNCTION public.accounting_process_event_ticket_transaction(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_process_event_ticket_transaction(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_process_event_ticket_transaction(uuid) TO service_role;

-- accounting_set_event_ticket_mapping(p_church_id uuid, p_clearing_account_id uuid, p_deferred_revenue_account_id uuid, p_ticket_income_account_id uuid, p_fund_id uuid, p_department_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_set_event_ticket_mapping(p_church_id uuid, p_clearing_account_id uuid, p_deferred_revenue_account_id uuid, p_ticket_income_account_id uuid, p_fund_id uuid, p_department_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_functional_currency TEXT;
    v_mapping_id UUID;
    v_version INTEGER;
    v_action TEXT;
    v_old_snapshot JSONB;
    v_new_snapshot JSONB;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required to configure event-ticket accounting.' USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(p_church_id, 'accounting.journals.create');

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id AND s.setup_completed_at IS NOT NULL
     FOR SHARE;
    IF NOT FOUND OR v_functional_currency NOT IN ('UGX','USD') THEN
        RAISE EXCEPTION 'Completed UGX/USD church accounting setup is required before configuring ticket mappings.' USING ERRCODE = '55000';
    END IF;

    IF p_clearing_account_id IS NULL OR p_deferred_revenue_account_id IS NULL
       OR p_ticket_income_account_id IS NULL OR p_fund_id IS NULL
       OR p_clearing_account_id = p_deferred_revenue_account_id
       OR p_clearing_account_id = p_ticket_income_account_id
       OR p_deferred_revenue_account_id = p_ticket_income_account_id THEN
        RAISE EXCEPTION 'Three distinct ledger accounts and a fund are required.' USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = p_church_id AND a.id = p_clearing_account_id
           AND a.account_type = 'asset' AND a.normal_balance = 'debit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) THEN
        RAISE EXCEPTION 'Pesapal clearing must be an active, direct-posting functional-currency debit asset account.' USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = p_church_id AND a.id = p_deferred_revenue_account_id
           AND a.account_type = 'liability' AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) THEN
        RAISE EXCEPTION 'Deferred ticket revenue must be an active, direct-posting functional-currency credit liability account.' USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = p_church_id AND a.id = p_ticket_income_account_id
           AND a.account_type = 'income' AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) THEN
        RAISE EXCEPTION 'Event ticket income must be an active, direct-posting functional-currency credit income account.' USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_funds f
         WHERE f.church_id = p_church_id AND f.id = p_fund_id AND f.is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'The selected accounting fund must be active and belong to this church.' USING ERRCODE = '23514';
    END IF;

    IF p_department_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounting_departments d
         WHERE d.church_id = p_church_id AND d.id = p_department_id AND d.is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'The selected department must be active and belong to this church.' USING ERRCODE = '23514';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::TEXT, 0));

    SELECT m.id, m.mapping_version,
           pg_catalog.jsonb_build_object(
               'clearing_account_id', m.clearing_account_id,
               'deferred_revenue_account_id', m.deferred_revenue_account_id,
               'ticket_income_account_id', m.ticket_income_account_id,
               'fund_id', m.fund_id,
               'department_id', m.department_id,
               'is_active', m.is_active,
               'mapping_version', m.mapping_version
           )
      INTO v_mapping_id, v_version, v_old_snapshot
      FROM public.accounting_event_ticket_mappings m
     WHERE m.church_id = p_church_id
     FOR UPDATE;

    IF NOT FOUND THEN
        INSERT INTO public.accounting_event_ticket_mappings (
            church_id, clearing_account_id, deferred_revenue_account_id,
            ticket_income_account_id, fund_id, department_id,
            is_active, created_by, updated_by
        ) VALUES (
            p_church_id, p_clearing_account_id, p_deferred_revenue_account_id,
            p_ticket_income_account_id, p_fund_id, p_department_id,
            TRUE, v_actor, v_actor
        ) RETURNING id, mapping_version INTO v_mapping_id, v_version;
        v_action := 'created';
    ELSE
        UPDATE public.accounting_event_ticket_mappings
           SET clearing_account_id = p_clearing_account_id,
               deferred_revenue_account_id = p_deferred_revenue_account_id,
               ticket_income_account_id = p_ticket_income_account_id,
               fund_id = p_fund_id,
               department_id = p_department_id,
               is_active = TRUE,
               mapping_version = mapping_version + 1,
               updated_by = v_actor,
               updated_at = pg_catalog.clock_timestamp()
         WHERE id = v_mapping_id
         RETURNING mapping_version INTO v_version;
        v_action := 'updated';
    END IF;

    SELECT pg_catalog.jsonb_build_object(
        'clearing_account_id', m.clearing_account_id,
        'deferred_revenue_account_id', m.deferred_revenue_account_id,
        'ticket_income_account_id', m.ticket_income_account_id,
        'fund_id', m.fund_id,
        'department_id', m.department_id,
        'is_active', m.is_active,
        'mapping_version', m.mapping_version,
        'functional_currency', v_functional_currency
    ) INTO v_new_snapshot
      FROM public.accounting_event_ticket_mappings m
     WHERE m.id = v_mapping_id;

    INSERT INTO public.accounting_event_ticket_mapping_audit (
        church_id, mapping_id, actor_user_id, action, old_snapshot, new_snapshot
    ) VALUES (
        p_church_id, v_mapping_id, v_actor, v_action, v_old_snapshot, v_new_snapshot
    );

    RETURN pg_catalog.jsonb_build_object(
        'mapping_id', v_mapping_id,
        'mapping_version', v_version,
        'action', v_action,
        'functional_currency', v_functional_currency
    );
END;
$function$
;

ALTER FUNCTION public.accounting_set_event_ticket_mapping(uuid, uuid, uuid, uuid, uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_set_event_ticket_mapping(uuid, uuid, uuid, uuid, uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_set_event_ticket_mapping(uuid, uuid, uuid, uuid, uuid, uuid) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15e-reporting-currency-function-reference.sql
-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_code text:=NULLIF(pg_catalog.upper(pg_catalog.btrim(p_reporting_currency)),'');
        v_old text;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.settings.manage');
    IF v_code IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounting_church_currencies cc
        JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
        WHERE cc.church_id=p_church_id AND cc.currency_code=v_code
          AND cc.is_enabled IS TRUE AND c.is_current IS TRUE
          AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Reporting currency must be enabled and platform-supported for this church.' USING ERRCODE='23514';
    END IF;
    SELECT s.reporting_currency INTO v_old
      FROM public.accounting_settings s WHERE s.church_id=p_church_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church accounting has not been initialized.' USING ERRCODE='55000'; END IF;
    IF v_old IS NOT DISTINCT FROM v_code THEN RETURN; END IF;

    UPDATE public.accounting_settings SET reporting_currency=v_code WHERE church_id=p_church_id;
    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'reporting_currency_updated','accounting_settings',NULL,
        'Reporting currency updated. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('old_reporting_currency',v_old,
          'new_reporting_currency',v_code,'reason',pg_catalog.btrim(p_reason))
    );
END;
$function$
;

ALTER FUNCTION public.accounting_update_reporting_currency(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_update_reporting_currency(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_update_reporting_currency(uuid, text, text) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15f-trial-balance-live-reference.sql
-- Live Staging multicurrency-aware trial balance RPC.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false

CREATE OR REPLACE FUNCTION public.accounting_trial_balance(p_church_id uuid, p_start_date date, p_end_date date, p_fund_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(row_kind text, account_id uuid, account_code text, account_name text, account_type text, normal_balance text, is_active boolean, functional_currency text, opening_debit numeric, opening_credit numeric, period_debits numeric, period_credits numeric, closing_debit numeric, closing_credit numeric, is_balanced boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_functional_currency TEXT;
BEGIN
    IF p_church_id IS NULL OR p_start_date IS NULL OR p_end_date IS NULL THEN
        RAISE EXCEPTION 'Church and reporting start/end dates are required.'
            USING ERRCODE = '22023';
    END IF;

    IF p_start_date > p_end_date THEN
        RAISE EXCEPTION 'Reporting start date cannot be after reporting end date.'
            USING ERRCODE = '22023';
    END IF;

    -- Reuse the existing church-scoped authorization check. This verifies the
    -- authenticated actor, active church membership, approved church status,
    -- and accounting.reports.read permission.
    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.reports.read'
    );

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id;

    IF NOT FOUND OR v_functional_currency IS NULL THEN
        RAISE EXCEPTION 'Initialized accounting settings and functional currency were not found.'
            USING ERRCODE = '55000';
    END IF;

    -- Validate the functional currency against the current, platform-supported
    -- ISO currency catalogue. Amounts below are already functional-currency
    -- snapshots; native and transaction currency amounts are never added here.
    PERFORM public.accounting_currency_minor_unit(v_functional_currency);

    IF p_fund_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
          FROM public.accounting_funds AS f
         WHERE f.church_id = p_church_id
           AND f.id = p_fund_id
    ) THEN
        RAISE EXCEPTION 'Selected fund does not belong to this church.'
            USING ERRCODE = '22023';
    END IF;

    -- Never combine functional amounts from different functional currencies.
    -- If the church has historical posted ledger entries in another functional
    -- currency, stop and require a formally designed conversion/restatement path.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals AS j
         WHERE j.church_id = p_church_id
           AND j.status IN ('posted', 'reversed')
           AND j.journal_date <= p_end_date
           AND j.functional_currency IS DISTINCT FROM v_functional_currency
    ) THEN
        RAISE EXCEPTION 'Posted journal history contains a different functional currency. A Trial Balance cannot safely combine those amounts.'
            USING ERRCODE = '55000';
    END IF;

    RETURN QUERY
    WITH ledger_activity AS (
        SELECT
            jl.account_id,
            COALESCE(
                pg_catalog.sum(
                    CASE
                        WHEN j.journal_date < p_start_date
                        THEN jl.debit_amount - jl.credit_amount
                        ELSE 0::NUMERIC
                    END
                ),
                0::NUMERIC
            ) AS opening_net,
            COALESCE(
                pg_catalog.sum(
                    CASE
                        WHEN j.journal_date >= p_start_date
                         AND j.journal_date <= p_end_date
                        THEN jl.debit_amount
                        ELSE 0::NUMERIC
                    END
                ),
                0::NUMERIC
            ) AS period_debits,
            COALESCE(
                pg_catalog.sum(
                    CASE
                        WHEN j.journal_date >= p_start_date
                         AND j.journal_date <= p_end_date
                        THEN jl.credit_amount
                        ELSE 0::NUMERIC
                    END
                ),
                0::NUMERIC
            ) AS period_credits
        FROM public.accounting_journals AS j
        JOIN public.accounting_journal_lines AS jl
          ON jl.church_id = j.church_id
         AND jl.journal_id = j.id
        WHERE j.church_id = p_church_id
          AND j.status IN ('posted', 'reversed')
          AND j.journal_date <= p_end_date
          AND (p_fund_id IS NULL OR jl.fund_id = p_fund_id)
        GROUP BY jl.account_id
    ),
    account_balances AS (
        SELECT
            a.id AS account_id,
            a.account_code,
            a.account_name,
            a.account_type,
            a.normal_balance,
            a.is_active,
            v_functional_currency AS functional_currency,
            GREATEST(COALESCE(la.opening_net, 0::NUMERIC), 0::NUMERIC) AS opening_debit,
            GREATEST(-COALESCE(la.opening_net, 0::NUMERIC), 0::NUMERIC) AS opening_credit,
            COALESCE(la.period_debits, 0::NUMERIC) AS period_debits,
            COALESCE(la.period_credits, 0::NUMERIC) AS period_credits,
            GREATEST(
                COALESCE(la.opening_net, 0::NUMERIC)
                  + COALESCE(la.period_debits, 0::NUMERIC)
                  - COALESCE(la.period_credits, 0::NUMERIC),
                0::NUMERIC
            ) AS closing_debit,
            GREATEST(
                -(
                    COALESCE(la.opening_net, 0::NUMERIC)
                      + COALESCE(la.period_debits, 0::NUMERIC)
                      - COALESCE(la.period_credits, 0::NUMERIC)
                ),
                0::NUMERIC
            ) AS closing_credit
        FROM public.accounting_accounts AS a
        LEFT JOIN ledger_activity AS la
          ON la.account_id = a.id
        WHERE a.church_id = p_church_id
          AND (
              (a.is_active IS TRUE AND a.allow_direct_posting IS TRUE)
              OR la.account_id IS NOT NULL
          )
    ),
    totals AS (
        SELECT
            COALESCE(pg_catalog.sum(ab.opening_debit), 0::NUMERIC) AS opening_debit,
            COALESCE(pg_catalog.sum(ab.opening_credit), 0::NUMERIC) AS opening_credit,
            COALESCE(pg_catalog.sum(ab.period_debits), 0::NUMERIC) AS period_debits,
            COALESCE(pg_catalog.sum(ab.period_credits), 0::NUMERIC) AS period_credits,
            COALESCE(pg_catalog.sum(ab.closing_debit), 0::NUMERIC) AS closing_debit,
            COALESCE(pg_catalog.sum(ab.closing_credit), 0::NUMERIC) AS closing_credit
        FROM account_balances AS ab
    ),
    report_rows AS (
        SELECT
            0 AS sort_order,
            'account'::TEXT AS row_kind,
            ab.account_id,
            ab.account_code,
            ab.account_name,
            ab.account_type,
            ab.normal_balance,
            ab.is_active,
            ab.functional_currency,
            ab.opening_debit,
            ab.opening_credit,
            ab.period_debits,
            ab.period_credits,
            ab.closing_debit,
            ab.closing_credit,
            NULL::BOOLEAN AS is_balanced
        FROM account_balances AS ab

        UNION ALL

        SELECT
            1 AS sort_order,
            'total'::TEXT AS row_kind,
            NULL::UUID AS account_id,
            NULL::TEXT AS account_code,
            'TOTAL'::TEXT AS account_name,
            NULL::TEXT AS account_type,
            NULL::TEXT AS normal_balance,
            NULL::BOOLEAN AS is_active,
            v_functional_currency AS functional_currency,
            t.opening_debit,
            t.opening_credit,
            t.period_debits,
            t.period_credits,
            t.closing_debit,
            t.closing_credit,
            (
                t.opening_debit = t.opening_credit
                AND t.period_debits = t.period_credits
                AND t.closing_debit = t.closing_credit
            ) AS is_balanced
        FROM totals AS t
    )
    SELECT
        rr.row_kind,
        rr.account_id,
        rr.account_code,
        rr.account_name,
        rr.account_type,
        rr.normal_balance,
        rr.is_active,
        rr.functional_currency,
        rr.opening_debit,
        rr.opening_credit,
        rr.period_debits,
        rr.period_credits,
        rr.closing_debit,
        rr.closing_credit,
        rr.is_balanced
    FROM report_rows AS rr
    ORDER BY rr.sort_order, rr.account_code NULLS LAST;
END;
$function$
;

ALTER FUNCTION public.accounting_trial_balance(uuid, date, date, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_trial_balance(uuid, date, date, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_trial_balance(uuid, date, date, uuid) TO authenticated;

-- Protect source-event amount, currency and order-time precision snapshots.
CREATE TRIGGER accounting_source_events_currency_precision_guard_trg
    BEFORE INSERT OR UPDATE ON public.accounting_source_events
    FOR EACH ROW
    EXECUTE FUNCTION public.accounting_source_event_currency_precision_guard();

COMMIT;

        )
        OR
        (
          event_type = ANY (ARRAY['payment_completed','payment_reversed'])
          AND source_currency = ANY (ARRAY['UGX','USD'])
        )
      ),
    ADD CONSTRAINT accounting_source_events_source_precision_chk
      CHECK (
        source_currency_minor_unit_exponent BETWEEN 0 AND 4
        AND source_amount = pg_catalog.round(
          source_amount,source_currency_minor_unit_exponent::integer
        )
      ),
    ADD CONSTRAINT accounting_source_events_source_currency_catalog_fk
      FOREIGN KEY (source_currency)
      REFERENCES public.accounting_currency_catalog(currency_code)
      ON DELETE RESTRICT;

ALTER TABLE public.accounting_audit_log
    DROP CONSTRAINT accounting_audit_log_entity_chk,
    ADD CONSTRAINT accounting_audit_log_entity_chk
      CHECK (entity_type = ANY (ARRAY[
        'church_setup','accounting_settings','department','fund','accounting_period',
        'account','journal','giving_category_mapping','source_event','budget',
        'budget_line','budget_allocation','church_currency','exchange_rate',
        'fx_account_config','reconciliation_account','reconciliation_statement',
        'reconciliation_statement_line','reconciliation','reconciliation_match',
        'fx_valuation_run','fx_valuation_item','fund_net_asset_mapping','fiscal_year_close'
      ]));

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/14b-source-event-currency-precision-guard-reference.sql
-- Live Staging source-event precision guard.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false

CREATE OR REPLACE FUNCTION public.accounting_source_event_currency_precision_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_minor_unit SMALLINT;
    v_order_amount NUMERIC;
    v_order_currency TEXT;
    v_verified_event_at TIMESTAMPTZ;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        -- Source identity and payment-time amount/currency are evidence, not
        -- mutable processing state. Only workflow fields may evolve. The one
        -- deliberate exception is a first-time provider timestamp fill for a
        -- donation/payment source event: the existing donation processor uses
        -- COALESCE(source_event_at, verified_provider_timestamp) when an earlier
        -- callback arrived before Pesapal supplied its completion/reversal time.
        IF NEW.church_id IS DISTINCT FROM OLD.church_id
           OR NEW.source_type IS DISTINCT FROM OLD.source_type
           OR NEW.source_transaction_id IS DISTINCT FROM OLD.source_transaction_id
           OR NEW.event_type IS DISTINCT FROM OLD.event_type
           OR NEW.source_reference IS DISTINCT FROM OLD.source_reference
           OR NEW.source_amount IS DISTINCT FROM OLD.source_amount
           OR NEW.source_currency IS DISTINCT FROM OLD.source_currency
           OR NEW.source_currency_minor_unit_exponent IS DISTINCT FROM OLD.source_currency_minor_unit_exponent THEN
            RAISE EXCEPTION 'Accounting source-event identity, amount, currency and precision snapshots are immutable.'
                USING ERRCODE = '55000';
        END IF;

        IF NEW.source_event_at IS DISTINCT FROM OLD.source_event_at THEN
            IF OLD.source_event_at IS NOT NULL
               OR NEW.source_event_at IS NULL
               OR NEW.event_type NOT IN ('payment_completed', 'payment_reversed') THEN
                RAISE EXCEPTION 'A source-event timestamp is immutable once set; only its first verified donation/payment timestamp may be filled.'
                    USING ERRCODE = '55000';
            END IF;

            SELECT CASE NEW.event_type
                       WHEN 'payment_completed' THEN t.pesapal_completed_at
                       WHEN 'payment_reversed' THEN t.pesapal_reversed_at
                   END
              INTO v_verified_event_at
              FROM public.transactions t
             WHERE t.church_id = NEW.church_id
               AND t.id = NEW.source_transaction_id
               AND pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
               AND t.payment_type IS DISTINCT FROM 'event_ticket';

            IF NOT FOUND
               OR v_verified_event_at IS NULL
               OR NEW.source_event_at IS DISTINCT FROM v_verified_event_at THEN
                RAISE EXCEPTION 'The first source-event timestamp must match the transaction''s verified Pesapal timestamp.'
                    USING ERRCODE = '23514';
            END IF;
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.event_type IN (
        'ticket_payment_completed',
        'ticket_payment_reversed',
        'ticket_revenue_recognized'
    ) THEN
        SELECT o.currency_minor_unit_exponent, o.amount, o.currency_code
          INTO v_minor_unit, v_order_amount, v_order_currency
          FROM public.event_ticket_orders o
         WHERE o.church_id = NEW.church_id
           AND o.transaction_id = NEW.source_transaction_id
         FOR SHARE;

        IF NOT FOUND OR v_minor_unit IS NULL THEN
            RAISE EXCEPTION 'A ticket source event requires its immutable ticket-order currency precision snapshot.'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.source_currency IS DISTINCT FROM v_order_currency
           OR NEW.source_amount IS DISTINCT FROM v_order_amount THEN
            RAISE EXCEPTION 'Ticket source-event amount and currency must match the immutable ticket order.'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        -- Existing giving/payment source-event types remain UGX/USD-only under
        -- the source-event constraint; this helper only adds their precision snapshot.
        v_minor_unit := public.accounting_currency_minor_unit(NEW.source_currency);
    END IF;

    IF NEW.source_currency_minor_unit_exponent IS NULL THEN
        NEW.source_currency_minor_unit_exponent := v_minor_unit;
    ELSIF NEW.source_currency_minor_unit_exponent IS DISTINCT FROM v_minor_unit THEN
        RAISE EXCEPTION 'Source-event precision does not match the authoritative currency precision snapshot.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_amount IS NULL OR NEW.source_amount <= 0
       OR NEW.source_amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR NEW.source_currency_minor_unit_exponent < 0
       OR NEW.source_currency_minor_unit_exponent > 4
       OR NEW.source_amount <> pg_catalog.round(
            NEW.source_amount, NEW.source_currency_minor_unit_exponent
       ) THEN
        RAISE EXCEPTION 'Source-event amount does not match its ISO currency minor-unit precision.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_source_event_currency_precision_guard() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_source_event_currency_precision_guard() FROM PUBLIC, anon, authenticated, service_role;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15a-reconciliation-account-and-statement-functions-reference.sql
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

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15b-reconciliation-workflow-functions-reference.sql
-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_approve_reconciliation(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_approve_reconciliation(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_prepared_by UUID;
    v_submitted_by UUID;
    v_statement_id UUID;
    v_ledger_account_id UUID;
    v_account_kind TEXT;
    v_statement_type TEXT;
    v_start_date DATE;
    v_end_date DATE;
    v_statement_opening NUMERIC(20,4);
    v_statement_closing NUMERIC(20,4);
    v_has_prior_completed BOOLEAN := FALSE;
    v_saved_opening NUMERIC(20,4);
    v_saved_closing NUMERIC(20,4);
    v_current_opening NUMERIC(20,4);
    v_current_closing NUMERIC(20,4);
    v_outstanding_ledger_balance NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.approve');

    SELECT r.status, r.prepared_by, r.submitted_by, r.statement_id,
           a.ledger_account_id, a.account_kind, s.statement_type,
           s.statement_start_date, s.statement_end_date, s.opening_balance, s.closing_balance,
           r.ledger_opening_balance, r.ledger_closing_balance
      INTO v_status, v_prepared_by, v_submitted_by, v_statement_id,
           v_ledger_account_id, v_account_kind, v_statement_type,
           v_start_date, v_end_date, v_statement_opening, v_statement_closing,
           v_saved_opening, v_saved_closing
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE OF r, s;

    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = (
               SELECT r.reconciliation_account_id
                 FROM public.accounting_reconciliations r
                WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
           )
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date = v_start_date - 1
    ) INTO v_has_prior_completed;

    IF v_status <> 'submitted' THEN
        RAISE EXCEPTION 'Only submitted reconciliations can be approved' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by = v_actor OR v_submitted_by = v_actor THEN
        RAISE EXCEPTION 'The preparer/submitter cannot approve their own reconciliation' USING ERRCODE = '42501';
    END IF;

    IF v_statement_type IN ('bank_statement', 'mobile_money_statement') AND EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_statement_lines sl
          LEFT JOIN public.accounting_reconciliation_matches m
            ON m.church_id = sl.church_id
           AND m.statement_line_id = sl.id
           AND m.reconciliation_id = p_reconciliation_id
         WHERE sl.church_id = v_church_id AND sl.statement_id = v_statement_id
         GROUP BY sl.id, sl.amount
        HAVING COALESCE(pg_catalog.sum(m.matched_amount), 0) <> sl.amount
    ) THEN
        RAISE EXCEPTION 'Statement matching changed or is incomplete; return the reconciliation for correction' USING ERRCODE = '23514';
    END IF;

    v_current_opening := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_start_date, TRUE
    );
    v_current_closing := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_end_date, FALSE
    );

    IF v_account_kind IN ('bank', 'mobile_money') THEN
        SELECT COALESCE(pg_catalog.sum(
            CASE WHEN jl.debit_amount > 0
                 THEN jl.debit_amount - COALESCE(used_matches.matched_amount, 0)
                 ELSE -(jl.credit_amount - COALESCE(used_matches.matched_amount, 0))
            END
        ), 0)::NUMERIC(20,4)
          INTO v_outstanding_ledger_balance
          FROM public.accounting_journal_lines jl
          JOIN public.accounting_journals j
            ON j.church_id = jl.church_id AND j.id = jl.journal_id
          LEFT JOIN (
              SELECT m.church_id, m.journal_line_id,
                     pg_catalog.sum(m.matched_amount) AS matched_amount
                FROM public.accounting_reconciliation_matches m
                JOIN public.accounting_reconciliations mr
                  ON mr.church_id = m.church_id AND mr.id = m.reconciliation_id
               WHERE m.church_id = v_church_id
                 AND mr.status <> 'cancelled'
               GROUP BY m.church_id, m.journal_line_id
          ) used_matches
            ON used_matches.church_id = jl.church_id
           AND used_matches.journal_line_id = jl.id
         WHERE jl.church_id = v_church_id
           AND jl.account_id = v_ledger_account_id
           AND j.status IN ('posted', 'reversed')
           AND j.journal_date <= v_end_date;
    END IF;

    IF v_current_opening IS DISTINCT FROM v_saved_opening
       OR v_current_closing IS DISTINCT FROM v_saved_closing THEN
        RAISE EXCEPTION 'The posted ledger changed after submission. Return and resubmit the reconciliation so its balances can be refreshed.' USING ERRCODE = '23514';
    END IF;

    IF v_account_kind IN ('bank', 'mobile_money')
       AND (v_current_closing - v_statement_closing)
             IS DISTINCT FROM v_outstanding_ledger_balance THEN
        RAISE EXCEPTION 'Closing ledger-to-bank difference (%) no longer equals the signed net of outstanding ledger items (%). Return and resubmit after correcting the reconciliation.',
            (v_current_closing - v_statement_closing), v_outstanding_ledger_balance
            USING ERRCODE = '23514';
    END IF;

    IF v_account_kind IN ('bank', 'mobile_money')
       AND v_has_prior_completed IS NOT TRUE
       AND v_current_opening IS DISTINCT FROM v_statement_opening THEN
        RAISE EXCEPTION 'The first reconciliation opening balance no longer agrees with the posted ledger. Return and correct the opening journal before approval.' USING ERRCODE = '23514';
    END IF;

    IF v_account_kind = 'cash' AND v_current_closing <> v_statement_closing THEN
        RAISE EXCEPTION 'Cash count no longer agrees with the posted ledger closing balance' USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'approved',
           approved_by = v_actor,
           approved_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    UPDATE public.accounting_reconciliation_statements
       SET status = 'reconciled'
     WHERE church_id = v_church_id AND id = v_statement_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_approved', 'reconciliation', p_reconciliation_id,
        'Reconciliation approved by an independent Financial Approver.',
        pg_catalog.jsonb_build_object(
            'ledger_opening_balance', v_current_opening,
            'statement_opening_balance', v_statement_opening,
            'opening_difference', v_current_opening - v_statement_opening,
            'ledger_closing_balance', v_current_closing,
            'statement_closing_balance', v_statement_closing,
            'closing_difference', v_current_closing - v_statement_closing,
            'net_outstanding_ledger_balance', v_outstanding_ledger_balance
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_approve_reconciliation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_reconciliation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_reconciliation(uuid) TO authenticated;

-- accounting_approve_reconciliation_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_approve_reconciliation_v2(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text;
    v_prepared uuid; v_submitted uuid; v_statement uuid; v_ledger uuid; v_kind text; v_type text;
    v_currency text; v_functional text; v_start date; v_end date;
    v_statement_open numeric(20,4); v_statement_close numeric(20,4);
    v_saved_open_native numeric(20,4); v_saved_close_native numeric(20,4);
    v_saved_open_functional numeric(20,4); v_saved_close_functional numeric(20,4);
    v_open_native numeric(20,4); v_close_native numeric(20,4);
    v_open_functional numeric(20,4); v_close_functional numeric(20,4);
    v_outstanding numeric(20,4):=0; v_prior_end date; v_prior_close numeric(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.approve');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.reconciliation_account_id,r.status,r.prepared_by,r.submitted_by,r.statement_id,
           ra.ledger_account_id,ra.account_kind,ra.currency,s.statement_type,
           s.statement_start_date,s.statement_end_date,s.opening_balance,s.closing_balance,
           cfg.functional_currency,r.ledger_opening_balance,r.ledger_closing_balance,
           r.functional_ledger_opening_balance,r.functional_ledger_closing_balance
      INTO v_account,v_status,v_prepared,v_submitted,v_statement,v_ledger,v_kind,v_currency,v_type,
           v_start,v_end,v_statement_open,v_statement_close,v_functional,
           v_saved_open_native,v_saved_close_native,v_saved_open_functional,v_saved_close_functional
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE OF r,s;
    IF v_status<>'submitted' THEN RAISE EXCEPTION 'Only submitted reconciliations can be approved.' USING ERRCODE='55000'; END IF;
    IF v_actor=v_prepared OR v_actor=v_submitted THEN RAISE EXCEPTION 'The preparer/submitter cannot approve their own reconciliation.' USING ERRCODE='42501'; END IF;
    IF v_type IN ('bank_statement','mobile_money_statement') AND EXISTS(
      SELECT 1 FROM public.accounting_reconciliation_statement_lines sl
      LEFT JOIN public.accounting_reconciliation_matches m
        ON m.church_id=sl.church_id AND m.reconciliation_id=p_reconciliation_id AND m.statement_line_id=sl.id
      WHERE sl.church_id=v_church AND sl.statement_id=v_statement
      GROUP BY sl.id,sl.amount
      HAVING COALESCE(pg_catalog.sum(m.matched_amount),0)<>sl.amount
    ) THEN RAISE EXCEPTION 'Statement matching is incomplete or has changed; return the reconciliation for correction.' USING ERRCODE='23514'; END IF;

    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements s ON s.church_id=pr.church_id AND s.id=pr.statement_id
     WHERE pr.church_id=v_church AND pr.reconciliation_account_id=v_account AND pr.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;
    v_open_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);
    v_open_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);
    IF v_open_native IS DISTINCT FROM v_saved_open_native OR v_close_native IS DISTINCT FROM v_saved_close_native
       OR v_open_functional IS DISTINCT FROM v_saved_open_functional OR v_close_functional IS DISTINCT FROM v_saved_close_functional THEN
      RAISE EXCEPTION 'Native or functional ledger changed after submission. Return and resubmit to refresh the snapshots.' USING ERRCODE='23514';
    END IF;
    IF v_kind IN ('bank','mobile_money') THEN
      IF v_prior_end IS NULL AND v_open_native IS DISTINCT FROM v_statement_open THEN
        RAISE EXCEPTION 'First statement opening balance no longer agrees with native ledger opening.' USING ERRCODE='23514';
      ELSIF v_prior_end IS NOT NULL AND (v_start<>v_prior_end+1 OR v_statement_open IS DISTINCT FROM v_prior_close OR v_open_native IS DISTINCT FROM v_statement_open) THEN
        RAISE EXCEPTION 'Prior completed statement continuity or native opening balance no longer agrees.' USING ERRCODE='23514';
      END IF;
      SELECT COALESCE(pg_catalog.sum(CASE WHEN jl.account_debit_amount>0
          THEN jl.account_debit_amount-COALESCE(used.amount,0)
          ELSE -(jl.account_credit_amount-COALESCE(used.amount,0)) END),0)::numeric(20,4)
        INTO v_outstanding
        FROM public.accounting_journal_lines jl
        JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
        LEFT JOIN LATERAL (SELECT public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id) AS amount) used ON TRUE
       WHERE jl.church_id=v_church AND jl.account_id=v_ledger
         AND j.status IN ('posted','reversed') AND j.journal_date<=v_end
         AND jl.account_movement_basis<>'fx_revaluation'
         AND (jl.account_debit_amount>0 OR jl.account_credit_amount>0);
      IF (v_close_native-v_statement_close) IS DISTINCT FROM v_outstanding THEN
        RAISE EXCEPTION 'Native closing difference (%) does not equal remaining signed native ledger movements (%).',
          v_close_native-v_statement_close,v_outstanding USING ERRCODE='23514';
      END IF;
    ELSIF v_kind='cash' AND v_close_native IS DISTINCT FROM v_statement_close THEN
      RAISE EXCEPTION 'Cash count no longer agrees with native ledger closing balance.' USING ERRCODE='23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status='approved',approved_by=v_actor,approved_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    UPDATE public.accounting_reconciliation_statements SET status='reconciled'
     WHERE church_id=v_church AND id=v_statement;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_approved','reconciliation',p_reconciliation_id,
      'Native-currency reconciliation independently approved; completion remains a separate step.',
      pg_catalog.jsonb_build_object('native_currency',v_currency,'functional_currency',v_functional,
        'statement_opening_native',v_statement_open,'statement_closing_native',v_statement_close,
        'ledger_opening_native',v_open_native,'ledger_closing_native',v_close_native,
        'ledger_opening_functional',v_open_functional,'ledger_closing_functional',v_close_functional,
        'signed_unmatched_native_movements',v_outstanding,
        'native_opening_difference',v_open_native-v_statement_open,
        'native_closing_difference',v_close_native-v_statement_close));
END;
$function$
;

ALTER FUNCTION public.accounting_approve_reconciliation_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_reconciliation_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_reconciliation_v2(uuid) TO authenticated;

-- accounting_cancel_reconciliation(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_cancel_reconciliation(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_statement_id UUID;
    v_prepared_by UUID;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Cancellation reason must contain 10 to 500 characters' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT r.status, r.statement_id, r.prepared_by
      INTO v_status, v_statement_id, v_prepared_by
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Only draft or returned reconciliations can be cancelled' USING ERRCODE = '55000';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'cancelled',
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    UPDATE public.accounting_reconciliation_statements
       SET status = 'voided'
     WHERE church_id = v_church_id AND id = v_statement_id AND status = 'imported';

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_cancelled', 'reconciliation', p_reconciliation_id,
        'Draft/returned reconciliation cancelled by an authorized finance user.',
        pg_catalog.jsonb_build_object(
            'statement_id', v_statement_id,
            'prepared_by', v_prepared_by,
            'reason', pg_catalog.btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_cancel_reconciliation(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_cancel_reconciliation(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_cancel_reconciliation(uuid, text) TO authenticated;

-- accounting_cancel_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_cancel_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_statement uuid; v_prepared uuid;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
      RAISE EXCEPTION 'Cancellation reason must contain 10–500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.statement_id,r.prepared_by INTO v_status,v_statement,v_prepared
      FROM public.accounting_reconciliations r WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status NOT IN ('draft','returned') THEN
      RAISE EXCEPTION 'Only draft or returned reconciliations can be cancelled. A submitted item must first be returned by an independent approver.' USING ERRCODE='55000';
    END IF;
    UPDATE public.accounting_reconciliations SET status='cancelled',updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    UPDATE public.accounting_reconciliation_statements SET status='voided'
     WHERE church_id=v_church AND id=v_statement AND status='imported';
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_cancelled','reconciliation',p_reconciliation_id,
      'Draft/returned native-currency reconciliation cancelled; match history retained for audit.',
      pg_catalog.jsonb_build_object('statement_id',v_statement,'prepared_by',v_prepared,'reason',pg_catalog.btrim(p_reason)));
END;
$function$
;

ALTER FUNCTION public.accounting_cancel_reconciliation_v2(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_cancel_reconciliation_v2(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_cancel_reconciliation_v2(uuid, text) TO authenticated;

-- accounting_complete_reconciliation(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_complete_reconciliation(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_prepared_by UUID;
    v_approved_by UUID;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    SELECT r.status, r.prepared_by, r.approved_by
      INTO v_status, v_prepared_by, v_approved_by
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE;

    IF v_status <> 'approved' THEN
        RAISE EXCEPTION 'Only an approved reconciliation can be completed' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by = v_actor THEN
        RAISE EXCEPTION 'The preparer cannot complete their own reconciliation' USING ERRCODE = '42501';
    END IF;
    IF v_approved_by = v_actor
       AND public.has_church_financial_permission(v_church_id, 'accounting.reconciliation.approve') THEN
        PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.approve');
    ELSE
        PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'completed',
           completed_by = v_actor,
           completed_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_completed', 'reconciliation', p_reconciliation_id,
        'Approved reconciliation finalized and locked.',
        pg_catalog.jsonb_build_object('completed_by', v_actor)
    );
END;
$function$
;

ALTER FUNCTION public.accounting_complete_reconciliation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_complete_reconciliation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_complete_reconciliation(uuid) TO authenticated;

-- accounting_complete_reconciliation_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_complete_reconciliation_v2(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_prepared uuid; v_approved uuid;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.prepared_by,r.approved_by INTO v_status,v_prepared,v_approved
      FROM public.accounting_reconciliations r WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status<>'approved' THEN RAISE EXCEPTION 'Only an approved reconciliation can be completed.' USING ERRCODE='55000'; END IF;
    IF v_prepared=v_actor THEN RAISE EXCEPTION 'The preparer cannot complete their own reconciliation.' USING ERRCODE='42501'; END IF;
    IF v_approved=v_actor AND public.has_church_financial_permission(v_church,'accounting.reconciliation.approve') THEN
      PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.approve');
    ELSE
      PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    END IF;
    UPDATE public.accounting_reconciliations
       SET status='completed',completed_by=v_actor,completed_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_completed','reconciliation',p_reconciliation_id,
      'Approved native-currency reconciliation completed and locked.',pg_catalog.jsonb_build_object('completed_by',v_actor));
END;
$function$
;

ALTER FUNCTION public.accounting_complete_reconciliation_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_complete_reconciliation_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_complete_reconciliation_v2(uuid) TO authenticated;

-- accounting_create_reconciliation(p_statement_id uuid, p_period_id uuid, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_reconciliation(p_statement_id uuid, p_period_id uuid, p_notes text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_account_id UUID;
    v_statement_status TEXT;
    v_statement_start DATE;
    v_statement_end DATE;
    v_statement_opening NUMERIC(20,4);
    v_statement_closing NUMERIC(20,4);
    v_statement_type TEXT;
    v_statement_currency TEXT;
    v_account_currency TEXT;
    v_account_active BOOLEAN;
    v_period_start DATE;
    v_period_end DATE;
    v_functional_currency TEXT;
    v_new_id UUID;
BEGIN
    IF v_actor IS NULL OR p_statement_id IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, statement, and accounting period are required' USING ERRCODE = '42501';
    END IF;

    SELECT s.church_id INTO v_church_id
      FROM public.accounting_reconciliation_statements s
     WHERE s.id = p_statement_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT s.reconciliation_account_id, s.status, s.statement_start_date,
           s.statement_end_date, s.opening_balance, s.closing_balance,
           s.statement_type, s.currency, a.currency, a.is_active
      INTO v_account_id, v_statement_status, v_statement_start,
           v_statement_end, v_statement_opening, v_statement_closing,
           v_statement_type, v_statement_currency, v_account_currency, v_account_active
      FROM public.accounting_reconciliation_statements s
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = s.church_id AND a.id = s.reconciliation_account_id
     WHERE s.church_id = v_church_id AND s.id = p_statement_id
     FOR UPDATE OF s, a;

    IF v_statement_status <> 'imported' OR v_account_active IS NOT TRUE THEN
        RAISE EXCEPTION 'Only an imported statement for an active reconciliation account can be reconciled' USING ERRCODE = '55000';
    END IF;

    IF v_statement_currency IS DISTINCT FROM v_account_currency THEN
        RAISE EXCEPTION 'Statement and reconciliation account currencies do not match' USING ERRCODE = '23514';
    END IF;

    SELECT p.start_date, p.end_date
      INTO v_period_start, v_period_end
      FROM public.accounting_periods p
     WHERE p.church_id = v_church_id AND p.id = p_period_id
     FOR SHARE;

    IF NOT FOUND OR v_period_start > v_statement_start OR v_period_end < v_statement_end THEN
        RAISE EXCEPTION 'One accounting period must fully contain the statement date range' USING ERRCODE = '23514';
    END IF;

    SELECT s.functional_currency INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id = v_church_id;

    IF v_statement_currency IS DISTINCT FROM v_functional_currency THEN
        RAISE EXCEPTION 'Statement currency must match the church functional currency' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_statements earlier_s
         WHERE earlier_s.church_id = v_church_id
           AND earlier_s.reconciliation_account_id = v_account_id
           AND earlier_s.status = 'imported'
           AND earlier_s.id <> p_statement_id
           AND earlier_s.statement_start_date < v_statement_start
    ) THEN
        RAISE EXCEPTION 'Complete or void the earlier imported statement for this account first' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = v_account_id
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date >= v_statement_start
    ) THEN
        RAISE EXCEPTION 'Reconciliations for this account must be completed in chronological order without overlapping statement dates' USING ERRCODE = '23514';
    END IF;

    IF p_notes IS NOT NULL AND pg_catalog.length(p_notes) > 2000 THEN
        RAISE EXCEPTION 'Notes cannot exceed 2,000 characters' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.accounting_reconciliations (
        church_id, reconciliation_account_id, statement_id, period_id,
        status, statement_opening_balance, statement_closing_balance,
        prepared_by, notes
    ) VALUES (
        v_church_id, v_account_id, p_statement_id, p_period_id,
        'draft', v_statement_opening, v_statement_closing,
        v_actor, NULLIF(pg_catalog.btrim(COALESCE(p_notes, '')), '')
    ) RETURNING id INTO v_new_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_created', 'reconciliation', v_new_id,
        'Reconciliation draft created from an imported statement.',
        pg_catalog.jsonb_build_object(
            'statement_id', p_statement_id,
            'reconciliation_account_id', v_account_id,
            'period_id', p_period_id,
            'statement_type', v_statement_type
        )
    );

    RETURN v_new_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_reconciliation(uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_reconciliation(uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_reconciliation(uuid, uuid, text) TO authenticated;

-- accounting_create_reconciliation_v2(p_statement_id uuid, p_period_id uuid, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_reconciliation_v2(p_statement_id uuid, p_period_id uuid, p_notes text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church_id uuid; v_account_id uuid; v_status text;
    v_start date; v_end date; v_opening numeric(20,4); v_closing numeric(20,4);
    v_currency text; v_account_currency text; v_active boolean;
    v_period_start date; v_period_end date; v_period_status text;
    v_prior_end date; v_prior_close numeric(20,4); v_functional text; v_new_id uuid;
BEGIN
    IF v_actor IS NULL OR p_statement_id IS NULL OR p_period_id IS NULL THEN
      RAISE EXCEPTION 'Authentication, statement, and accounting period are required.' USING ERRCODE='42501';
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
    SELECT s.reconciliation_account_id,s.status,s.statement_start_date,s.statement_end_date,
           s.opening_balance,s.closing_balance,s.currency,ra.currency,ra.is_active
      INTO v_account_id,v_status,v_start,v_end,v_opening,v_closing,
           v_currency,v_account_currency,v_active
      FROM public.accounting_reconciliation_statements s
      JOIN public.accounting_reconciliation_accounts ra
        ON ra.church_id=s.church_id AND ra.id=s.reconciliation_account_id
     WHERE s.church_id=v_church_id AND s.id=p_statement_id
     FOR UPDATE OF s,ra;
    IF v_status<>'imported' OR v_active IS NOT TRUE THEN
      RAISE EXCEPTION 'Only an imported statement for an active reconciliation account can be reconciled.' USING ERRCODE='55000';
    END IF;
    IF v_currency IS DISTINCT FROM v_account_currency THEN
      RAISE EXCEPTION 'Statement and ledger account native currencies differ.' USING ERRCODE='23514';
    END IF;
    SELECT p.start_date,p.end_date,p.status INTO v_period_start,v_period_end,v_period_status
      FROM public.accounting_periods p
     WHERE p.church_id=v_church_id AND p.id=p_period_id FOR SHARE;
    IF NOT FOUND OR v_period_start>v_start OR v_period_end<v_end OR v_period_status<>'open' THEN
      RAISE EXCEPTION 'One open accounting period must fully contain the statement date range.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliations r
               WHERE r.church_id=v_church_id AND r.reconciliation_account_id=v_account_id
                 AND r.status IN ('draft','submitted','returned','approved')) THEN
      RAISE EXCEPTION 'Another reconciliation workflow for this account is still active.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_statements s
               WHERE s.church_id=v_church_id AND s.reconciliation_account_id=v_account_id
                 AND s.status='imported' AND s.id<>p_statement_id
                 AND s.statement_start_date<v_start) THEN
      RAISE EXCEPTION 'An earlier imported statement must be reconciled or voided first.' USING ERRCODE='55000';
    END IF;
    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.church_id=v_church_id AND r.reconciliation_account_id=v_account_id AND r.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;
    IF v_prior_end IS NOT NULL AND v_start<>v_prior_end+1 THEN
      RAISE EXCEPTION 'Reconciliation periods must follow the previous completed statement without gaps or overlap.' USING ERRCODE='23514';
    END IF;
    IF v_prior_end IS NOT NULL AND v_opening IS DISTINCT FROM v_prior_close THEN
      RAISE EXCEPTION 'The statement opening balance must equal the previous completed statement closing balance.' USING ERRCODE='23514';
    END IF;
    IF p_notes IS NOT NULL AND pg_catalog.length(p_notes)>2000 THEN
      RAISE EXCEPTION 'Notes cannot exceed 2,000 characters.' USING ERRCODE='22023';
    END IF;
    SELECT s.functional_currency INTO v_functional FROM public.accounting_settings s WHERE s.church_id=v_church_id;
    INSERT INTO public.accounting_reconciliations(
      church_id,reconciliation_account_id,statement_id,period_id,status,
      statement_opening_balance,statement_closing_balance,currency,prepared_by,notes
    ) VALUES(
      v_church_id,v_account_id,p_statement_id,p_period_id,'draft',
      v_opening,v_closing,v_currency,v_actor,NULLIF(pg_catalog.btrim(COALESCE(p_notes,'')),'')
    ) RETURNING id INTO v_new_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church_id,v_actor,'reconciliation_created','reconciliation',v_new_id,
      'Native-currency reconciliation draft created.',
      pg_catalog.jsonb_build_object('statement_id',p_statement_id,'reconciliation_account_id',v_account_id,
        'period_id',p_period_id,'native_currency',v_currency,'functional_currency',v_functional,
        'statement_opening_native',v_opening,'statement_closing_native',v_closing));
    RETURN v_new_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_reconciliation_v2(uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_reconciliation_v2(uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_reconciliation_v2(uuid, uuid, text) TO authenticated;

-- accounting_get_reconciliation_detail_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_get_reconciliation_detail_v2(p_reconciliation_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_church_id uuid; v_result jsonb;
BEGIN
    IF auth.uid() IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church_id FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    IF NOT (public.has_church_financial_permission(v_church_id,'accounting.reconciliation.read')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.approve')) THEN
      RAISE EXCEPTION 'Reconciliation read permission is required.' USING ERRCODE='42501';
    END IF;
    SELECT pg_catalog.jsonb_build_object(
      'reconciliation',pg_catalog.to_jsonb(r)||pg_catalog.jsonb_build_object(
        'functional_currency',cfg.functional_currency,
        'native_currency',r.currency,
        'ledger_opening_native',r.ledger_opening_balance,
        'ledger_closing_native',r.ledger_closing_balance,
        'ledger_opening_functional',r.functional_ledger_opening_balance,
        'ledger_closing_functional',r.functional_ledger_closing_balance),
      'account',pg_catalog.to_jsonb(ra)||pg_catalog.jsonb_build_object(
        'ledger_account_code',la.account_code,'ledger_account_name',la.account_name,
        'ledger_currency',la.currency_code),
      'statement',pg_catalog.to_jsonb(s),
      'statement_lines',COALESCE((SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(sl)||pg_catalog.jsonb_build_object(
          'native_currency',s.currency,
          'matches',COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(m)||pg_catalog.jsonb_build_object(
            'native_currency',m.currency,'functional_equivalent',m.functional_matched_amount,
            'journal_line',pg_catalog.jsonb_build_object('debit_functional',jl.debit_amount,
              'credit_functional',jl.credit_amount,'debit_native',jl.account_debit_amount,
              'credit_native',jl.account_credit_amount,'native_currency',jl.account_currency)))
            FROM public.accounting_reconciliation_matches m
            JOIN public.accounting_journal_lines jl ON jl.church_id=m.church_id AND jl.id=m.journal_line_id
           WHERE m.church_id=sl.church_id AND m.reconciliation_id=r.id AND m.statement_line_id=sl.id), '[]'::jsonb))
        ORDER BY sl.line_number) FROM public.accounting_reconciliation_statement_lines sl
        WHERE sl.church_id=r.church_id AND sl.statement_id=s.id), '[]'::jsonb)
    ) INTO v_result
    FROM public.accounting_reconciliations r
    JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
    JOIN public.accounting_accounts la ON la.church_id=ra.church_id AND la.id=ra.ledger_account_id
    JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
    JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
    WHERE r.church_id=v_church_id AND r.id=p_reconciliation_id;
    RETURN v_result;
END;
$function$
;

ALTER FUNCTION public.accounting_get_reconciliation_detail_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_get_reconciliation_detail_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_get_reconciliation_detail_v2(uuid) TO authenticated;

-- accounting_list_reconciliation_candidate_lines(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliation_candidate_lines(p_reconciliation_id uuid)
 RETURNS TABLE(journal_line_id uuid, journal_id uuid, journal_number text, journal_date date, journal_description text, line_number integer, line_description text, debit_amount numeric, credit_amount numeric, matched_amount numeric, remaining_amount numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_church_id UUID;
    v_ledger_account_id UUID;
    v_statement_end DATE;
BEGIN
    IF auth.uid() IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id, a.ledger_account_id, s.statement_end_date
      INTO v_church_id, v_ledger_account_id, v_statement_end
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.id = p_reconciliation_id;

    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;
    IF NOT (
        public.has_church_financial_permission(v_church_id, 'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(v_church_id, 'accounting.reconciliation.approve')
    ) THEN
        RAISE EXCEPTION 'Reconciliation management or approval permission is required to view unmatched ledger candidates' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT jl.id,
           j.id,
           j.journal_number,
           j.journal_date,
           j.description,
           jl.line_number,
           jl.line_description,
           jl.debit_amount,
           jl.credit_amount,
           COALESCE(match_totals.matched_amount, 0)::NUMERIC(20,4),
           (CASE WHEN jl.debit_amount > 0 THEN jl.debit_amount ELSE jl.credit_amount END
              - COALESCE(match_totals.matched_amount, 0))::NUMERIC(20,4)
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j
        ON j.church_id = jl.church_id AND j.id = jl.journal_id
      LEFT JOIN LATERAL (
          SELECT pg_catalog.sum(m.matched_amount) AS matched_amount
            FROM public.accounting_reconciliation_matches m
            JOIN public.accounting_reconciliations mr
              ON mr.church_id = m.church_id AND mr.id = m.reconciliation_id
           WHERE m.church_id = jl.church_id
             AND m.journal_line_id = jl.id
             AND mr.status <> 'cancelled'
      ) match_totals ON TRUE
     WHERE jl.church_id = v_church_id
       AND jl.account_id = v_ledger_account_id
       AND j.status IN ('posted', 'reversed')
       AND j.journal_date <= v_statement_end
       AND (CASE WHEN jl.debit_amount > 0 THEN jl.debit_amount ELSE jl.credit_amount END)
             > COALESCE(match_totals.matched_amount, 0)
     ORDER BY j.journal_date DESC, j.journal_number DESC, jl.line_number
     LIMIT 1000;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliation_candidate_lines(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliation_candidate_lines(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliation_candidate_lines(uuid) TO authenticated;

-- accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer, p_offset integer)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer DEFAULT 500, p_offset integer DEFAULT 0)
 RETURNS TABLE(journal_line_id uuid, journal_id uuid, journal_number text, journal_date date, journal_description text, line_number integer, line_description text, native_currency text, account_debit_amount numeric, account_credit_amount numeric, functional_currency text, debit_amount_functional numeric, credit_amount_functional numeric, movement_basis text, matched_amount_native numeric, remaining_amount_native numeric, candidate_total_count bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_church_id uuid; v_account_id uuid; v_ledger_id uuid; v_start date; v_end date; v_has_prior boolean;
BEGIN
    IF auth.uid() IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id,r.reconciliation_account_id,ra.ledger_account_id,s.statement_start_date,s.statement_end_date
      INTO v_church_id,v_account_id,v_ledger_id,v_start,v_end
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 1000
       OR p_offset IS NULL OR p_offset NOT BETWEEN 0 AND 1000000 THEN
      RAISE EXCEPTION 'Candidate page limit must be 1–1,000 and offset 0–1,000,000.' USING ERRCODE='22023';
    END IF;
    IF NOT (public.has_church_financial_permission(v_church_id,'accounting.reconciliation.read')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.approve')) THEN
      RAISE EXCEPTION 'Reconciliation read permission is required.' USING ERRCODE='42501';
    END IF;
    SELECT EXISTS(SELECT 1 FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements ps ON ps.church_id=pr.church_id AND ps.id=pr.statement_id
      WHERE pr.church_id=v_church_id AND pr.reconciliation_account_id=v_account_id
        AND pr.status='completed' AND ps.statement_end_date=v_start-1) INTO v_has_prior;
    RETURN QUERY
    SELECT jl.id,j.id,j.journal_number,j.journal_date,j.description,jl.line_number,jl.line_description,
           jl.account_currency,jl.account_debit_amount,jl.account_credit_amount,
           j.functional_currency,jl.debit_amount,jl.credit_amount,jl.account_movement_basis,
           COALESCE(public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id),0)::numeric(20,4),
           (pg_catalog.abs(jl.account_debit_amount-jl.account_credit_amount)
             -COALESCE(public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id),0))::numeric(20,4),
           pg_catalog.count(*) OVER()::bigint
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
     WHERE jl.church_id=v_church_id AND jl.account_id=v_ledger_id
       AND j.status IN ('posted','reversed') AND j.journal_date<=v_end
       AND (j.journal_date>=v_start OR v_has_prior IS TRUE OR EXISTS(
            SELECT 1 FROM public.accounting_reconciliation_statement_lines opening_sl
            JOIN public.accounting_reconciliations opening_r
              ON opening_r.church_id=v_church_id AND opening_r.id=p_reconciliation_id
            WHERE opening_sl.church_id=v_church_id AND opening_sl.statement_id=opening_r.statement_id
              AND opening_sl.is_opening_balance IS TRUE))
       AND jl.account_movement_basis<>'fx_revaluation'
       AND (jl.account_debit_amount>0 OR jl.account_credit_amount>0)
       AND pg_catalog.abs(jl.account_debit_amount-jl.account_credit_amount)
          >COALESCE(public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id),0)
     ORDER BY j.journal_date DESC,j.journal_number DESC,jl.line_number,jl.id
     LIMIT p_limit OFFSET p_offset;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(uuid, integer, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(uuid, integer, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(uuid, integer, integer) TO authenticated;

-- accounting_list_reconciliations_v2(p_church_id uuid, p_limit integer)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliations_v2(p_church_id uuid, p_limit integer DEFAULT 100)
 RETURNS TABLE(reconciliation_id uuid, reconciliation_account_id uuid, statement_id uuid, statement_start_date date, statement_end_date date, account_display_name text, native_currency text, functional_currency text, status text, statement_opening_native numeric, statement_closing_native numeric, ledger_opening_native numeric, ledger_closing_native numeric, ledger_opening_functional numeric, ledger_closing_functional numeric, prepared_by uuid, submitted_by uuid, approved_by uuid, completed_by uuid, prepared_at timestamp with time zone, submitted_at timestamp with time zone, approved_at timestamp with time zone, completed_at timestamp with time zone)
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
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Limit must be from 1 to 500.' USING ERRCODE='22023'; END IF;
    RETURN QUERY
    SELECT r.id,r.reconciliation_account_id,r.statement_id,s.statement_start_date,s.statement_end_date,
           ra.display_name,r.currency,st.functional_currency,r.status,
           r.statement_opening_balance,r.statement_closing_balance,r.ledger_opening_balance,r.ledger_closing_balance,
           r.functional_ledger_opening_balance,r.functional_ledger_closing_balance,
           r.prepared_by,r.submitted_by,r.approved_by,r.completed_by,
           r.prepared_at,r.submitted_at,r.approved_at,r.completed_at
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings st ON st.church_id=r.church_id
     WHERE r.church_id=p_church_id
     ORDER BY r.prepared_at DESC
     LIMIT p_limit;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliations_v2(uuid, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliations_v2(uuid, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliations_v2(uuid, integer) TO authenticated;

-- accounting_match_reconciliation_line(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_match_reconciliation_line(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_statement_id UUID;
    v_ledger_account_id UUID;
    v_statement_start DATE;
    v_statement_end DATE;
    v_statement_kind TEXT;
    v_currency TEXT;
    v_has_prior_completed BOOLEAN := FALSE;
    v_statement_line_amount NUMERIC(20,4);
    v_direction TEXT;
    v_statement_line_date DATE;
    v_is_opening_balance BOOLEAN;
    v_journal_account_id UUID;
    v_debit_amount NUMERIC(20,4);
    v_credit_amount NUMERIC(20,4);
    v_journal_status TEXT;
    v_journal_date DATE;
    v_line_capacity NUMERIC(20,4);
    v_statement_matched NUMERIC(20,4);
    v_journal_matched NUMERIC(20,4);
    v_match_id UUID;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL OR p_statement_line_id IS NULL
       OR p_journal_line_id IS NULL OR p_matched_amount IS NULL OR p_matched_amount <= 0 THEN
        RAISE EXCEPTION 'Authentication, reconciliation, both lines, and a positive matched amount are required' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT r.status, r.statement_id, a.ledger_account_id,
           s.statement_start_date, s.statement_end_date, a.account_kind, a.currency
      INTO v_status, v_statement_id, v_ledger_account_id,
           v_statement_start, v_statement_end, v_statement_kind, v_currency
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE OF r;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Matches can only be changed on a draft or returned reconciliation' USING ERRCODE = '55000';
    END IF;
    IF v_statement_kind = 'cash' THEN
        RAISE EXCEPTION 'Cash-count reconciliations do not use statement-line matching' USING ERRCODE = '22023';
    END IF;

    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = (
               SELECT r.reconciliation_account_id
                 FROM public.accounting_reconciliations r
                WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
           )
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date = v_statement_start - 1
    ) INTO v_has_prior_completed;

    SELECT l.amount, l.direction, l.transaction_date, l.is_opening_balance
      INTO v_statement_line_amount, v_direction, v_statement_line_date, v_is_opening_balance
      FROM public.accounting_reconciliation_statement_lines l
     WHERE l.church_id = v_church_id
       AND l.statement_id = v_statement_id
       AND l.id = p_statement_line_id
     FOR UPDATE;

    IF NOT FOUND THEN RAISE EXCEPTION 'Statement line does not belong to this reconciliation statement' USING ERRCODE = '23514'; END IF;

    SELECT jl.account_id, jl.debit_amount, jl.credit_amount,
           j.status, j.journal_date
      INTO v_journal_account_id, v_debit_amount, v_credit_amount,
           v_journal_status, v_journal_date
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j
        ON j.church_id = jl.church_id AND j.id = jl.journal_id
     WHERE jl.church_id = v_church_id AND jl.id = p_journal_line_id
     FOR UPDATE OF jl, j;

    IF NOT FOUND OR v_journal_status NOT IN ('posted', 'reversed') THEN
        RAISE EXCEPTION 'Only a line from a posted ledger journal can be matched' USING ERRCODE = '23514';
    END IF;
    IF v_journal_account_id IS DISTINCT FROM v_ledger_account_id THEN
        RAISE EXCEPTION 'Journal line belongs to a different ledger account' USING ERRCODE = '23514';
    END IF;
    IF (v_is_opening_balance IS TRUE
            AND (v_statement_line_date <> (v_statement_start - 1)
                 OR v_journal_date > v_statement_line_date))
       OR (v_is_opening_balance IS NOT TRUE
            AND (v_statement_line_date < v_statement_start
                 OR v_statement_line_date > v_statement_end
                 OR v_journal_date > v_statement_end
                 OR (v_journal_date < v_statement_start AND v_has_prior_completed IS NOT TRUE))) THEN
        RAISE EXCEPTION 'The opening balance may match a pre-period journal line. Ordinary statement lines must be in-period; older ledger lines may be matched only after the preceding reconciliation has been completed.' USING ERRCODE = '23514';
    END IF;

    IF (v_direction = 'credit' AND NOT (v_debit_amount > 0 AND v_credit_amount = 0))
       OR (v_direction = 'debit' AND NOT (v_credit_amount > 0 AND v_debit_amount = 0)) THEN
        RAISE EXCEPTION 'Statement direction does not match the ledger journal line side' USING ERRCODE = '23514';
    END IF;

    IF p_matched_amount <> pg_catalog.round(p_matched_amount, 4)
       OR (v_currency = 'UGX' AND p_matched_amount <> pg_catalog.trunc(p_matched_amount))
       OR (v_currency = 'USD' AND p_matched_amount <> pg_catalog.round(p_matched_amount, 2)) THEN
        RAISE EXCEPTION 'Matched amount uses an invalid precision for currency %', v_currency USING ERRCODE = '22023';
    END IF;

    v_line_capacity := CASE WHEN v_debit_amount > 0 THEN v_debit_amount ELSE v_credit_amount END;

    IF EXISTS (
        SELECT 1 FROM public.accounting_reconciliation_matches m
        WHERE m.church_id = v_church_id
          AND m.reconciliation_id = p_reconciliation_id
          AND m.statement_line_id = p_statement_line_id
          AND m.journal_line_id = p_journal_line_id
    ) THEN
        RAISE EXCEPTION 'These two lines are already matched; remove the existing match before replacing it' USING ERRCODE = '23505';
    END IF;

    SELECT COALESCE(pg_catalog.sum(m.matched_amount), 0)
      INTO v_statement_matched
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r
        ON r.church_id = m.church_id AND r.id = m.reconciliation_id
     WHERE m.church_id = v_church_id
       AND m.statement_line_id = p_statement_line_id
       AND r.status <> 'cancelled';

    SELECT COALESCE(pg_catalog.sum(m.matched_amount), 0)
      INTO v_journal_matched
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r
        ON r.church_id = m.church_id AND r.id = m.reconciliation_id
     WHERE m.church_id = v_church_id
       AND m.journal_line_id = p_journal_line_id
       AND r.status <> 'cancelled';

    IF v_statement_matched + p_matched_amount > v_statement_line_amount
       OR v_journal_matched + p_matched_amount > v_line_capacity THEN
        RAISE EXCEPTION 'Matched amount exceeds the remaining amount on the statement or journal line' USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_reconciliation_matches (
        church_id, reconciliation_id, statement_line_id, journal_line_id,
        matched_amount, matched_by
    ) VALUES (
        v_church_id, p_reconciliation_id, p_statement_line_id, p_journal_line_id,
        p_matched_amount, v_actor
    ) RETURNING id INTO v_match_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_match_created', 'reconciliation_match', v_match_id,
        'Statement line matched to a posted ledger journal line.',
        pg_catalog.jsonb_build_object(
            'reconciliation_id', p_reconciliation_id,
            'statement_line_id', p_statement_line_id,
            'journal_line_id', p_journal_line_id,
            'matched_amount', p_matched_amount
        )
    );

    RETURN v_match_id;
END;
$function$
;

ALTER FUNCTION public.accounting_match_reconciliation_line(uuid, uuid, uuid, numeric) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_match_reconciliation_line(uuid, uuid, uuid, numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_match_reconciliation_line(uuid, uuid, uuid, numeric) TO authenticated;

-- accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_ledger uuid; v_status text;
    v_statement uuid; v_start date; v_end date; v_kind text; v_currency text; v_functional text;
    v_line_amount numeric(20,4); v_direction text; v_line_date date; v_opening boolean;
    v_native_debit numeric(20,4); v_native_credit numeric(20,4); v_functional_debit numeric(20,4); v_functional_credit numeric(20,4);
    v_movement text; v_journal_account uuid; v_journal_status text; v_journal_date date;
    v_capacity numeric(20,4); v_stmt_used numeric(20,4); v_journal_used numeric(20,4);
    v_minor smallint; v_functional_minor smallint; v_functional_equiv numeric(20,4); v_match_id uuid;
    v_prior boolean;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL OR p_statement_line_id IS NULL
       OR p_journal_line_id IS NULL OR p_matched_amount IS NULL OR p_matched_amount<=0
       OR p_matched_amount::text IN ('NaN','Infinity','-Infinity') THEN
      RAISE EXCEPTION 'Authentication, reconciliation, both lines, and a positive native matched amount are required.' USING ERRCODE='22023';
    END IF;
    SELECT r.church_id,r.reconciliation_account_id,r.status,r.statement_id,
           ra.ledger_account_id,ra.account_kind,ra.currency,cfg.functional_currency,
           s.statement_start_date,s.statement_end_date
      INTO v_church,v_account,v_status,v_statement,v_ledger,v_kind,v_currency,v_functional,v_start,v_end
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
     WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status INTO v_status FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status NOT IN ('draft','returned') THEN RAISE EXCEPTION 'Matches can only change on draft or returned reconciliations.' USING ERRCODE='55000'; END IF;
    IF v_kind='cash' THEN RAISE EXCEPTION 'Cash-count reconciliations do not use statement-line matching.' USING ERRCODE='22023'; END IF;

    SELECT sl.amount,sl.direction,sl.transaction_date,sl.is_opening_balance
      INTO v_line_amount,v_direction,v_line_date,v_opening
      FROM public.accounting_reconciliation_statement_lines sl
     WHERE sl.church_id=v_church AND sl.statement_id=v_statement AND sl.id=p_statement_line_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement line does not belong to this reconciliation.' USING ERRCODE='23514'; END IF;
    SELECT jl.account_id,jl.account_currency,jl.account_debit_amount,jl.account_credit_amount,
           jl.debit_amount,jl.credit_amount,jl.account_movement_basis,j.status,j.journal_date
      INTO v_journal_account,v_currency,v_native_debit,v_native_credit,
           v_functional_debit,v_functional_credit,v_movement,v_journal_status,v_journal_date
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
     WHERE jl.church_id=v_church AND jl.id=p_journal_line_id FOR UPDATE OF jl,j;
    IF NOT FOUND OR v_journal_status NOT IN ('posted','reversed') THEN
      RAISE EXCEPTION 'Only a posted/reversed journal movement may be matched.' USING ERRCODE='23514';
    END IF;
    IF v_journal_account IS DISTINCT FROM v_ledger THEN RAISE EXCEPTION 'Journal line belongs to a different ledger account.' USING ERRCODE='23514'; END IF;
    IF v_currency IS DISTINCT FROM (SELECT ra.currency FROM public.accounting_reconciliation_accounts ra WHERE ra.church_id=v_church AND ra.id=v_account) THEN
      RAISE EXCEPTION 'Journal line native currency does not match the reconciliation account.' USING ERRCODE='23514';
    END IF;
    IF v_movement='fx_revaluation' OR (v_native_debit=0 AND v_native_credit=0) THEN
      RAISE EXCEPTION 'FX revaluation-only lines have zero native movement and cannot match a statement transaction.' USING ERRCODE='23514';
    END IF;
    SELECT EXISTS(SELECT 1 FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements ps ON ps.church_id=pr.church_id AND ps.id=pr.statement_id
      WHERE pr.church_id=v_church AND pr.reconciliation_account_id=v_account
        AND pr.status='completed' AND ps.statement_end_date=v_start-1) INTO v_prior;
    IF (v_opening IS TRUE AND (v_line_date<>v_start-1 OR v_journal_date>v_line_date))
       OR (v_opening IS NOT TRUE AND (v_line_date<v_start OR v_line_date>v_end OR v_journal_date>v_end
           OR (v_journal_date<v_start AND v_prior IS NOT TRUE))) THEN
      RAISE EXCEPTION 'Opening balance can match a pre-period item one day before start; ordinary items must be in-period, except prior-period outstanding items from the contiguous completed history.' USING ERRCODE='23514';
    END IF;
    IF (v_direction='credit' AND NOT (v_native_debit>0 AND v_native_credit=0))
       OR (v_direction='debit' AND NOT (v_native_credit>0 AND v_native_debit=0)) THEN
      RAISE EXCEPTION 'Statement direction does not match the native ledger movement side.' USING ERRCODE='23514';
    END IF;
    v_minor:=public.accounting_currency_minor_unit(v_currency);
    v_functional_minor:=public.accounting_currency_minor_unit(v_functional);
    IF pg_catalog.round(p_matched_amount,v_minor)<>p_matched_amount THEN
      RAISE EXCEPTION 'Matched amount exceeds the % minor-unit precision.',v_currency USING ERRCODE='22023';
    END IF;
    v_capacity:=pg_catalog.abs(v_native_debit-v_native_credit);
    SELECT COALESCE(pg_catalog.sum(m.matched_amount),0)::numeric(20,4) INTO v_stmt_used
      FROM public.accounting_reconciliation_matches m
     WHERE m.church_id=v_church AND m.reconciliation_id=p_reconciliation_id AND m.statement_line_id=p_statement_line_id;
    v_journal_used:=public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,p_journal_line_id);
    IF v_stmt_used+p_matched_amount>v_line_amount OR v_journal_used+p_matched_amount>v_capacity THEN
      RAISE EXCEPTION 'Matched amount exceeds remaining statement-line or native journal-line capacity.' USING ERRCODE='23514';
    END IF;
    IF EXISTS(SELECT 1 FROM public.accounting_reconciliation_matches m
      WHERE m.church_id=v_church AND m.reconciliation_id=p_reconciliation_id
        AND m.statement_line_id=p_statement_line_id AND m.journal_line_id=p_journal_line_id) THEN
      RAISE EXCEPTION 'These two lines are already matched; remove the existing match before replacing it.' USING ERRCODE='23505';
    END IF;
    v_functional_equiv:=CASE WHEN v_native_debit>0
      THEN pg_catalog.round(v_functional_debit*(p_matched_amount/v_capacity),v_functional_minor)
      ELSE pg_catalog.round(v_functional_credit*(p_matched_amount/v_capacity),v_functional_minor) END;
    INSERT INTO public.accounting_reconciliation_matches(
      church_id,reconciliation_id,statement_line_id,journal_line_id,matched_amount,
      currency,functional_matched_amount,matched_by
    ) VALUES(v_church,p_reconciliation_id,p_statement_line_id,p_journal_line_id,
      p_matched_amount,v_currency,v_functional_equiv,v_actor) RETURNING id INTO v_match_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_match_created','reconciliation_match',v_match_id,
      'Native-currency statement amount matched to a posted native ledger movement.',
      pg_catalog.jsonb_build_object('reconciliation_id',p_reconciliation_id,'statement_line_id',p_statement_line_id,
        'journal_line_id',p_journal_line_id,'native_currency',v_currency,'matched_amount_native',p_matched_amount,
        'functional_currency',v_functional,'functional_matched_amount',v_functional_equiv,
        'native_line_capacity',v_capacity));
    RETURN v_match_id;
END;
$function$
;

ALTER FUNCTION public.accounting_match_reconciliation_line_v2(uuid, uuid, uuid, numeric) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_match_reconciliation_line_v2(uuid, uuid, uuid, numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_match_reconciliation_line_v2(uuid, uuid, uuid, numeric) TO authenticated;

-- accounting_reconciliation_functional_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_functional_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT COALESCE(pg_catalog.sum(jl.debit_amount-jl.credit_amount),0)::numeric(20,4)
    FROM public.accounting_journal_lines jl
    JOIN public.accounting_journals j
      ON j.church_id=jl.church_id AND j.id=jl.journal_id
    WHERE jl.church_id=p_church_id AND jl.account_id=p_ledger_account_id
      AND j.status IN ('posted','reversed')
      AND ((p_before_cutoff IS TRUE AND j.journal_date<p_cutoff_date)
        OR (p_before_cutoff IS FALSE AND j.journal_date<=p_cutoff_date));
$function$
;

ALTER FUNCTION public.accounting_reconciliation_functional_ledger_balance_v2(uuid, uuid, date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_functional_ledger_balance_v2(uuid, uuid, date, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_reconciliation_ledger_balance(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_ledger_balance(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT COALESCE(pg_catalog.sum(jl.debit_amount - jl.credit_amount), 0)::NUMERIC(20,4)
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j
        ON j.church_id = jl.church_id AND j.id = jl.journal_id
     WHERE jl.church_id = p_church_id
       AND jl.account_id = p_ledger_account_id
       AND j.status IN ('posted', 'reversed')
       AND ((p_before_cutoff IS TRUE AND j.journal_date < p_cutoff_date)
         OR (p_before_cutoff IS FALSE AND j.journal_date <= p_cutoff_date));
$function$
;

ALTER FUNCTION public.accounting_reconciliation_ledger_balance(uuid, uuid, date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_ledger_balance(uuid, uuid, date, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_reconciliation_native_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_native_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT COALESCE(pg_catalog.sum(jl.account_debit_amount-jl.account_credit_amount),0)::numeric(20,4)
    FROM public.accounting_journal_lines jl
    JOIN public.accounting_journals j
      ON j.church_id=jl.church_id AND j.id=jl.journal_id
    WHERE jl.church_id=p_church_id AND jl.account_id=p_ledger_account_id
      AND j.status IN ('posted','reversed')
      AND ((p_before_cutoff IS TRUE AND j.journal_date<p_cutoff_date)
        OR (p_before_cutoff IS FALSE AND j.journal_date<=p_cutoff_date));
$function$
;

ALTER FUNCTION public.accounting_reconciliation_native_ledger_balance_v2(uuid, uuid, date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_native_ledger_balance_v2(uuid, uuid, date, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_reconciliation_used_match_amount_v2(p_reconciliation_id uuid, p_journal_line_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id uuid, p_journal_line_id uuid)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_account_id uuid;
    v_statement_start date;
    v_total numeric(20,4);
BEGIN
    SELECT r.church_id,r.reconciliation_account_id,s.statement_start_date
      INTO v_church_id,v_account_id,v_statement_start
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE='P0002'; END IF;

    SELECT COALESCE(pg_catalog.sum(m.matched_amount),0)::numeric(20,4)
      INTO v_total
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations mr
        ON mr.church_id=m.church_id AND mr.id=m.reconciliation_id
      LEFT JOIN public.accounting_reconciliation_statements ms
        ON ms.church_id=mr.church_id AND ms.id=mr.statement_id
     WHERE m.church_id=v_church_id AND m.journal_line_id=p_journal_line_id
       AND (
          mr.id=p_reconciliation_id
          OR (mr.status='completed'
              AND mr.reconciliation_account_id=v_account_id
              AND ms.statement_end_date<v_statement_start)
       );
    RETURN v_total;
END;
$function$
;

ALTER FUNCTION public.accounting_reconciliation_used_match_amount_v2(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_used_match_amount_v2(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_return_reconciliation(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_return_reconciliation(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_prepared_by UUID;
    v_status TEXT;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Return reason must contain 10 to 500 characters' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.approve');

    SELECT r.status, r.prepared_by
      INTO v_status, v_prepared_by
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE;

    IF v_status <> 'submitted' THEN
        RAISE EXCEPTION 'Only submitted reconciliations can be returned' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by = v_actor THEN
        RAISE EXCEPTION 'The preparer cannot return their own reconciliation' USING ERRCODE = '42501';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'returned',
           return_reason = pg_catalog.btrim(p_reason),
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_returned', 'reconciliation', p_reconciliation_id,
        'Reconciliation returned to its preparer for correction.',
        pg_catalog.jsonb_build_object('reason', pg_catalog.btrim(p_reason))
    );
END;
$function$
;

ALTER FUNCTION public.accounting_return_reconciliation(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_return_reconciliation(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_return_reconciliation(uuid, text) TO authenticated;

-- accounting_return_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_return_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_prepared uuid; v_submitted uuid;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
      RAISE EXCEPTION 'Return reason must contain 10–500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.approve');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.prepared_by,r.submitted_by INTO v_status,v_prepared,v_submitted
      FROM public.accounting_reconciliations r WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status<>'submitted' THEN RAISE EXCEPTION 'Only a submitted reconciliation can be returned.' USING ERRCODE='55000'; END IF;
    IF v_actor=v_prepared OR v_actor=v_submitted THEN RAISE EXCEPTION 'The preparer/submitter cannot return their own reconciliation.' USING ERRCODE='42501'; END IF;
    UPDATE public.accounting_reconciliations
       SET status='returned',return_reason=pg_catalog.btrim(p_reason),updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_returned','reconciliation',p_reconciliation_id,
      'Submitted reconciliation returned to the preparer for correction.',
      pg_catalog.jsonb_build_object('reason',pg_catalog.btrim(p_reason),'submitted_by',v_submitted,'prepared_by',v_prepared));
END;
$function$
;

ALTER FUNCTION public.accounting_return_reconciliation_v2(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_return_reconciliation_v2(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_return_reconciliation_v2(uuid, text) TO authenticated;

-- accounting_submit_reconciliation(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_submit_reconciliation(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_prepared_by UUID;
    v_statement_id UUID;
    v_account_id UUID;
    v_ledger_account_id UUID;
    v_account_kind TEXT;
    v_statement_type TEXT;
    v_start_date DATE;
    v_end_date DATE;
    v_statement_opening NUMERIC(20,4);
    v_statement_closing NUMERIC(20,4);
    v_has_prior_completed BOOLEAN := FALSE;
    v_ledger_opening NUMERIC(20,4);
    v_ledger_closing NUMERIC(20,4);
    v_outstanding_ledger_balance NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT r.status, r.prepared_by, r.statement_id, r.reconciliation_account_id,
           a.ledger_account_id, a.account_kind, s.statement_type,
           s.statement_start_date, s.statement_end_date, s.opening_balance, s.closing_balance
      INTO v_status, v_prepared_by, v_statement_id, v_account_id,
           v_ledger_account_id, v_account_kind, v_statement_type,
           v_start_date, v_end_date, v_statement_opening, v_statement_closing
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE OF r, s;

    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = v_account_id
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date = v_start_date - 1
    ) INTO v_has_prior_completed;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Only a draft or returned reconciliation can be submitted' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by IS DISTINCT FROM v_actor THEN
        RAISE EXCEPTION 'Only the reconciliation preparer may submit this reconciliation' USING ERRCODE = '42501';
    END IF;

    IF v_statement_type IN ('bank_statement', 'mobile_money_statement') THEN
        IF EXISTS (
            SELECT 1
              FROM public.accounting_reconciliation_statement_lines sl
              LEFT JOIN public.accounting_reconciliation_matches m
                ON m.church_id = sl.church_id
               AND m.statement_line_id = sl.id
               AND m.reconciliation_id = p_reconciliation_id
             WHERE sl.church_id = v_church_id AND sl.statement_id = v_statement_id
             GROUP BY sl.id, sl.amount
            HAVING COALESCE(pg_catalog.sum(m.matched_amount), 0) <> sl.amount
        ) THEN
            RAISE EXCEPTION 'Every bank/mobile-money statement line must be fully matched before submission. Record missing ledger transactions first.' USING ERRCODE = '23514';
        END IF;
    END IF;

    v_ledger_opening := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_start_date, TRUE
    );
    v_ledger_closing := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_end_date, FALSE
    );

    IF v_account_kind IN ('bank', 'mobile_money') THEN
        SELECT COALESCE(pg_catalog.sum(
            CASE WHEN jl.debit_amount > 0
                 THEN jl.debit_amount - COALESCE(used_matches.matched_amount, 0)
                 ELSE -(jl.credit_amount - COALESCE(used_matches.matched_amount, 0))
            END
        ), 0)::NUMERIC(20,4)
          INTO v_outstanding_ledger_balance
          FROM public.accounting_journal_lines jl
          JOIN public.accounting_journals j
            ON j.church_id = jl.church_id AND j.id = jl.journal_id
          LEFT JOIN (
              SELECT m.church_id, m.journal_line_id,
                     pg_catalog.sum(m.matched_amount) AS matched_amount
                FROM public.accounting_reconciliation_matches m
                JOIN public.accounting_reconciliations mr
                  ON mr.church_id = m.church_id AND mr.id = m.reconciliation_id
               WHERE m.church_id = v_church_id
                 AND mr.status <> 'cancelled'
               GROUP BY m.church_id, m.journal_line_id
          ) used_matches
            ON used_matches.church_id = jl.church_id
           AND used_matches.journal_line_id = jl.id
         WHERE jl.church_id = v_church_id
           AND jl.account_id = v_ledger_account_id
           AND j.status IN ('posted', 'reversed')
           AND j.journal_date <= v_end_date;

        IF (v_ledger_closing - v_statement_closing)
             IS DISTINCT FROM v_outstanding_ledger_balance THEN
            RAISE EXCEPTION 'Closing ledger-to-bank difference (%) must equal the signed net of outstanding ledger items (%). Investigate missing, duplicated, or incorrectly matched entries before submission.',
                (v_ledger_closing - v_statement_closing), v_outstanding_ledger_balance
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF v_account_kind IN ('bank', 'mobile_money')
       AND v_has_prior_completed IS NOT TRUE
       AND v_ledger_opening IS DISTINCT FROM v_statement_opening THEN
        RAISE EXCEPTION 'The first reconciliation must start with matching posted-ledger and bank/mobile statement opening balances (ledger %, statement %). Correct the opening journal or choose the proper first statement period before submission.',
            v_ledger_opening, v_statement_opening USING ERRCODE = '23514';
    END IF;

    IF v_account_kind = 'cash' AND v_ledger_closing <> v_statement_closing THEN
        RAISE EXCEPTION 'Cash count (%) does not equal the posted ledger closing balance (%). Post and approve an adjustment journal, then recount.',
            v_statement_closing, v_ledger_closing USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'submitted',
           submitted_by = v_actor,
           submitted_at = pg_catalog.clock_timestamp(),
           ledger_opening_balance = v_ledger_opening,
           ledger_closing_balance = v_ledger_closing,
           return_reason = NULL,
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_submitted', 'reconciliation', p_reconciliation_id,
        'Reconciliation submitted for independent approval.',
        pg_catalog.jsonb_build_object(
            'statement_id', v_statement_id,
            'statement_type', v_statement_type,
            'ledger_opening_balance', v_ledger_opening,
            'statement_opening_balance', v_statement_opening,
            'opening_difference', v_ledger_opening - v_statement_opening,
            'ledger_closing_balance', v_ledger_closing,
            'statement_closing_balance', v_statement_closing,
            'closing_difference', v_ledger_closing - v_statement_closing,
            'net_outstanding_ledger_balance', v_outstanding_ledger_balance
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_submit_reconciliation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_reconciliation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_reconciliation(uuid) TO authenticated;

-- accounting_submit_reconciliation_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_submit_reconciliation_v2(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_prepared uuid;
    v_statement uuid; v_ledger uuid; v_kind text; v_type text; v_currency text; v_functional text;
    v_start date; v_end date; v_statement_open numeric(20,4); v_statement_close numeric(20,4);
    v_open_native numeric(20,4); v_close_native numeric(20,4);
    v_open_functional numeric(20,4); v_close_functional numeric(20,4);
    v_outstanding numeric(20,4):=0; v_prior_end date; v_prior_close numeric(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.prepared_by,r.statement_id,r.reconciliation_account_id,ra.ledger_account_id,
           ra.account_kind,ra.currency,s.statement_type,s.statement_start_date,s.statement_end_date,
           s.opening_balance,s.closing_balance,cfg.functional_currency
      INTO v_status,v_prepared,v_statement,v_account,v_ledger,v_kind,v_currency,v_type,
           v_start,v_end,v_statement_open,v_statement_close,v_functional
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE OF r,s;
    IF v_status NOT IN ('draft','returned') THEN RAISE EXCEPTION 'Only a draft or returned reconciliation can be submitted.' USING ERRCODE='55000'; END IF;
    IF v_prepared IS DISTINCT FROM v_actor THEN RAISE EXCEPTION 'Only the preparer may submit this reconciliation.' USING ERRCODE='42501'; END IF;

    IF v_type IN ('bank_statement','mobile_money_statement') AND EXISTS(
      SELECT 1 FROM public.accounting_reconciliation_statement_lines sl
      LEFT JOIN public.accounting_reconciliation_matches m
        ON m.church_id=sl.church_id AND m.reconciliation_id=p_reconciliation_id AND m.statement_line_id=sl.id
      WHERE sl.church_id=v_church AND sl.statement_id=v_statement
      GROUP BY sl.id,sl.amount
      HAVING COALESCE(pg_catalog.sum(m.matched_amount),0)<>sl.amount
    ) THEN
      RAISE EXCEPTION 'Every bank/mobile-money statement line, including any opening-balance line, must be fully matched before submission.' USING ERRCODE='23514';
    END IF;

    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements s ON s.church_id=pr.church_id AND s.id=pr.statement_id
     WHERE pr.church_id=v_church AND pr.reconciliation_account_id=v_account AND pr.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;

    v_open_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);
    v_open_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);

    IF v_kind IN ('bank','mobile_money') THEN
      IF v_prior_end IS NULL AND v_open_native IS DISTINCT FROM v_statement_open THEN
        RAISE EXCEPTION 'First statement opening balance (%) must agree with native ledger opening balance (%).',v_statement_open,v_open_native USING ERRCODE='23514';
      ELSIF v_prior_end IS NOT NULL AND (v_start<>v_prior_end+1 OR v_statement_open IS DISTINCT FROM v_prior_close
            OR v_open_native IS DISTINCT FROM v_statement_open) THEN
        RAISE EXCEPTION 'Statement opening balance must continue the last completed native statement and agree with the ledger.' USING ERRCODE='23514';
      END IF;

      SELECT COALESCE(pg_catalog.sum(
        CASE WHEN jl.account_debit_amount>0
          THEN jl.account_debit_amount-COALESCE(used.amount,0)
          ELSE -(jl.account_credit_amount-COALESCE(used.amount,0)) END
      ),0)::numeric(20,4)
      INTO v_outstanding
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
      LEFT JOIN LATERAL (
        SELECT public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id) AS amount
      ) used ON TRUE
      WHERE jl.church_id=v_church AND jl.account_id=v_ledger
        AND j.status IN ('posted','reversed') AND j.journal_date<=v_end
        AND jl.account_movement_basis<>'fx_revaluation'
        AND (jl.account_debit_amount>0 OR jl.account_credit_amount>0);
      IF (v_close_native-v_statement_close) IS DISTINCT FROM v_outstanding THEN
        RAISE EXCEPTION 'Native ledger closing difference (%) does not equal signed unmatched native ledger movements (%).',
          (v_close_native-v_statement_close),v_outstanding USING ERRCODE='23514';
      END IF;
    ELSIF v_kind='cash' AND v_close_native IS DISTINCT FROM v_statement_close THEN
      RAISE EXCEPTION 'Physical cash count (%) does not equal native ledger closing balance (%).',v_statement_close,v_close_native USING ERRCODE='23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status='submitted',submitted_by=v_actor,submitted_at=pg_catalog.clock_timestamp(),
           ledger_opening_balance=v_open_native,ledger_closing_balance=v_close_native,
           functional_ledger_opening_balance=v_open_functional,
           functional_ledger_closing_balance=v_close_functional,
           return_reason=NULL,updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_submitted','reconciliation',p_reconciliation_id,
      'Native-currency reconciliation submitted for independent approval.',
      pg_catalog.jsonb_build_object('statement_id',v_statement,'native_currency',v_currency,
        'functional_currency',v_functional,'statement_opening_native',v_statement_open,
        'statement_closing_native',v_statement_close,'ledger_opening_native',v_open_native,
        'ledger_closing_native',v_close_native,'ledger_opening_functional',v_open_functional,
        'ledger_closing_functional',v_close_functional,'signed_unmatched_native_movements',v_outstanding,
        'closing_native_difference',v_close_native-v_statement_close));
END;
$function$
;

ALTER FUNCTION public.accounting_submit_reconciliation_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_reconciliation_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_reconciliation_v2(uuid) TO authenticated;

-- accounting_unmatch_reconciliation_line(p_match_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_unmatch_reconciliation_line(p_match_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_reconciliation_id UUID;
    v_status TEXT;
    v_statement_line_id UUID;
    v_journal_line_id UUID;
    v_amount NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_match_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and match are required' USING ERRCODE = '42501';
    END IF;

    SELECT m.church_id INTO v_church_id
      FROM public.accounting_reconciliation_matches m
     WHERE m.id = p_match_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation match was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT m.reconciliation_id, m.statement_line_id, m.journal_line_id, m.matched_amount
      INTO v_reconciliation_id, v_statement_line_id, v_journal_line_id, v_amount
      FROM public.accounting_reconciliation_matches m
     WHERE m.church_id = v_church_id AND m.id = p_match_id
     FOR UPDATE;

    SELECT r.status INTO v_status
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = v_reconciliation_id
     FOR UPDATE;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Matches can only be removed from a draft or returned reconciliation' USING ERRCODE = '55000';
    END IF;

    DELETE FROM public.accounting_reconciliation_matches
     WHERE church_id = v_church_id AND id = p_match_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_match_removed', 'reconciliation_match', p_match_id,
        'Statement-to-ledger match removed from an editable reconciliation.',
        pg_catalog.jsonb_build_object(
            'reconciliation_id', v_reconciliation_id,
            'statement_line_id', v_statement_line_id,
            'journal_line_id', v_journal_line_id,
            'matched_amount', v_amount
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_unmatch_reconciliation_line(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_unmatch_reconciliation_line(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_unmatch_reconciliation_line(uuid) TO authenticated;

-- accounting_unmatch_reconciliation_line_v2(p_match_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_unmatch_reconciliation_line_v2(p_match_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_rec uuid; v_status text;
        v_stmt_line uuid; v_journal_line uuid; v_amount numeric(20,4); v_currency text; v_functional numeric(20,4);
BEGIN
    IF v_actor IS NULL OR p_match_id IS NULL THEN RAISE EXCEPTION 'Authentication and match are required.' USING ERRCODE='42501'; END IF;
    SELECT m.church_id,r.reconciliation_account_id INTO v_church,v_account
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r ON r.church_id=m.church_id AND r.id=m.reconciliation_id
     WHERE m.id=p_match_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation match was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT m.reconciliation_id,m.statement_line_id,m.journal_line_id,m.matched_amount,m.currency,
           m.functional_matched_amount,r.status
      INTO v_rec,v_stmt_line,v_journal_line,v_amount,v_currency,v_functional,v_status
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r ON r.church_id=m.church_id AND r.id=m.reconciliation_id
     WHERE m.church_id=v_church AND m.id=p_match_id FOR UPDATE OF m,r;
    IF v_status NOT IN ('draft','returned') THEN RAISE EXCEPTION 'Matches can only be removed from draft or returned reconciliations.' USING ERRCODE='55000'; END IF;
    DELETE FROM public.accounting_reconciliation_matches WHERE church_id=v_church AND id=p_match_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_match_removed','reconciliation_match',p_match_id,
      'Native-currency statement-to-ledger match removed from an editable reconciliation.',
      pg_catalog.jsonb_build_object('reconciliation_id',v_rec,'statement_line_id',v_stmt_line,
        'journal_line_id',v_journal_line,'native_currency',v_currency,
        'matched_amount_native',v_amount,'functional_matched_amount',v_functional));
END;
$function$
;

ALTER FUNCTION public.accounting_unmatch_reconciliation_line_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_unmatch_reconciliation_line_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_unmatch_reconciliation_line_v2(uuid) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15c-fiscal-close-and-fund-mapping-functions-reference.sql
-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_assert_period_close_ready(p_church_id uuid, p_period_id uuid, p_period_start date, p_period_end date, p_functional_currency text, p_timezone_name text, p_excluded_journal_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_assert_period_close_ready(p_church_id uuid, p_period_id uuid, p_period_start date, p_period_end date, p_functional_currency text, p_timezone_name text, p_excluded_journal_id uuid DEFAULT NULL::uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = p_church_id
           AND j.period_id = p_period_id
           AND j.status IN ('draft','submitted','approved')
           AND (p_excluded_journal_id IS NULL OR j.id <> p_excluded_journal_id)
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: draft, submitted or approved journals remain unresolved.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.church_id = p_church_id
           AND COALESCE(
               (e.source_event_at AT TIME ZONE p_timezone_name)::DATE,
               (e.created_at AT TIME ZONE p_timezone_name)::DATE
           ) BETWEEN p_period_start AND p_period_end
           AND e.status IN ('requires_review','journal_created')
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: unresolved accounting source events remain.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_accounts ra
         WHERE ra.church_id = p_church_id
           AND ra.is_active IS TRUE
           AND NOT EXISTS (
               SELECT 1
                 FROM public.accounting_reconciliations r
                 JOIN public.accounting_reconciliation_statements st
                   ON st.church_id = r.church_id
                  AND st.id = r.statement_id
                WHERE r.church_id = p_church_id
                  AND r.reconciliation_account_id = ra.id
                  AND r.status = 'completed'
                  AND st.status = 'reconciled'
                  AND st.statement_start_date <= p_period_end
                  AND st.statement_end_date >= p_period_end
           )
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: every active reconciliation account needs a completed reconciliation statement covering the period end date.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id = p_church_id
           AND p.currency_code <> p_functional_currency
           AND p.native_balance <> 0
    ) AND NOT EXISTS (
        SELECT 1
          FROM public.accounting_fx_valuation_runs vr
         WHERE vr.church_id = p_church_id
           AND vr.accounting_period_id = p_period_id
           AND vr.status IN ('posted','no_adjustment')
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: foreign-currency monetary positions require a completed period-end FX valuation.'
            USING ERRCODE = '23514';
    END IF;
END;
$function$
;

ALTER FUNCTION public.accounting_assert_period_close_ready(uuid, uuid, date, date, text, text, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_assert_period_close_ready(uuid, uuid, date, date, text, text, uuid) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_close_period(p_period_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_close_period(p_period_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_start DATE;
    v_end DATE;
    v_status TEXT;
    v_timezone TEXT;
    v_currency TEXT;
    v_local_today DATE;
BEGIN
    IF v_actor IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and period are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Close reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id, p.start_date, p.end_date, p.status
      INTO v_church_id, v_start, v_end, v_status
      FROM public.accounting_periods p
     WHERE p.id = p_period_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting period was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_church_id::TEXT, 0)
    );
    PERFORM public.assert_church_accounting_permission(
        v_church_id, 'accounting.periods.manage'
    );

    IF v_status <> 'open' THEN
        RAISE EXCEPTION 'Only an open accounting period can be closed.'
            USING ERRCODE = '55000';
    END IF;

    SELECT s.functional_currency, s.timezone_name,
           pg_catalog.timezone(s.timezone_name, clock_timestamp())::DATE
      INTO v_currency, v_timezone, v_local_today
      FROM public.accounting_settings s
     WHERE s.church_id = v_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting settings were not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_end >= v_local_today THEN
        RAISE EXCEPTION 'A period can only be closed after its end date has fully elapsed in the church timezone.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = v_church_id
           AND fr.final_period_id = p_period_id
           AND fr.status = 'prepared'
    ) THEN
        RAISE EXCEPTION 'This is the final period of a prepared fiscal-year close; finalize it through the fiscal-year close workflow.'
            USING ERRCODE = '55000';
    END IF;

    PERFORM public.accounting_assert_period_close_ready(
        v_church_id, p_period_id, v_start, v_end,
        v_currency, v_timezone, NULL
    );

    UPDATE public.accounting_periods
       SET status = 'closed',
           closed_at = clock_timestamp(),
           closed_by = v_actor
     WHERE church_id = v_church_id
       AND id = p_period_id
       AND status = 'open';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Period state changed during close; retry after refreshing.'
            USING ERRCODE = '40001';
    END IF;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'accounting_period_closed',
        'accounting_period', p_period_id,
        'Accounting period closed after readiness checks passed.',
        pg_catalog.jsonb_build_object(
            'start_date', v_start,
            'end_date', v_end,
            'reason', btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_close_period(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_close_period(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_close_period(uuid, text) TO authenticated;

-- accounting_finalize_fiscal_year_close(p_close_run_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_finalize_fiscal_year_close(p_close_run_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_run RECORD;
    v_period_status TEXT;
    v_timezone TEXT;
    v_currency TEXT;
    v_local_today DATE;
    v_journal RECORD;
    v_opening_nonzero BOOLEAN;
    v_period_start DATE;
    v_month_count INTEGER;
BEGIN
    IF v_actor IS NULL OR p_close_run_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and fiscal-year close run are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Finalization reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT fr.*
      INTO v_run
      FROM public.accounting_fiscal_year_close_runs fr
     WHERE fr.id = p_close_run_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Fiscal-year close run was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_run.church_id::TEXT, 0)
    );
    PERFORM public.assert_church_accounting_permission(
        v_run.church_id, 'accounting.fiscal_year.close'
    );

    IF v_run.status <> 'prepared' THEN
        RAISE EXCEPTION 'Only a prepared fiscal-year close can be finalized.'
            USING ERRCODE = '55000';
    END IF;
    IF v_run.prepared_by = v_actor THEN
        RAISE EXCEPTION 'The fiscal-year close preparer cannot independently finalize the close.'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.timezone_name, s.functional_currency,
           pg_catalog.timezone(s.timezone_name, clock_timestamp())::DATE
      INTO v_timezone, v_currency, v_local_today
      FROM public.accounting_settings s
     WHERE s.church_id = v_run.church_id;

    IF NOT FOUND OR v_currency <> v_run.functional_currency THEN
        RAISE EXCEPTION 'Accounting settings are missing or the functional currency changed after preparation.'
            USING ERRCODE = '23514';
    END IF;
    IF v_run.fiscal_year_end >= v_local_today THEN
        RAISE EXCEPTION 'Fiscal year has not fully elapsed in the church timezone.'
            USING ERRCODE = '23514';
    END IF;

    SELECT p.status, p.start_date
      INTO v_period_status, v_period_start
      FROM public.accounting_periods p
     WHERE p.church_id = v_run.church_id
       AND p.id = v_run.final_period_id
     FOR UPDATE;

    IF NOT FOUND OR v_period_status <> 'open' THEN
        RAISE EXCEPTION 'The fiscal-year final period must remain open until this close is finalized.'
            USING ERRCODE = '23514';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_month_count
      FROM pg_catalog.generate_series(0, 11) AS gs(month_offset)
      JOIN public.accounting_periods p
        ON p.church_id = v_run.church_id
       AND p.period_type = 'monthly'
       AND p.start_date =
           (v_run.fiscal_year_start + pg_catalog.make_interval(months => gs.month_offset))::DATE
       AND p.end_date =
           (v_run.fiscal_year_start + pg_catalog.make_interval(months => gs.month_offset)
                                   + INTERVAL '1 month' - INTERVAL '1 day')::DATE
       AND p.status = CASE WHEN gs.month_offset = 11 THEN 'open' ELSE 'closed' END;

    IF v_month_count <> 12 THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: the 12 monthly periods are no longer in the required state (first 11 closed, final month open).'
            USING ERRCODE = '23514';
    END IF;

    IF v_run.journal_id IS NOT NULL THEN
        SELECT j.status, j.approved_by, j.created_by, j.posted_by,
               j.journal_date, j.period_id, j.source_type,
               j.functional_currency
          INTO v_journal
          FROM public.accounting_journals j
         WHERE j.church_id = v_run.church_id
           AND j.id = v_run.journal_id
         FOR UPDATE;

        IF NOT FOUND
           OR v_journal.status <> 'posted'
           OR v_journal.approved_by IS NULL
           OR v_journal.approved_by = v_journal.created_by
           OR v_journal.created_by <> v_run.prepared_by
           OR v_journal.source_type <> 'manual'
           OR v_journal.journal_date <> v_run.fiscal_year_end
           OR v_journal.period_id <> v_run.final_period_id
           OR v_journal.functional_currency <> v_run.functional_currency THEN
            RAISE EXCEPTION 'Fiscal-year closing journal must be posted through the standard independently approved manual-journal workflow.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    -- Re-run end-date readiness checks, excluding only the close journal
    -- associated with this run.
    PERFORM public.accounting_assert_period_close_ready(
        v_run.church_id,
        v_run.final_period_id,
        v_period_start,
        v_run.fiscal_year_end,
        v_run.functional_currency,
        v_timezone,
        v_run.journal_id
    );

    -- Recheck unresolved journals across the entire fiscal year.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = v_run.church_id
           AND j.journal_date BETWEEN v_run.fiscal_year_start AND v_run.fiscal_year_end
           AND j.status IN ('draft','submitted','approved')
           AND (v_run.journal_id IS NULL OR j.id <> v_run.journal_id)
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: unresolved journals remain in the fiscal year.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.church_id = v_run.church_id
           AND COALESCE(
               (e.source_event_at AT TIME ZONE v_timezone)::DATE,
               (e.created_at AT TIME ZONE v_timezone)::DATE
           ) BETWEEN v_run.fiscal_year_start AND v_run.fiscal_year_end
           AND e.status IN ('requires_review','journal_created')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: unresolved accounting source events were created or returned after preparation.'
            USING ERRCODE = '23514';
    END IF;

    -- Opening temporary-account balances must still be zero.
    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l
            ON l.church_id = j.church_id AND l.journal_id = j.id
          JOIN public.accounting_accounts a
            ON a.church_id = l.church_id AND a.id = l.account_id
         WHERE j.church_id = v_run.church_id
           AND j.journal_date < v_run.fiscal_year_start
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id, l.fund_id
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ) INTO v_opening_nonzero;

    IF v_opening_nonzero THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: prior-year income/expense opening balances are nonzero.'
            USING ERRCODE = '23514';
    END IF;

    -- After the closing journal posts, all income/expense balances for this
    -- fiscal year must net to zero by account and fund.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l
            ON l.church_id = j.church_id AND l.journal_id = j.id
          JOIN public.accounting_accounts a
            ON a.church_id = l.church_id AND a.id = l.account_id
         WHERE j.church_id = v_run.church_id
           AND j.journal_date BETWEEN v_run.fiscal_year_start AND v_run.fiscal_year_end
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id, l.fund_id
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: income/expense accounts still have nonzero balances after the closing journal.'
            USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_periods
       SET status = 'closed',
           closed_at = clock_timestamp(),
           closed_by = v_actor
     WHERE church_id = v_run.church_id
       AND id = v_run.final_period_id
       AND status = 'open';

    UPDATE public.accounting_fiscal_year_close_runs
       SET status = 'closed',
           closed_by = v_actor,
           closed_at = clock_timestamp(),
           updated_at = clock_timestamp()
     WHERE church_id = v_run.church_id
       AND id = p_close_run_id
       AND status = 'prepared';

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_run.church_id, v_actor, 'accounting_period_closed',
        'accounting_period', v_run.final_period_id,
        'Final fiscal-year accounting period closed after the approved closing journal was posted.',
        pg_catalog.jsonb_build_object(
            'fiscal_year_close_run_id', p_close_run_id,
            'fiscal_year_end', v_run.fiscal_year_end,
            'reason', btrim(p_reason)
        )
    );

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_run.church_id, v_actor, 'fiscal_year_closed',
        'fiscal_year_close', p_close_run_id,
        'Fiscal year closed after independent preparation, journal approval, posting and final readiness checks.',
        pg_catalog.jsonb_build_object(
            'fiscal_year_start', v_run.fiscal_year_start,
            'fiscal_year_end', v_run.fiscal_year_end,
            'final_period_id', v_run.final_period_id,
            'journal_id', v_run.journal_id,
            'prepared_by', v_run.prepared_by,
            'closed_by', v_actor,
            'reason', btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_finalize_fiscal_year_close(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_finalize_fiscal_year_close(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_finalize_fiscal_year_close(uuid, text) TO authenticated;

-- accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_start DATE := p_fiscal_year_start;
    v_end DATE;
    v_period_start DATE;
    v_final_period_id UUID;
    v_currency TEXT;
    v_timezone TEXT;
    v_start_month SMALLINT;
    v_local_today DATE;
    v_month_count INTEGER;
    v_opening_nonzero BOOLEAN;
    v_run_id UUID;
    v_journal_id UUID;
    v_line_count INTEGER;
    v_lines JSONB;
    v_description TEXT;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR v_start IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and fiscal-year start are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Preparation reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        p_church_id, 'accounting.fiscal_year.prepare'
    );
    PERFORM public.assert_church_accounting_permission(
        p_church_id, 'accounting.journals.create'
    );
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::TEXT, 0)
    );

    SELECT s.functional_currency, s.timezone_name, s.fiscal_year_start_month,
           pg_catalog.timezone(s.timezone_name, clock_timestamp())::DATE
      INTO v_currency, v_timezone, v_start_month, v_local_today
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id
       AND s.setup_completed_at IS NOT NULL
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Completed accounting setup is required before fiscal-year closing.'
            USING ERRCODE = '55000';
    END IF;

    IF EXTRACT(MONTH FROM v_start)::INTEGER <> v_start_month
       OR pg_catalog.date_trunc('month', v_start)::DATE <> v_start THEN
        RAISE EXCEPTION 'Fiscal-year start must be the first day of the configured fiscal-year start month.'
            USING ERRCODE = '22023';
    END IF;

    v_end := (v_start + INTERVAL '1 year' - INTERVAL '1 day')::DATE;

    IF v_end >= v_local_today THEN
        RAISE EXCEPTION 'A fiscal year can only be closed after its end date has fully elapsed in the church timezone.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = p_church_id
           AND fr.fiscal_year_start = v_start
    ) THEN
        RAISE EXCEPTION 'A fiscal-year close run already exists for this fiscal year; duplicate preparation is blocked.'
            USING ERRCODE = '23505';
    END IF;

    -- Require all 12 monthly periods, with the first 11 closed and the final
    -- month open so the standard journal workflow can post the close journal.
    SELECT pg_catalog.count(*)::INTEGER
      INTO v_month_count
      FROM pg_catalog.generate_series(0, 11) AS gs(month_offset)
      JOIN public.accounting_periods p
        ON p.church_id = p_church_id
       AND p.period_type = 'monthly'
       AND p.start_date =
           (v_start + pg_catalog.make_interval(months => gs.month_offset))::DATE
       AND p.end_date =
           (v_start + pg_catalog.make_interval(months => gs.month_offset)
                    + INTERVAL '1 month' - INTERVAL '1 day')::DATE
       AND p.status = CASE WHEN gs.month_offset = 11 THEN 'open' ELSE 'closed' END;

    IF v_month_count <> 12 THEN
        RAISE EXCEPTION 'Fiscal-year preparation requires 12 contiguous monthly periods: the first 11 closed and the final month open.'
            USING ERRCODE = '23514';
    END IF;

    SELECT p.id, p.start_date
      INTO v_final_period_id, v_period_start
      FROM public.accounting_periods p
     WHERE p.church_id = p_church_id
       AND p.period_type = 'monthly'
       AND p.start_date = pg_catalog.date_trunc('month', v_end)::DATE
       AND p.end_date = v_end
       AND p.status = 'open'
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The final fiscal-year accounting period is not open.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = p_church_id
           AND j.journal_date BETWEEN v_start AND v_end
           AND j.status IN ('draft','submitted','approved')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: unresolved draft, submitted or approved journals remain in the fiscal year.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.church_id = p_church_id
           AND COALESCE(
               (e.source_event_at AT TIME ZONE v_timezone)::DATE,
               (e.created_at AT TIME ZONE v_timezone)::DATE
           ) BETWEEN v_start AND v_end
           AND e.status IN ('requires_review','journal_created')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: unresolved accounting source events remain.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_accounts ra
         WHERE ra.church_id = p_church_id
           AND ra.is_active IS TRUE
           AND NOT EXISTS (
               SELECT 1
                 FROM public.accounting_reconciliations r
                 JOIN public.accounting_reconciliation_statements st
                   ON st.church_id = r.church_id
                  AND st.id = r.statement_id
                WHERE r.church_id = p_church_id
                  AND r.reconciliation_account_id = ra.id
                  AND r.status = 'completed'
                  AND st.status = 'reconciled'
                  AND st.statement_start_date <= v_end
                  AND st.statement_end_date >= v_end
           )
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: every active reconciliation account needs a completed statement covering the fiscal-year end date.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id = p_church_id
           AND p.currency_code <> v_currency
           AND p.native_balance <> 0
    ) AND NOT EXISTS (
        SELECT 1
          FROM public.accounting_fx_valuation_runs vr
         WHERE vr.church_id = p_church_id
           AND vr.accounting_period_id = v_final_period_id
           AND vr.status IN ('posted','no_adjustment')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: foreign-currency monetary positions require a completed final-period FX valuation.'
            USING ERRCODE = '23514';
    END IF;

    -- Opening income/expense balances must already be zero. Otherwise the
    -- current year close would accidentally absorb prior-year retained results.
    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l
            ON l.church_id = j.church_id AND l.journal_id = j.id
          JOIN public.accounting_accounts a
            ON a.church_id = l.church_id AND a.id = l.account_id
         WHERE j.church_id = p_church_id
           AND j.journal_date < v_start
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id, l.fund_id
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ) INTO v_opening_nonzero;

    IF v_opening_nonzero THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: income or expense accounts have nonzero opening balances. Resolve prior-year closing history first.'
            USING ERRCODE = '23514';
    END IF;

    -- Existing posted journal balances must use the current functional currency.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = p_church_id
           AND j.journal_date <= v_end
           AND j.status IN ('posted','reversed')
           AND j.functional_currency <> v_currency
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: posted journal history contains a different functional currency.'
            USING ERRCODE = '23514';
    END IF;

    -- Every posting account with activity must still be eligible for a new
    -- controlled closing entry, and every affected fund must remain active.
    IF EXISTS (
        WITH movement AS (
            SELECT l.fund_id, l.account_id, l.department_id
              FROM public.accounting_journals j
              JOIN public.accounting_journal_lines l
                ON l.church_id = j.church_id AND l.journal_id = j.id
              JOIN public.accounting_accounts a
                ON a.church_id = l.church_id AND a.id = l.account_id
             WHERE j.church_id = p_church_id
               AND j.journal_date BETWEEN v_start AND v_end
               AND j.status IN ('posted','reversed')
               AND a.account_type IN ('income','expense')
             GROUP BY l.fund_id, l.account_id, l.department_id
            HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
        )
        SELECT 1
          FROM movement m
          JOIN public.accounting_accounts a
            ON a.church_id = p_church_id AND a.id = m.account_id
          LEFT JOIN public.accounting_funds f
            ON f.church_id = p_church_id AND f.id = m.fund_id
         WHERE a.is_active IS NOT TRUE
            OR a.allow_direct_posting IS NOT TRUE
            OR a.currency_code <> v_currency
            OR f.id IS NULL
            OR f.is_active IS NOT TRUE
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: an income/expense account or fund with a nonzero closing balance is inactive, non-postable or uses a different currency.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        WITH movement AS (
            SELECT l.fund_id, l.account_id, l.department_id
              FROM public.accounting_journals j
              JOIN public.accounting_journal_lines l
                ON l.church_id = j.church_id AND l.journal_id = j.id
              JOIN public.accounting_accounts a
                ON a.church_id = l.church_id AND a.id = l.account_id
             WHERE j.church_id = p_church_id
               AND j.journal_date BETWEEN v_start AND v_end
               AND j.status IN ('posted','reversed')
               AND a.account_type IN ('income','expense')
               AND l.department_id IS NOT NULL
             GROUP BY l.fund_id, l.account_id, l.department_id
            HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
        )
        SELECT 1
          FROM movement m
          JOIN public.accounting_departments d
            ON d.church_id = p_church_id AND d.id = m.department_id
         WHERE d.is_active IS NOT TRUE
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: an inactive department has income/expense activity. Restore the department or resolve the historical dimension before closing.'
            USING ERRCODE = '23514';
    END IF;

    -- A fund with nonzero P&L movement must have an explicit valid mapping.
    IF EXISTS (
        WITH movement AS (
            SELECT l.fund_id
              FROM public.accounting_journals j
              JOIN public.accounting_journal_lines l
                ON l.church_id = j.church_id AND l.journal_id = j.id
              JOIN public.accounting_accounts a
                ON a.church_id = l.church_id AND a.id = l.account_id
             WHERE j.church_id = p_church_id
               AND j.journal_date BETWEEN v_start AND v_end
               AND j.status IN ('posted','reversed')
               AND a.account_type IN ('income','expense')
             GROUP BY l.fund_id, l.account_id, l.department_id
            HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
        )
        SELECT 1
          FROM movement m
          LEFT JOIN public.accounting_funds f
            ON f.church_id = p_church_id AND f.id = m.fund_id
          LEFT JOIN public.accounting_fund_net_asset_mappings mp
            ON mp.church_id = p_church_id AND mp.fund_id = m.fund_id
          LEFT JOIN public.accounting_accounts na
            ON na.church_id = p_church_id AND na.id = mp.net_asset_account_id
         WHERE f.id IS NULL
            OR mp.id IS NULL
            OR na.id IS NULL
            OR na.account_type <> 'net_assets'
            OR na.normal_balance <> 'credit'
            OR na.is_active IS NOT TRUE
            OR na.allow_direct_posting IS NOT TRUE
            OR na.currency_code <> v_currency
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: one or more funds with operating activity lack a valid explicit net-asset mapping.'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_fiscal_year_close_runs (
        church_id, fiscal_year_start, fiscal_year_end, final_period_id,
        functional_currency, status, reason, prepared_by
    ) VALUES (
        p_church_id, v_start, v_end, v_final_period_id,
        v_currency, 'prepared', btrim(p_reason), v_actor
    )
    RETURNING id INTO v_run_id;

    -- Store a deterministic snapshot by account/fund/department. Closing
    -- balances are in the functional currency only.
    WITH movement AS (
        SELECT
            l.fund_id,
            l.account_id,
            l.department_id,
            a.account_code,
            a.account_name,
            f.fund_code,
            pg_catalog.sum(l.debit_amount - l.credit_amount)::NUMERIC(20,4)
                AS signed_balance
        FROM public.accounting_journals j
        JOIN public.accounting_journal_lines l
          ON l.church_id = j.church_id AND l.journal_id = j.id
        JOIN public.accounting_accounts a
          ON a.church_id = l.church_id AND a.id = l.account_id
        JOIN public.accounting_funds f
          ON f.church_id = l.church_id AND f.id = l.fund_id
        WHERE j.church_id = p_church_id
          AND j.journal_date BETWEEN v_start AND v_end
          AND j.status IN ('posted','reversed')
          AND a.account_type IN ('income','expense')
        GROUP BY l.fund_id, l.account_id, l.department_id,
                 a.account_code, a.account_name, f.fund_code
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ),
    fund_totals AS (
        SELECT fund_id, pg_catalog.sum(signed_balance)::NUMERIC(20,4) AS signed_total
          FROM movement
         GROUP BY fund_id
    ),
    candidates AS (
        SELECT
            'temporary_account'::TEXT AS line_kind,
            m.fund_id,
            m.account_id,
            m.department_id,
            m.account_code,
            m.account_name,
            m.signed_balance,
            GREATEST(-m.signed_balance, 0)::NUMERIC(20,4) AS debit_amount,
            GREATEST(m.signed_balance, 0)::NUMERIC(20,4) AS credit_amount,
            pg_catalog.left(
                'Fiscal-year close - ' || m.account_code || ' ' || m.account_name,
                500
            ) AS line_description,
            m.fund_code,
            1 AS sort_group
        FROM movement m

        UNION ALL

        SELECT
            'net_asset_offset'::TEXT,
            ft.fund_id,
            mp.net_asset_account_id,
            NULL::UUID,
            na.account_code,
            na.account_name,
            ft.signed_total,
            GREATEST(ft.signed_total, 0)::NUMERIC(20,4),
            GREATEST(-ft.signed_total, 0)::NUMERIC(20,4),
            pg_catalog.left(
                'Fiscal-year net result transfer - ' || f.fund_code,
                500
            ),
            f.fund_code,
            2
        FROM fund_totals ft
        JOIN public.accounting_funds f
          ON f.church_id = p_church_id AND f.id = ft.fund_id
        JOIN public.accounting_fund_net_asset_mappings mp
          ON mp.church_id = p_church_id AND mp.fund_id = ft.fund_id
        JOIN public.accounting_accounts na
          ON na.church_id = p_church_id AND na.id = mp.net_asset_account_id
        WHERE ft.signed_total <> 0
    ),
    numbered AS (
        SELECT
            row_number() OVER (
                ORDER BY fund_code, sort_group, account_code, account_name,
                         department_id NULLS FIRST
            )::INTEGER AS line_number,
            *
        FROM candidates
    )
    INSERT INTO public.accounting_fiscal_year_close_items (
        church_id, close_run_id, line_number, line_kind, fund_id,
        account_id, department_id, account_code_snapshot,
        account_name_snapshot, line_description_snapshot,
        signed_balance_snapshot, debit_amount, credit_amount
    )
    SELECT
        p_church_id, v_run_id, line_number, line_kind, fund_id,
        account_id, department_id, account_code, account_name,
        line_description, signed_balance, debit_amount, credit_amount
    FROM numbered;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_line_count
      FROM public.accounting_fiscal_year_close_items i
     WHERE i.church_id = p_church_id
       AND i.close_run_id = v_run_id;

    IF v_line_count = 1 OR v_line_count > 500 THEN
        RAISE EXCEPTION 'Fiscal-year closing journal requires between 2 and 500 lines; generated line count was %.', v_line_count
            USING ERRCODE = '23514';
    END IF;

    IF v_line_count >= 2 THEN
        SELECT pg_catalog.jsonb_agg(
                   pg_catalog.jsonb_build_object(
                       'account_id', i.account_id,
                       'fund_id', i.fund_id,
                       'department_id', i.department_id,
                       'debit_amount', i.debit_amount,
                       'credit_amount', i.credit_amount,
                       'description', i.line_description_snapshot
                   )
                   ORDER BY i.line_number
               )
          INTO v_lines
          FROM public.accounting_fiscal_year_close_items i
         WHERE i.church_id = p_church_id
           AND i.close_run_id = v_run_id;

        v_description := pg_catalog.left(
            'Fiscal-year closing entries for ' ||
            pg_catalog.to_char(v_start, 'YYYY-MM-DD') || ' to ' ||
            pg_catalog.to_char(v_end, 'YYYY-MM-DD') || '. ' ||
            btrim(p_reason),
            500
        );

        -- Uses the existing secure journal creation pipeline. The resulting
        -- journal is a normal manual draft; ordinary submit/approve/post
        -- controls, including independent approval and reconciliation
        -- cutoffs, remain authoritative.
        v_journal_id := public.accounting_create_journal(
            p_church_id, v_final_period_id, v_end, v_description, v_lines
        );

        UPDATE public.accounting_fiscal_year_close_runs
           SET journal_id = v_journal_id,
               updated_at = clock_timestamp()
         WHERE church_id = p_church_id AND id = v_run_id;

        UPDATE public.accounting_fiscal_year_close_items i
           SET journal_line_id = jl.id
          FROM public.accounting_journal_lines jl
         WHERE i.church_id = p_church_id
           AND i.close_run_id = v_run_id
           AND jl.church_id = p_church_id
           AND jl.journal_id = v_journal_id
           AND jl.line_number = i.line_number;
    END IF;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        p_church_id, v_actor, 'fiscal_year_close_prepared',
        'fiscal_year_close', v_run_id,
        'Fiscal-year closing snapshot prepared; generated journal, when needed, remains subject to the standard journal workflow.',
        pg_catalog.jsonb_build_object(
            'fiscal_year_start', v_start,
            'fiscal_year_end', v_end,
            'final_period_id', v_final_period_id,
            'functional_currency', v_currency,
            'journal_id', v_journal_id,
            'line_count', v_line_count,
            'reason', btrim(p_reason)
        )
    );

    RETURN v_run_id;
END;
$function$
;

ALTER FUNCTION public.accounting_prepare_fiscal_year_close(uuid, date, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_prepare_fiscal_year_close(uuid, date, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_prepare_fiscal_year_close(uuid, date, text) TO authenticated;

-- accounting_reopen_period(p_period_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reopen_period(p_period_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_start DATE;
    v_end DATE;
    v_status TEXT;
    v_closed_by UUID;
BEGIN
    IF v_actor IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and period are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Reopen reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id, p.start_date, p.end_date, p.status, p.closed_by
      INTO v_church_id, v_start, v_end, v_status, v_closed_by
      FROM public.accounting_periods p
     WHERE p.id = p_period_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting period was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_church_id::TEXT, 0)
    );
    PERFORM public.assert_church_accounting_permission(
        v_church_id, 'accounting.periods.reopen'
    );

    IF v_status <> 'closed' THEN
        RAISE EXCEPTION 'Only a closed period can be reopened. Locked periods require a separately governed unlock process.'
            USING ERRCODE = '55000';
    END IF;

    IF v_closed_by IS NOT NULL AND v_closed_by = v_actor THEN
        RAISE EXCEPTION 'The user who closed the period cannot independently reopen it.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_periods later_period
         WHERE later_period.church_id = v_church_id
           AND later_period.start_date > v_end
           AND later_period.status IN ('closed','locked')
    ) THEN
        RAISE EXCEPTION 'A later period is already closed or locked; reopen periods in reverse chronological order.'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = v_church_id
           AND fr.status = 'closed'
           AND fr.fiscal_year_start <= v_start
           AND fr.fiscal_year_end >= v_end
    ) THEN
        RAISE EXCEPTION 'A completed fiscal-year close covers this period; use the fiscal-year correction workflow.'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = v_church_id
           AND fr.status = 'prepared'
           AND fr.fiscal_year_start <= v_start
           AND fr.fiscal_year_end >= v_end
    ) THEN
        RAISE EXCEPTION 'A prepared fiscal-year close covers this period; finish or resolve that close before reopening an earlier period.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.accounting_periods
       SET status = 'open',
           closed_at = NULL,
           closed_by = NULL
     WHERE church_id = v_church_id
       AND id = p_period_id
       AND status = 'closed';

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'accounting_period_reopened',
        'accounting_period', p_period_id,
        'Accounting period reopened by an independent authorized user.',
        pg_catalog.jsonb_build_object(
            'start_date', v_start,
            'end_date', v_end,
            'previous_closed_by', v_closed_by,
            'reason', btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_reopen_period(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reopen_period(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_reopen_period(uuid, text) TO authenticated;

-- accounting_set_fund_net_asset_mapping(p_church_id uuid, p_fund_id uuid, p_net_asset_account_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_set_fund_net_asset_mapping(p_church_id uuid, p_fund_id uuid, p_net_asset_account_id uuid, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_functional_currency TEXT;
    v_fund_type TEXT;
    v_mapping_id UUID;
    v_account_type TEXT;
    v_account_normal_balance TEXT;
    v_account_active BOOLEAN;
    v_direct_posting BOOLEAN;
    v_account_currency TEXT;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL
       OR p_fund_id IS NULL OR p_net_asset_account_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, church, fund and net-asset account are required.'
            USING ERRCODE = '42501';
    END IF;

    IF length(btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Mapping reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        p_church_id, 'accounting.fiscal_year.configure'
    );
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::TEXT, 0)
    );

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting settings were not found for this church.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT f.fund_type
      INTO v_fund_type
      FROM public.accounting_funds f
     WHERE f.church_id = p_church_id
       AND f.id = p_fund_id
       AND f.is_active IS TRUE
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active fund belonging to this church is required.'
            USING ERRCODE = '23503';
    END IF;

    SELECT a.account_type, a.normal_balance, a.is_active, a.allow_direct_posting, a.currency_code
      INTO v_account_type, v_account_normal_balance, v_account_active, v_direct_posting, v_account_currency
      FROM public.accounting_accounts a
     WHERE a.church_id = p_church_id
       AND a.id = p_net_asset_account_id
     FOR SHARE;

    IF NOT FOUND
       OR v_account_type <> 'net_assets'
       OR v_account_normal_balance <> 'credit'
       OR v_account_active IS NOT TRUE
       OR v_direct_posting IS NOT TRUE
       OR v_account_currency <> v_functional_currency THEN
        RAISE EXCEPTION
            'Mapping target must be an active, direct-posting net-assets account in the church functional currency.'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_fund_net_asset_mappings (
        church_id, fund_id, net_asset_account_id, change_reason,
        created_by, updated_by
    ) VALUES (
        p_church_id, p_fund_id, p_net_asset_account_id, btrim(p_reason),
        v_actor, v_actor
    )
    ON CONFLICT (church_id, fund_id)
    DO UPDATE SET
        net_asset_account_id = EXCLUDED.net_asset_account_id,
        change_reason = EXCLUDED.change_reason,
        updated_by = EXCLUDED.updated_by,
        updated_at = clock_timestamp()
    RETURNING id INTO v_mapping_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        p_church_id, v_actor, 'fund_net_asset_mapping_updated',
        'fund_net_asset_mapping', v_mapping_id,
        'Fund net-asset account mapping was created or updated.',
        pg_catalog.jsonb_build_object(
            'fund_id', p_fund_id,
            'fund_type', v_fund_type,
            'net_asset_account_id', p_net_asset_account_id,
            'reason', btrim(p_reason)
        )
    );

    RETURN v_mapping_id;
END;
$function$
;

ALTER FUNCTION public.accounting_set_fund_net_asset_mapping(uuid, uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_set_fund_net_asset_mapping(uuid, uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_set_fund_net_asset_mapping(uuid, uuid, uuid, text) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15d-event-ticket-accounting-functions-reference.sql
-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_confirm_event_ticket_delivery(p_event_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_confirm_event_ticket_delivery(p_event_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_event RECORD;
    v_confirmation RECORD;
    v_tx RECORD;
    v_result JSONB;
    v_created_count INTEGER := 0;
    v_waiting_count INTEGER := 0;
    v_review_count INTEGER := 0;
    v_blocking_count INTEGER := 0;
    v_confirmation_inserted BOOLEAN := FALSE;
    v_inserted_rows INTEGER := 0;
BEGIN
    IF v_actor IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and event are required to confirm delivery.' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Provide a delivery confirmation reason between 10 and 500 characters.' USING ERRCODE = '22023';
    END IF;

    SELECT e.id, e.church_id, e.title, e.pricing_type
      INTO v_event
      FROM public.events e
     WHERE e.id = p_event_id AND public.can_manage_event(e.id)
     FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'You are not authorized to confirm delivery for this event.' USING ERRCODE = '42501';
    END IF;
    IF v_event.pricing_type IS DISTINCT FROM 'paid' THEN
        RAISE EXCEPTION 'Delivery accounting confirmation is only available for paid events.' USING ERRCODE = '55000';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER INTO v_blocking_count
      FROM public.event_ticket_orders o
     WHERE o.event_id = p_event_id
       AND o.payment_status = 'COMPLETED'
       AND o.ticket_status <> 'ISSUED';
    IF v_blocking_count > 0 THEN
        RAISE EXCEPTION 'Delivery cannot be confirmed while completed ticket payments remain unfulfilled. Resolve ticket fulfillment first.' USING ERRCODE = '55000';
    END IF;

    INSERT INTO public.event_ticket_delivery_confirmations (
        church_id, event_id, confirmed_by, reason
    ) VALUES (
        v_event.church_id, p_event_id, v_actor, pg_catalog.btrim(p_reason)
    )
    ON CONFLICT (event_id) DO NOTHING;
    GET DIAGNOSTICS v_inserted_rows = ROW_COUNT;
    v_confirmation_inserted := v_inserted_rows = 1;

    SELECT d.id, d.confirmed_by, d.confirmed_at, d.reason
      INTO v_confirmation
      FROM public.event_ticket_delivery_confirmations d
     WHERE d.event_id = p_event_id
     FOR SHARE;

    FOR v_tx IN
        SELECT o.transaction_id
          FROM public.event_ticket_orders o
         WHERE o.event_id = p_event_id
           AND o.payment_status = 'COMPLETED'
           AND o.ticket_status = 'ISSUED'
           AND o.transaction_id IS NOT NULL
         ORDER BY o.created_at, o.id
    LOOP
        BEGIN
            v_result := public.accounting_event_ticket_try_recognize_order(v_tx.transaction_id);
            IF v_result->>'status' = 'journal_created' THEN
                v_created_count := v_created_count + 1;
            ELSIF v_result->>'status' IN (
                'waiting_for_payment_journal_posting',
                'waiting_for_payment_accounting_capture'
            ) THEN
                v_waiting_count := v_waiting_count + 1;
            ELSIF v_result->>'status' = 'requires_review' THEN
                v_review_count := v_review_count + 1;
            END IF;
        EXCEPTION WHEN OTHERS THEN
            v_review_count := v_review_count + 1;
            RAISE WARNING 'Event-ticket revenue recognition failed for transaction %: %',
                v_tx.transaction_id, SQLERRM;
        END;
    END LOOP;

    RETURN pg_catalog.jsonb_build_object(
        'event_id',p_event_id,
        'confirmation_id',v_confirmation.id,
        'confirmed_at',v_confirmation.confirmed_at,
        'confirmed_by',v_confirmation.confirmed_by,
        'idempotent_confirmation',NOT v_confirmation_inserted,
        'recognition_journals_created',v_created_count,
        'waiting_for_receipt_posting_or_capture',v_waiting_count,
        'requires_review',v_review_count
    );
END;
$function$
;

ALTER FUNCTION public.accounting_confirm_event_ticket_delivery(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_confirm_event_ticket_delivery(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_confirm_event_ticket_delivery(uuid, text) TO authenticated;

-- accounting_event_ticket_checkout_is_ready(p_church_id uuid, p_source_currency text, p_source_amount numeric)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=true
CREATE OR REPLACE FUNCTION public.accounting_event_ticket_checkout_is_ready(p_church_id uuid, p_source_currency text, p_source_amount numeric)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_settings RECORD;
    v_mapping RECORD;
    v_source_currency TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_source_currency, '')));
    v_functional_currency TEXT;
    v_business_date DATE;
    v_source_scale SMALLINT;
    v_functional_scale SMALLINT;
    v_rate NUMERIC(20, 10) := 1;
    v_rate_id UUID;
    v_functional_amount NUMERIC;
BEGIN
    IF p_church_id IS NULL
       OR v_source_currency !~ '^[A-Z]{3}$'
       OR p_source_amount IS NULL
       OR p_source_amount <= 0
       OR p_source_amount > 1000000000
       OR p_source_amount::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RETURN FALSE;
    END IF;

    SELECT s.functional_currency, s.timezone_name, s.setup_completed_at
      INTO v_settings
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id
     FOR SHARE;

    IF NOT FOUND
       OR v_settings.setup_completed_at IS NULL
       OR v_settings.functional_currency NOT IN ('UGX', 'USD')
       OR NULLIF(pg_catalog.btrim(v_settings.timezone_name), '') IS NULL THEN
        RETURN FALSE;
    END IF;

    v_functional_currency := pg_catalog.upper(v_settings.functional_currency);
    v_business_date := (
        pg_catalog.clock_timestamp() AT TIME ZONE v_settings.timezone_name
    )::DATE;

    v_source_scale := public.accounting_currency_minor_unit(v_source_currency);
    v_functional_scale := public.accounting_currency_minor_unit(v_functional_currency);

    IF v_source_scale IS NULL OR v_source_scale < 0 OR v_source_scale > 4
       OR v_functional_scale IS NULL OR v_functional_scale < 0 OR v_functional_scale > 4
       OR p_source_amount <> pg_catalog.round(p_source_amount, v_source_scale) THEN
        RETURN FALSE;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.accounting_church_currencies AS cc
         WHERE cc.church_id = p_church_id
           AND cc.currency_code = v_source_currency
           AND cc.is_enabled IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_church_currencies AS cc
         WHERE cc.church_id = p_church_id
           AND cc.currency_code = v_functional_currency
           AND cc.is_enabled IS TRUE
    ) THEN
        RETURN FALSE;
    END IF;

    IF v_source_currency <> v_functional_currency THEN
        SELECT r.rate_id, r.rate_value
          INTO v_rate_id, v_rate
          FROM public.accounting_select_approved_exchange_rate(
              p_church_id,
              v_source_currency,
              v_functional_currency,
              v_business_date,
              'spot'
          ) AS r;

        IF NOT FOUND
           OR v_rate IS NULL
           OR v_rate <= 0
           OR v_rate::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RETURN FALSE;
        END IF;
    END IF;

    v_functional_amount := pg_catalog.round(
        p_source_amount * v_rate,
        v_functional_scale
    );

    IF v_functional_amount IS NULL
       OR v_functional_amount <= 0
       OR v_functional_amount::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RETURN FALSE;
    END IF;

    SELECT m.*
      INTO v_mapping
      FROM public.accounting_event_ticket_mappings AS m
     WHERE m.church_id = p_church_id
       AND m.is_active IS TRUE
     FOR SHARE;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    -- The eventual deferred-revenue journal must belong to exactly one open
    -- period on the church-local business date; preflight this before payment.
    IF (
        SELECT pg_catalog.count(*)
          FROM public.accounting_periods AS p
         WHERE p.church_id = p_church_id
           AND p.status = 'open'
           AND p.start_date <= v_business_date
           AND p.end_date >= v_business_date
    ) <> 1 THEN
        RETURN FALSE;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.accounting_accounts AS a
         WHERE a.church_id = p_church_id
           AND a.id = v_mapping.clearing_account_id
           AND a.account_type = 'asset'
           AND a.normal_balance = 'debit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE
           AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_accounts AS a
         WHERE a.church_id = p_church_id
           AND a.id = v_mapping.deferred_revenue_account_id
           AND a.account_type = 'liability'
           AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE
           AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_accounts AS a
         WHERE a.church_id = p_church_id
           AND a.id = v_mapping.ticket_income_account_id
           AND a.account_type = 'income'
           AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE
           AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_funds AS f
         WHERE f.church_id = p_church_id
           AND f.id = v_mapping.fund_id
           AND f.is_active IS TRUE
    ) OR (
        v_mapping.department_id IS NOT NULL
        AND NOT EXISTS (
            SELECT 1
              FROM public.accounting_departments AS d
             WHERE d.church_id = p_church_id
               AND d.id = v_mapping.department_id
               AND d.is_active IS TRUE
        )
    ) THEN
        RETURN FALSE;
    END IF;

    RETURN TRUE;
EXCEPTION
    -- Missing configuration, stale schema, invalid timezone, or any other
    -- preflight failure must block payment rather than become an unaccounted sale.
    WHEN OTHERS THEN
        RETURN FALSE;
END;
$function$
;

ALTER FUNCTION public.accounting_event_ticket_checkout_is_ready(uuid, text, numeric) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_checkout_is_ready(uuid, text, numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_event_ticket_checkout_is_ready(uuid, text, numeric) TO service_role;

-- accounting_event_ticket_create_journal(p_church_id uuid, p_source_event_id uuid, p_journal_date date, p_functional_currency text, p_amount numeric, p_source_type text, p_debit_account_id uuid, p_credit_account_id uuid, p_fund_id uuid, p_department_id uuid, p_description text, p_debit_description text, p_credit_description text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_event_ticket_create_journal(p_church_id uuid, p_source_event_id uuid, p_journal_date date, p_functional_currency text, p_amount numeric, p_source_type text, p_debit_account_id uuid, p_credit_account_id uuid, p_fund_id uuid, p_department_id uuid, p_description text, p_debit_description text, p_credit_description text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_period_id UUID;
    v_period_count INTEGER;
    v_threshold NUMERIC(20,4);
    v_journal_number TEXT;
    v_prefix TEXT;
    v_next_number BIGINT;
    v_journal_id UUID;
    v_totals RECORD;
BEGIN
    IF p_source_type IS NULL
       OR p_source_type NOT IN ('event_ticket_payment','event_ticket_revenue')
       OR p_church_id IS NULL OR p_source_event_id IS NULL
       OR p_journal_date IS NULL
       OR p_functional_currency IS NULL OR p_functional_currency NOT IN ('UGX','USD')
       OR p_amount IS NULL OR p_amount <= 0
       OR p_amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR (p_functional_currency = 'UGX' AND p_amount <> pg_catalog.trunc(p_amount))
       OR (p_functional_currency = 'USD' AND p_amount <> pg_catalog.round(p_amount,2))
       OR p_debit_account_id IS NULL OR p_credit_account_id IS NULL
       OR p_fund_id IS NULL THEN
        RAISE EXCEPTION 'Invalid internal event-ticket journal arguments.' USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::TEXT, 0));

    SELECT s.journal_approval_threshold
      INTO v_threshold
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id AND s.setup_completed_at IS NOT NULL
     FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Completed church accounting setup is required to create ticket journals.' USING ERRCODE = '55000';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_period_count
      FROM public.accounting_periods p
     WHERE p.church_id = p_church_id
       AND p.status = 'open'
       AND p.start_date <= p_journal_date
       AND p.end_date >= p_journal_date;
    IF v_period_count <> 1 THEN
        RAISE EXCEPTION 'The event-ticket journal date must belong to exactly one open accounting period.' USING ERRCODE = '23514';
    END IF;

    SELECT p.id INTO v_period_id
      FROM public.accounting_periods p
     WHERE p.church_id = p_church_id
       AND p.status = 'open'
       AND p.start_date <= p_journal_date
       AND p.end_date >= p_journal_date
     FOR UPDATE;

    v_prefix := 'PJ-' || pg_catalog.to_char(p_journal_date, 'YYYY') || '-';
    SELECT pg_catalog.count(*) + 1 INTO v_next_number
      FROM public.accounting_journals j
     WHERE j.church_id = p_church_id
       AND j.journal_number LIKE v_prefix || '%';
    v_journal_number := v_prefix || pg_catalog.lpad(v_next_number::TEXT, 6, '0');

    INSERT INTO public.accounting_journals (
        church_id, journal_number, period_id, journal_date, description,
        functional_currency, source_type, source_event_id, status,
        total_debits, total_credits, approval_required, created_by
    ) VALUES (
        p_church_id, v_journal_number, v_period_id, p_journal_date,
        pg_catalog.left(p_description, 500), p_functional_currency,
        p_source_type, p_source_event_id, 'draft', 0, 0, FALSE, NULL
    ) RETURNING id INTO v_journal_id;

    SELECT r.total_debits, r.total_credits, r.line_count
      INTO v_totals
      FROM public.accounting_replace_journal_lines(
        p_church_id,
        v_journal_id,
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'account_id', p_debit_account_id,
                'fund_id', p_fund_id,
                'department_id', p_department_id,
                'description', pg_catalog.left(p_debit_description, 500),
                'debit_amount', p_amount,
                'credit_amount', 0
            ),
            pg_catalog.jsonb_build_object(
                'account_id', p_credit_account_id,
                'fund_id', p_fund_id,
                'department_id', p_department_id,
                'description', pg_catalog.left(p_credit_description, 500),
                'debit_amount', 0,
                'credit_amount', p_amount
            )
        )
      ) r;

    PERFORM public.accounting_assert_journal_native_snapshots(v_journal_id);

    UPDATE public.accounting_journals
       SET status = 'submitted',
           total_debits = v_totals.total_debits,
           total_credits = v_totals.total_credits,
           approval_required = v_totals.total_debits >= v_threshold,
           submitted_at = pg_catalog.clock_timestamp(),
           submitted_by = NULL
     WHERE church_id = p_church_id AND id = v_journal_id;

    UPDATE public.accounting_source_events
       SET status = 'journal_created',
           processed_at = pg_catalog.clock_timestamp(),
           error_message = NULL
     WHERE church_id = p_church_id AND id = p_source_event_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        p_church_id, NULL, 'payment_event_recorded', 'source_event', p_source_event_id,
        'Event-ticket accounting source event converted into a submitted journal.',
        pg_catalog.jsonb_build_object(
            'journal_id', v_journal_id,
            'journal_number', v_journal_number,
            'source_type', p_source_type,
            'journal_date', p_journal_date,
            'functional_currency', p_functional_currency,
            'functional_amount', v_totals.total_debits
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'journal_id', v_journal_id,
        'journal_number', v_journal_number,
        'status', 'journal_created',
        'approval_required', v_totals.total_debits >= v_threshold,
        'total_amount', v_totals.total_debits
    );
END;
$function$
;

ALTER FUNCTION public.accounting_event_ticket_create_journal(uuid, uuid, date, text, numeric, text, uuid, uuid, uuid, uuid, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_create_journal(uuid, uuid, date, text, numeric, text, uuid, uuid, uuid, uuid, text, text, text) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_event_ticket_try_recognize_order(p_transaction_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_event_ticket_try_recognize_order(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_tx RECORD;
    v_order RECORD;
    v_confirmation RECORD;
    v_snapshot RECORD;
    v_payment_event RECORD;
    v_payment_journal RECORD;
    v_revenue_event_id UUID;
    v_revenue_event_status TEXT;
    v_existing_journal_id UUID;
    v_functional_date DATE;
    v_period_count INTEGER;
    v_settings RECORD;
    v_journal_result JSONB;
BEGIN
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A ticket payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND OR v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_tx.payment_method,'')) IS DISTINCT FROM 'pesapal'
       OR v_tx.status IS DISTINCT FROM 'COMPLETED' THEN
        RETURN pg_catalog.jsonb_build_object('status','not_eligible');
    END IF;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED' THEN
        RETURN pg_catalog.jsonb_build_object('status','ticket_not_fulfilled');
    END IF;

    SELECT d.id, d.confirmed_at, d.reason
      INTO v_confirmation
      FROM public.event_ticket_delivery_confirmations d
     WHERE d.church_id = v_order.church_id AND d.event_id = v_order.event_id
     FOR SHARE;
    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status','waiting_for_event_delivery_confirmation');
    END IF;

    SELECT e.id, e.status, e.source_amount, e.source_currency,
           e.functional_currency, e.exchange_rate, e.functional_amount
      INTO v_payment_event
      FROM public.accounting_source_events e
     WHERE e.church_id = v_order.church_id
       AND e.source_type = 'pesapal_transaction'
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = 'ticket_payment_completed'
     FOR SHARE;
    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status','waiting_for_payment_accounting_capture');
    END IF;

    SELECT j.id, j.status
      INTO v_payment_journal
      FROM public.accounting_journals j
     WHERE j.church_id = v_order.church_id
       AND j.source_event_id = v_payment_event.id
       AND j.source_type = 'event_ticket_payment'
     FOR SHARE;
    IF NOT FOUND OR v_payment_journal.status IS DISTINCT FROM 'posted' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status','waiting_for_payment_journal_posting',
            'payment_journal_id',v_payment_journal.id
        );
    END IF;

    SELECT s.* INTO v_snapshot
      FROM public.accounting_event_ticket_accounting_snapshots s
     WHERE s.church_id = v_order.church_id AND s.transaction_id = p_transaction_id
     FOR SHARE;
    IF NOT FOUND THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_payment_event.id,
            'The immutable ticket accounting snapshot is missing; revenue recognition is blocked.',
            'Event-ticket revenue recognition has no payment-time accounting snapshot.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'event_id',v_order.event_id)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review');
    END IF;

    INSERT INTO public.accounting_source_events (
        church_id, source_type, source_transaction_id, event_type,
        source_event_at, status, source_reference, source_amount, source_currency,
        functional_currency, exchange_rate, functional_amount
    ) VALUES (
        v_order.church_id, 'pesapal_transaction', p_transaction_id,
        'ticket_revenue_recognized', v_confirmation.confirmed_at,
        'requires_review', v_tx.merchant_reference, v_snapshot.source_amount,
        v_snapshot.source_currency, v_snapshot.functional_currency,
        v_snapshot.exchange_rate, v_snapshot.functional_amount
    )
    ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

    SELECT e.id, e.status INTO v_revenue_event_id, v_revenue_event_status
      FROM public.accounting_source_events e
     WHERE e.church_id = v_order.church_id
       AND e.source_type = 'pesapal_transaction'
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = 'ticket_revenue_recognized'
     FOR UPDATE;

    IF v_revenue_event_status IN ('journal_created','journal_posted') THEN
        SELECT j.id INTO v_existing_journal_id
          FROM public.accounting_journals j
         WHERE j.church_id = v_order.church_id AND j.source_event_id = v_revenue_event_id;
        RETURN pg_catalog.jsonb_build_object(
            'status',v_revenue_event_status,
            'event_id',v_revenue_event_id,
            'journal_id',v_existing_journal_id,
            'idempotent_replay',TRUE
        );
    END IF;

    -- A source event may have been moved to requires_review after a journal was
    -- created (for example, a later provider reversal). Never create a second
    -- journal for the same recognition event, regardless of its current status.
    SELECT j.id INTO v_existing_journal_id
      FROM public.accounting_journals j
     WHERE j.church_id = v_order.church_id
       AND j.source_event_id = v_revenue_event_id;
    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', v_revenue_event_status,
            'event_id', v_revenue_event_id,
            'journal_id', v_existing_journal_id,
            'idempotent_replay', TRUE,
            'requires_review', v_revenue_event_status = 'requires_review'
        );
    END IF;

    SELECT s.functional_currency, s.timezone_name, s.setup_completed_at
      INTO v_settings
      FROM public.accounting_settings s
     WHERE s.church_id = v_order.church_id
     FOR SHARE;
    IF NOT FOUND OR v_settings.setup_completed_at IS NULL
       OR v_settings.functional_currency IS DISTINCT FROM v_snapshot.functional_currency THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_revenue_event_id,
            'Accounting setup or functional currency no longer matches the immutable payment snapshot.',
            'Event-ticket revenue recognition is blocked by a functional-currency configuration change.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'snapshot_currency',v_snapshot.functional_currency)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review','event_id',v_revenue_event_id);
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = v_order.church_id AND a.id = v_snapshot.deferred_revenue_account_id
           AND a.account_type = 'liability' AND a.normal_balance = 'credit'
           AND a.currency_code = v_snapshot.functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = v_order.church_id AND a.id = v_snapshot.ticket_income_account_id
           AND a.account_type = 'income' AND a.normal_balance = 'credit'
           AND a.currency_code = v_snapshot.functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_funds f
         WHERE f.church_id = v_order.church_id AND f.id = v_snapshot.fund_id AND f.is_active IS TRUE
    ) OR (v_snapshot.department_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounting_departments d
         WHERE d.church_id = v_order.church_id AND d.id = v_snapshot.department_id AND d.is_active IS TRUE
    )) THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_revenue_event_id,
            'One or more snapshotted ticket revenue accounts or dimensions are no longer active and postable.',
            'Event-ticket revenue recognition mapping failed live account/fund/department validation.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'event_id',v_order.event_id)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review','event_id',v_revenue_event_id);
    END IF;

    v_functional_date := (v_confirmation.confirmed_at AT TIME ZONE v_settings.timezone_name)::DATE;
    SELECT pg_catalog.count(*)::INTEGER INTO v_period_count
      FROM public.accounting_periods p
     WHERE p.church_id = v_order.church_id AND p.status = 'open'
       AND p.start_date <= v_functional_date AND p.end_date >= v_functional_date;
    IF v_period_count <> 1 THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_revenue_event_id,
            'The event-delivery confirmation date does not belong to exactly one open accounting period.',
            'Event-ticket revenue recognition requires an open accounting period for the confirmed delivery date.',
            pg_catalog.jsonb_build_object('confirmed_date',v_functional_date,'matching_open_periods',v_period_count)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review','event_id',v_revenue_event_id);
    END IF;

    UPDATE public.accounting_source_events
       SET error_message = NULL, processed_at = NULL
     WHERE church_id = v_order.church_id AND id = v_revenue_event_id;

    v_journal_result := public.accounting_event_ticket_create_journal(
        v_order.church_id,
        v_revenue_event_id,
        v_functional_date,
        v_snapshot.functional_currency,
        v_snapshot.functional_amount,
        'event_ticket_revenue',
        v_snapshot.deferred_revenue_account_id,
        v_snapshot.ticket_income_account_id,
        v_snapshot.fund_id,
        v_snapshot.department_id,
        'Recognize event ticket revenue after confirmed delivery (' || v_tx.merchant_reference || ')',
        'Release deferred ticket revenue for ' || v_tx.merchant_reference,
        'Event ticket income recognized for ' || v_tx.merchant_reference
    );

    RETURN v_journal_result || pg_catalog.jsonb_build_object(
        'event_id',v_revenue_event_id,
        'transaction_id',p_transaction_id
    );
END;
$function$
;

ALTER FUNCTION public.accounting_event_ticket_try_recognize_order(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_try_recognize_order(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_process_event_ticket_transaction(p_transaction_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=true
CREATE OR REPLACE FUNCTION public.accounting_process_event_ticket_transaction(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(auth.role(), pg_catalog.current_setting('request.jwt.claim.role', TRUE), '');
    v_tx RECORD;
    v_order RECORD;
    v_event_type TEXT;
    v_source_event_id UUID;
    v_receipt_source_event_id UUID;
    v_source_event_status TEXT;
    v_event_at TIMESTAMPTZ;
    v_functional_currency TEXT;
    v_timezone TEXT;
    v_threshold NUMERIC(20,4);
    v_rate NUMERIC(20,10);
    v_rate_id UUID;
    v_functional_amount NUMERIC(20,4);
    v_scale SMALLINT;
    v_source_scale SMALLINT;
    v_transaction_date DATE;
    v_mapping RECORD;
    v_snapshot RECORD;
    v_snapshot_exists BOOLEAN := FALSE;
    v_journal_id UUID;
    v_journal_type TEXT;
    v_journal_result JSONB;
    v_setup_completed_at TIMESTAMPTZ;
    v_revenue_journal RECORD;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server payment integration may capture event-ticket accounting events.' USING ERRCODE = '42501';
    END IF;
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           t.pesapal_completed_at, t.pesapal_reversed_at
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The Pesapal transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_tx.payment_method,'')) IS DISTINCT FROM 'pesapal'
       OR v_tx.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'This is not a valid BelieversMeet Pesapal event-ticket transaction.' USING ERRCODE = '23514';
    END IF;

    IF v_tx.status NOT IN ('COMPLETED','REVERSED') THEN
        RAISE EXCEPTION 'Only verified COMPLETED or REVERSED ticket payments can be captured.' USING ERRCODE = '55000';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_tx.church_id::TEXT, 0));

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
           o.amount, o.currency_code, o.currency_minor_unit_exponent,
           o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND
       OR v_order.church_id IS DISTINCT FROM v_tx.church_id
       OR v_order.buyer_user_id IS DISTINCT FROM v_tx.user_id
       OR v_order.merchant_reference IS DISTINCT FROM v_tx.merchant_reference
       OR v_order.amount IS DISTINCT FROM v_tx.amount
       OR v_order.currency_code IS DISTINCT FROM v_tx.currency THEN
        RAISE EXCEPTION 'The Pesapal transaction does not match its event-ticket order.' USING ERRCODE = '23514';
    END IF;

    -- Use the immutable order-time exponent, not today's catalogue value.
    v_source_scale := v_order.currency_minor_unit_exponent;
    IF v_source_scale IS NULL OR v_source_scale < 0 OR v_source_scale > 4
       OR v_tx.amount IS NULL OR v_tx.amount <= 0
       OR v_tx.amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR v_tx.amount <> pg_catalog.round(v_tx.amount, v_source_scale) THEN
        RAISE EXCEPTION 'The ticket transaction amount does not match its order-time ISO currency precision.'
            USING ERRCODE = '23514';
    END IF;

    v_event_type := CASE v_tx.status
        WHEN 'COMPLETED' THEN 'ticket_payment_completed'
        ELSE 'ticket_payment_reversed'
    END;
    v_event_at := CASE v_event_type
        WHEN 'ticket_payment_completed' THEN v_tx.pesapal_completed_at
        ELSE v_tx.pesapal_reversed_at
    END;

    INSERT INTO public.accounting_source_events (
        church_id, source_type, source_transaction_id, event_type,
        source_event_at, status, source_reference, source_amount, source_currency,
        source_currency_minor_unit_exponent
    ) VALUES (
        v_tx.church_id, 'pesapal_transaction', p_transaction_id, v_event_type,
        v_event_at, 'requires_review', v_tx.merchant_reference,
        v_tx.amount, v_tx.currency, v_source_scale
    )
    ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

    SELECT e.id, e.status, e.source_event_at
      INTO v_source_event_id, v_source_event_status, v_event_at
      FROM public.accounting_source_events e
     WHERE e.church_id = v_tx.church_id
       AND e.source_type = 'pesapal_transaction'
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = v_event_type
     FOR UPDATE;

    IF v_tx.status = 'REVERSED' THEN
        SELECT e.id, j.id, j.status
          INTO v_receipt_source_event_id, v_journal_id, v_journal_type
          FROM public.accounting_source_events e
          JOIN public.accounting_journals j
            ON j.church_id = e.church_id AND j.source_event_id = e.id
         WHERE e.church_id = v_tx.church_id
           AND e.source_type = 'pesapal_transaction'
           AND e.source_transaction_id = p_transaction_id
           AND e.event_type = 'ticket_payment_completed'
           AND j.source_type = 'event_ticket_payment'
         FOR UPDATE OF e, j;

        IF v_journal_id IS NULL THEN
            IF v_tx.pesapal_completed_at IS NOT NULL THEN
                INSERT INTO public.accounting_source_events (
                    church_id, source_type, source_transaction_id, event_type,
                    source_event_at, status, source_reference, source_amount,
                    source_currency, source_currency_minor_unit_exponent,
                    error_message, processed_at
                ) VALUES (
                    v_tx.church_id, 'pesapal_transaction', p_transaction_id,
                    'ticket_payment_completed', v_tx.pesapal_completed_at,
                    'requires_review', v_tx.merchant_reference, v_tx.amount,
                    v_tx.currency, v_source_scale,
                    'Payment completion preceded reversal, but no deferred-revenue receipt journal was captured.',
                    pg_catalog.clock_timestamp()
                )
                ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

                SELECT e.id INTO v_receipt_source_event_id
                  FROM public.accounting_source_events e
                 WHERE e.church_id = v_tx.church_id
                   AND e.source_type = 'pesapal_transaction'
                   AND e.source_transaction_id = p_transaction_id
                   AND e.event_type = 'ticket_payment_completed'
                 FOR UPDATE;

                IF v_receipt_source_event_id IS NOT NULL THEN
                    PERFORM public.accounting_mark_source_event_review(
                        v_tx.church_id, v_receipt_source_event_id,
                        'The payment completed before reversal, but its receipt journal is missing. Reconcile the payment and settlement before closing the completion event.',
                        'Completed event-ticket payment has no matching deferred-revenue receipt journal.',
                        pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'merchant_reference',v_tx.merchant_reference)
                    );
                END IF;
            END IF;

            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'A provider-verified ticket payment reversal has no captured receipt journal. Manual payment and settlement reconciliation is required.',
                'Event-ticket Pesapal reversal arrived without a matching receipt journal.',
                pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'merchant_reference',v_tx.merchant_reference)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review','automatic_reversal',FALSE);
        END IF;

        IF v_journal_type IN ('draft','submitted','approved') THEN
            UPDATE public.accounting_journals
               SET status = 'voided',
                   voided_by = NULL,
                   voided_at = pg_catalog.clock_timestamp(),
                   void_reason = 'Provider-verified Pesapal reversal before ledger posting; manual settlement/refund reconciliation remains required.'
             WHERE church_id = v_tx.church_id AND id = v_journal_id;
        END IF;

        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'The ticket payment was reversed by Pesapal. Reconcile provider settlement/refund records; posted receipt or revenue journals must be reversed through the approved accounting workflow.',
            'Provider-verified event-ticket payment reversal requires settlement/refund reconciliation.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'receipt_journal_id',v_journal_id,'receipt_journal_status',v_journal_type,'receipt_source_event_id',v_receipt_source_event_id)
        );

        UPDATE public.accounting_source_events
           SET status = 'requires_review',
               error_message = 'Payment reversal requires manual settlement/refund review.',
               processed_at = pg_catalog.clock_timestamp()
         WHERE church_id = v_tx.church_id
           AND source_type = 'pesapal_transaction'
           AND source_transaction_id = p_transaction_id
           AND event_type = 'ticket_payment_completed';

        -- A reversal must also stop any not-yet-posted revenue-recognition
        -- journal. Merely flagging its source event is insufficient because the
        -- standard journal-posting RPC does not use source-event review state as
        -- a posting gate. Void only draft/submitted/approved recognition journals;
        -- a posted journal is immutable and requires the normal approved reversal.
        FOR v_revenue_journal IN
            SELECT e.id AS source_event_id, j.id AS journal_id, j.status AS journal_status
              FROM public.accounting_source_events e
              JOIN public.accounting_journals j
                ON j.church_id = e.church_id
               AND j.source_event_id = e.id
             WHERE e.church_id = v_tx.church_id
               AND e.source_type = 'pesapal_transaction'
               AND e.source_transaction_id = p_transaction_id
               AND e.event_type = 'ticket_revenue_recognized'
             FOR UPDATE OF e, j
        LOOP
            IF v_revenue_journal.journal_status IN ('draft','submitted','approved') THEN
                UPDATE public.accounting_journals
                   SET status = 'voided',
                       voided_by = NULL,
                       voided_at = pg_catalog.clock_timestamp(),
                       void_reason = 'Provider-verified ticket payment reversal before revenue-recognition journal posting; manual settlement/refund reconciliation remains required.'
                 WHERE church_id = v_tx.church_id
                   AND id = v_revenue_journal.journal_id;

                INSERT INTO public.accounting_audit_log (
                    church_id, actor_user_id, action, entity_type, entity_id,
                    description, metadata
                ) VALUES (
                    v_tx.church_id, NULL, 'journal_voided', 'journal', v_revenue_journal.journal_id,
                    'Unposted event-ticket revenue-recognition journal voided after provider-verified payment reversal.',
                    pg_catalog.jsonb_build_object(
                        'transaction_id', p_transaction_id,
                        'merchant_reference', v_tx.merchant_reference,
                        'source_event_id', v_revenue_journal.source_event_id,
                        'receipt_journal_id', v_journal_id
                    )
                );
            END IF;

            UPDATE public.accounting_source_events
               SET status = 'requires_review',
                   error_message = CASE
                       WHEN v_revenue_journal.journal_status = 'posted'
                           THEN 'Payment reversal occurred after ticket revenue was posted; an approved reversing journal and settlement/refund review are required.'
                       ELSE 'Payment reversal voided the unposted ticket revenue-recognition journal; settlement/refund review is required.'
                   END,
                   processed_at = pg_catalog.clock_timestamp()
             WHERE church_id = v_tx.church_id
               AND id = v_revenue_journal.source_event_id;
        END LOOP;

        RETURN pg_catalog.jsonb_build_object(
            'event_id',v_source_event_id,
            'journal_id',v_journal_id,
            'status','requires_review',
            'automatic_reversal',FALSE
        );
    END IF;

    IF v_event_at IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'No first-verified Pesapal completion timestamp exists. Manual accounting-date review is required.',
            'Event-ticket payment has no reliable provider completion timestamp.',
            pg_catalog.jsonb_build_object('merchant_reference',v_tx.merchant_reference)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    IF v_source_event_status IN ('journal_created','journal_posted') THEN
        SELECT j.id INTO v_journal_id
          FROM public.accounting_journals j
         WHERE j.church_id = v_tx.church_id AND j.source_event_id = v_source_event_id;
        RETURN pg_catalog.jsonb_build_object(
            'event_id',v_source_event_id,
            'journal_id',v_journal_id,
            'status',v_source_event_status,
            'idempotent_replay',TRUE
        );
    END IF;

    SELECT s.functional_currency, s.timezone_name, s.journal_approval_threshold, s.setup_completed_at
      INTO v_functional_currency, v_timezone, v_threshold, v_setup_completed_at
      FROM public.accounting_settings s
     WHERE s.church_id = v_tx.church_id
     FOR SHARE;
    IF NOT FOUND OR v_setup_completed_at IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'Church accounting setup has not been completed.',
            'Verified event-ticket payment requires initialized church accounting.',
            pg_catalog.jsonb_build_object('merchant_reference',v_tx.merchant_reference)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    IF v_functional_currency NOT IN ('UGX','USD')
       OR v_source_scale IS NULL OR v_source_scale < 0 OR v_source_scale > 4
       OR v_tx.amount IS NULL OR v_tx.amount <= 0
       OR v_tx.amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR v_tx.amount <> pg_catalog.round(v_tx.amount, v_source_scale) THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'Ticket payment functional currency or source amount precision is outside the supported accounting scope.',
            'Event-ticket payment failed source currency/amount precision validation.',
            pg_catalog.jsonb_build_object('source_currency',v_tx.currency,'source_amount',v_tx.amount,'functional_currency',v_functional_currency)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    v_transaction_date := (v_event_at AT TIME ZONE v_timezone)::DATE;
    v_scale := public.accounting_currency_minor_unit(v_functional_currency);
    IF v_scale IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'Functional-currency precision metadata is missing.',
            'Event-ticket payment cannot resolve functional-currency precision.',
            pg_catalog.jsonb_build_object('functional_currency',v_functional_currency)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    SELECT s.* INTO v_snapshot
      FROM public.accounting_event_ticket_accounting_snapshots s
     WHERE s.transaction_id = p_transaction_id
     FOR UPDATE;
    v_snapshot_exists := FOUND;

    IF NOT v_snapshot_exists THEN
        SELECT m.* INTO v_mapping
          FROM public.accounting_event_ticket_mappings m
         WHERE m.church_id = v_tx.church_id AND m.is_active IS TRUE
         FOR SHARE;
        IF NOT FOUND THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'No active event-ticket accounting mapping is configured for this church.',
                'Verified event-ticket payment has no active deferred-revenue mapping.',
                pg_catalog.jsonb_build_object('church_id',v_tx.church_id)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
        END IF;

        IF v_tx.currency = v_functional_currency THEN
            v_rate := 1;
            v_rate_id := NULL;
        ELSE
            SELECT r.rate_id, r.rate_value INTO v_rate_id, v_rate
              FROM public.accounting_select_approved_exchange_rate(
                  v_tx.church_id, v_tx.currency, v_functional_currency, v_transaction_date, 'spot'
              ) r;
            IF NOT FOUND OR v_rate IS NULL OR v_rate <= 0
               OR v_rate::TEXT IN ('NaN','Infinity','-Infinity') THEN
                PERFORM public.accounting_mark_source_event_review(
                    v_tx.church_id, v_source_event_id,
                    'No approved effective spot rate exists for the ticket payment currency on its verified payment date.',
                    'Event-ticket payment requires an approved transaction-date spot rate.',
                    pg_catalog.jsonb_build_object('source_currency',v_tx.currency,'functional_currency',v_functional_currency,'transaction_date',v_transaction_date)
                );
                RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
            END IF;
        END IF;

        v_functional_amount := pg_catalog.round(v_tx.amount * v_rate, v_scale);
        IF v_functional_amount <= 0 OR v_functional_amount::TEXT IN ('NaN','Infinity','-Infinity') THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'Converted ticket payment amount is invalid or rounds to zero.',
                'Event-ticket payment produced an invalid functional-currency amount.',
                pg_catalog.jsonb_build_object('source_amount',v_tx.amount,'exchange_rate',v_rate)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
        END IF;

        IF NOT EXISTS (
            SELECT 1 FROM public.accounting_accounts a
             WHERE a.church_id = v_tx.church_id AND a.id = v_mapping.clearing_account_id
               AND a.account_type='asset' AND a.normal_balance='debit'
               AND a.currency_code=v_functional_currency AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
        ) OR NOT EXISTS (
            SELECT 1 FROM public.accounting_accounts a
             WHERE a.church_id = v_tx.church_id AND a.id = v_mapping.deferred_revenue_account_id
               AND a.account_type='liability' AND a.normal_balance='credit'
               AND a.currency_code=v_functional_currency AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
        ) OR NOT EXISTS (
            SELECT 1 FROM public.accounting_accounts a
             WHERE a.church_id = v_tx.church_id AND a.id = v_mapping.ticket_income_account_id
               AND a.account_type='income' AND a.normal_balance='credit'
               AND a.currency_code=v_functional_currency AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
        ) OR NOT EXISTS (
            SELECT 1 FROM public.accounting_funds f
             WHERE f.church_id = v_tx.church_id AND f.id = v_mapping.fund_id AND f.is_active IS TRUE
        ) OR (v_mapping.department_id IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM public.accounting_departments d
             WHERE d.church_id = v_tx.church_id AND d.id = v_mapping.department_id AND d.is_active IS TRUE
        )) THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'The ticket accounting mapping contains an inactive, non-postable or unsuitable account/fund/department.',
                'Event-ticket deferred-revenue mapping failed live ledger validation.',
                pg_catalog.jsonb_build_object('mapping_id',v_mapping.id,'mapping_version',v_mapping.mapping_version)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
        END IF;

        INSERT INTO public.accounting_event_ticket_accounting_snapshots (
            transaction_id, church_id, order_id, payment_source_event_id,
            mapping_id, mapping_version, clearing_account_id,
            deferred_revenue_account_id, ticket_income_account_id,
            fund_id, department_id, source_amount, source_currency,
            source_currency_minor_unit_exponent,
            functional_currency, exchange_rate, exchange_rate_id, functional_amount
        ) VALUES (
            p_transaction_id, v_tx.church_id, v_order.id, v_source_event_id,
            v_mapping.id, v_mapping.mapping_version, v_mapping.clearing_account_id,
            v_mapping.deferred_revenue_account_id, v_mapping.ticket_income_account_id,
            v_mapping.fund_id, v_mapping.department_id, v_tx.amount, v_tx.currency,
            v_source_scale, v_functional_currency, v_rate, v_rate_id, v_functional_amount
        )
        ON CONFLICT (transaction_id) DO NOTHING;

        SELECT s.* INTO v_snapshot
          FROM public.accounting_event_ticket_accounting_snapshots s
         WHERE s.transaction_id = p_transaction_id
         FOR UPDATE;
    END IF;

    IF v_snapshot.church_id IS DISTINCT FROM v_tx.church_id
       OR v_snapshot.order_id IS DISTINCT FROM v_order.id
       OR v_snapshot.payment_source_event_id IS DISTINCT FROM v_source_event_id
       OR v_snapshot.source_amount IS DISTINCT FROM v_tx.amount
       OR v_snapshot.source_currency IS DISTINCT FROM v_tx.currency
       OR (v_snapshot.source_currency_minor_unit_exponent IS NOT NULL
           AND v_snapshot.source_currency_minor_unit_exponent IS DISTINCT FROM v_source_scale)
       OR (v_snapshot.source_currency_minor_unit_exponent IS NULL
           AND v_tx.currency NOT IN ('UGX','USD'))
       OR v_snapshot.functional_currency IS DISTINCT FROM v_functional_currency THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'The immutable ticket accounting snapshot does not match the verified payment transaction.',
            'Event-ticket payment snapshot integrity validation failed.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    UPDATE public.accounting_source_events
       SET functional_currency = v_snapshot.functional_currency,
           exchange_rate = v_snapshot.exchange_rate,
           functional_amount = v_snapshot.functional_amount,
           error_message = NULL
     WHERE church_id = v_tx.church_id AND id = v_source_event_id;

    SELECT j.id, j.source_type INTO v_journal_id, v_journal_type
      FROM public.accounting_journals j
     WHERE j.church_id = v_tx.church_id AND j.source_event_id = v_source_event_id;
    IF FOUND THEN
        IF v_journal_type IS DISTINCT FROM 'event_ticket_payment' THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'An accounting journal exists for this source event but has an unexpected journal source type.',
                'Event-ticket payment source event is linked to an unexpected journal type.',
                pg_catalog.jsonb_build_object('journal_id',v_journal_id,'journal_source_type',v_journal_type)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'journal_id',v_journal_id,'status','requires_review');
        END IF;
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'journal_id',v_journal_id,'status','journal_created','idempotent_replay',TRUE);
    END IF;

    v_journal_result := public.accounting_event_ticket_create_journal(
        v_tx.church_id,
        v_source_event_id,
        v_transaction_date,
        v_snapshot.functional_currency,
        v_snapshot.functional_amount,
        'event_ticket_payment',
        v_snapshot.clearing_account_id,
        v_snapshot.deferred_revenue_account_id,
        v_snapshot.fund_id,
        v_snapshot.department_id,
        'Deferred event ticket receipt (' || v_tx.merchant_reference || ')',
        'Pesapal clearing for event ticket ' || v_tx.merchant_reference,
        'Deferred ticket revenue for ' || v_tx.merchant_reference
    );

    RETURN v_journal_result || pg_catalog.jsonb_build_object(
        'event_id',v_source_event_id,
        'transaction_id',p_transaction_id,
        'accounting_treatment','deferred_ticket_revenue'
    );
END;
$function$
;

ALTER FUNCTION public.accounting_process_event_ticket_transaction(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_process_event_ticket_transaction(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_process_event_ticket_transaction(uuid) TO service_role;

-- accounting_set_event_ticket_mapping(p_church_id uuid, p_clearing_account_id uuid, p_deferred_revenue_account_id uuid, p_ticket_income_account_id uuid, p_fund_id uuid, p_department_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_set_event_ticket_mapping(p_church_id uuid, p_clearing_account_id uuid, p_deferred_revenue_account_id uuid, p_ticket_income_account_id uuid, p_fund_id uuid, p_department_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_functional_currency TEXT;
    v_mapping_id UUID;
    v_version INTEGER;
    v_action TEXT;
    v_old_snapshot JSONB;
    v_new_snapshot JSONB;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required to configure event-ticket accounting.' USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(p_church_id, 'accounting.journals.create');

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id AND s.setup_completed_at IS NOT NULL
     FOR SHARE;
    IF NOT FOUND OR v_functional_currency NOT IN ('UGX','USD') THEN
        RAISE EXCEPTION 'Completed UGX/USD church accounting setup is required before configuring ticket mappings.' USING ERRCODE = '55000';
    END IF;

    IF p_clearing_account_id IS NULL OR p_deferred_revenue_account_id IS NULL
       OR p_ticket_income_account_id IS NULL OR p_fund_id IS NULL
       OR p_clearing_account_id = p_deferred_revenue_account_id
       OR p_clearing_account_id = p_ticket_income_account_id
       OR p_deferred_revenue_account_id = p_ticket_income_account_id THEN
        RAISE EXCEPTION 'Three distinct ledger accounts and a fund are required.' USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = p_church_id AND a.id = p_clearing_account_id
           AND a.account_type = 'asset' AND a.normal_balance = 'debit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) THEN
        RAISE EXCEPTION 'Pesapal clearing must be an active, direct-posting functional-currency debit asset account.' USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = p_church_id AND a.id = p_deferred_revenue_account_id
           AND a.account_type = 'liability' AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) THEN
        RAISE EXCEPTION 'Deferred ticket revenue must be an active, direct-posting functional-currency credit liability account.' USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = p_church_id AND a.id = p_ticket_income_account_id
           AND a.account_type = 'income' AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) THEN
        RAISE EXCEPTION 'Event ticket income must be an active, direct-posting functional-currency credit income account.' USING ERRCODE = '23514';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_funds f
         WHERE f.church_id = p_church_id AND f.id = p_fund_id AND f.is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'The selected accounting fund must be active and belong to this church.' USING ERRCODE = '23514';
    END IF;

    IF p_department_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounting_departments d
         WHERE d.church_id = p_church_id AND d.id = p_department_id AND d.is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'The selected department must be active and belong to this church.' USING ERRCODE = '23514';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::TEXT, 0));

    SELECT m.id, m.mapping_version,
           pg_catalog.jsonb_build_object(
               'clearing_account_id', m.clearing_account_id,
               'deferred_revenue_account_id', m.deferred_revenue_account_id,
               'ticket_income_account_id', m.ticket_income_account_id,
               'fund_id', m.fund_id,
               'department_id', m.department_id,
               'is_active', m.is_active,
               'mapping_version', m.mapping_version
           )
      INTO v_mapping_id, v_version, v_old_snapshot
      FROM public.accounting_event_ticket_mappings m
     WHERE m.church_id = p_church_id
     FOR UPDATE;

    IF NOT FOUND THEN
        INSERT INTO public.accounting_event_ticket_mappings (
            church_id, clearing_account_id, deferred_revenue_account_id,
            ticket_income_account_id, fund_id, department_id,
            is_active, created_by, updated_by
        ) VALUES (
            p_church_id, p_clearing_account_id, p_deferred_revenue_account_id,
            p_ticket_income_account_id, p_fund_id, p_department_id,
            TRUE, v_actor, v_actor
        ) RETURNING id, mapping_version INTO v_mapping_id, v_version;
        v_action := 'created';
    ELSE
        UPDATE public.accounting_event_ticket_mappings
           SET clearing_account_id = p_clearing_account_id,
               deferred_revenue_account_id = p_deferred_revenue_account_id,
               ticket_income_account_id = p_ticket_income_account_id,
               fund_id = p_fund_id,
               department_id = p_department_id,
               is_active = TRUE,
               mapping_version = mapping_version + 1,
               updated_by = v_actor,
               updated_at = pg_catalog.clock_timestamp()
         WHERE id = v_mapping_id
         RETURNING mapping_version INTO v_version;
        v_action := 'updated';
    END IF;

    SELECT pg_catalog.jsonb_build_object(
        'clearing_account_id', m.clearing_account_id,
        'deferred_revenue_account_id', m.deferred_revenue_account_id,
        'ticket_income_account_id', m.ticket_income_account_id,
        'fund_id', m.fund_id,
        'department_id', m.department_id,
        'is_active', m.is_active,
        'mapping_version', m.mapping_version,
        'functional_currency', v_functional_currency
    ) INTO v_new_snapshot
      FROM public.accounting_event_ticket_mappings m
     WHERE m.id = v_mapping_id;

    INSERT INTO public.accounting_event_ticket_mapping_audit (
        church_id, mapping_id, actor_user_id, action, old_snapshot, new_snapshot
    ) VALUES (
        p_church_id, v_mapping_id, v_actor, v_action, v_old_snapshot, v_new_snapshot
    );

    RETURN pg_catalog.jsonb_build_object(
        'mapping_id', v_mapping_id,
        'mapping_version', v_version,
        'action', v_action,
        'functional_currency', v_functional_currency
    );
END;
$function$
;

ALTER FUNCTION public.accounting_set_event_ticket_mapping(uuid, uuid, uuid, uuid, uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_set_event_ticket_mapping(uuid, uuid, uuid, uuid, uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_set_event_ticket_mapping(uuid, uuid, uuid, uuid, uuid, uuid) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15e-reporting-currency-function-reference.sql
-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_code text:=NULLIF(pg_catalog.upper(pg_catalog.btrim(p_reporting_currency)),'');
        v_old text;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.settings.manage');
    IF v_code IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounting_church_currencies cc
        JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
        WHERE cc.church_id=p_church_id AND cc.currency_code=v_code
          AND cc.is_enabled IS TRUE AND c.is_current IS TRUE
          AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Reporting currency must be enabled and platform-supported for this church.' USING ERRCODE='23514';
    END IF;
    SELECT s.reporting_currency INTO v_old
      FROM public.accounting_settings s WHERE s.church_id=p_church_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church accounting has not been initialized.' USING ERRCODE='55000'; END IF;
    IF v_old IS NOT DISTINCT FROM v_code THEN RETURN; END IF;

    UPDATE public.accounting_settings SET reporting_currency=v_code WHERE church_id=p_church_id;
    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'reporting_currency_updated','accounting_settings',NULL,
        'Reporting currency updated. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('old_reporting_currency',v_old,
          'new_reporting_currency',v_code,'reason',pg_catalog.btrim(p_reason))
    );
END;
$function$
;

ALTER FUNCTION public.accounting_update_reporting_currency(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_update_reporting_currency(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_update_reporting_currency(uuid, text, text) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15f-trial-balance-live-reference.sql
-- Live Staging multicurrency-aware trial balance RPC.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false

CREATE OR REPLACE FUNCTION public.accounting_trial_balance(p_church_id uuid, p_start_date date, p_end_date date, p_fund_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(row_kind text, account_id uuid, account_code text, account_name text, account_type text, normal_balance text, is_active boolean, functional_currency text, opening_debit numeric, opening_credit numeric, period_debits numeric, period_credits numeric, closing_debit numeric, closing_credit numeric, is_balanced boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_functional_currency TEXT;
BEGIN
    IF p_church_id IS NULL OR p_start_date IS NULL OR p_end_date IS NULL THEN
        RAISE EXCEPTION 'Church and reporting start/end dates are required.'
            USING ERRCODE = '22023';
    END IF;

    IF p_start_date > p_end_date THEN
        RAISE EXCEPTION 'Reporting start date cannot be after reporting end date.'
            USING ERRCODE = '22023';
    END IF;

    -- Reuse the existing church-scoped authorization check. This verifies the
    -- authenticated actor, active church membership, approved church status,
    -- and accounting.reports.read permission.
    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.reports.read'
    );

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id;

    IF NOT FOUND OR v_functional_currency IS NULL THEN
        RAISE EXCEPTION 'Initialized accounting settings and functional currency were not found.'
            USING ERRCODE = '55000';
    END IF;

    -- Validate the functional currency against the current, platform-supported
    -- ISO currency catalogue. Amounts below are already functional-currency
    -- snapshots; native and transaction currency amounts are never added here.
    PERFORM public.accounting_currency_minor_unit(v_functional_currency);

    IF p_fund_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
          FROM public.accounting_funds AS f
         WHERE f.church_id = p_church_id
           AND f.id = p_fund_id
    ) THEN
        RAISE EXCEPTION 'Selected fund does not belong to this church.'
            USING ERRCODE = '22023';
    END IF;

    -- Never combine functional amounts from different functional currencies.
    -- If the church has historical posted ledger entries in another functional
    -- currency, stop and require a formally designed conversion/restatement path.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals AS j
         WHERE j.church_id = p_church_id
           AND j.status IN ('posted', 'reversed')
           AND j.journal_date <= p_end_date
           AND j.functional_currency IS DISTINCT FROM v_functional_currency
    ) THEN
        RAISE EXCEPTION 'Posted journal history contains a different functional currency. A Trial Balance cannot safely combine those amounts.'
            USING ERRCODE = '55000';
    END IF;

    RETURN QUERY
    WITH ledger_activity AS (
        SELECT
            jl.account_id,
            COALESCE(
                pg_catalog.sum(
                    CASE
                        WHEN j.journal_date < p_start_date
                        THEN jl.debit_amount - jl.credit_amount
                        ELSE 0::NUMERIC
                    END
                ),
                0::NUMERIC
            ) AS opening_net,
            COALESCE(
                pg_catalog.sum(
                    CASE
                        WHEN j.journal_date >= p_start_date
                         AND j.journal_date <= p_end_date
                        THEN jl.debit_amount
                        ELSE 0::NUMERIC
                    END
                ),
                0::NUMERIC
            ) AS period_debits,
            COALESCE(
                pg_catalog.sum(
                    CASE
                        WHEN j.journal_date >= p_start_date
                         AND j.journal_date <= p_end_date
                        THEN jl.credit_amount
                        ELSE 0::NUMERIC
                    END
                ),
                0::NUMERIC
            ) AS period_credits
        FROM public.accounting_journals AS j
        JOIN public.accounting_journal_lines AS jl
          ON jl.church_id = j.church_id
         AND jl.journal_id = j.id
        WHERE j.church_id = p_church_id
          AND j.status IN ('posted', 'reversed')
          AND j.journal_date <= p_end_date
          AND (p_fund_id IS NULL OR jl.fund_id = p_fund_id)
        GROUP BY jl.account_id
    ),
    account_balances AS (
        SELECT
            a.id AS account_id,
            a.account_code,
            a.account_name,
            a.account_type,
            a.normal_balance,
            a.is_active,
            v_functional_currency AS functional_currency,
            GREATEST(COALESCE(la.opening_net, 0::NUMERIC), 0::NUMERIC) AS opening_debit,
            GREATEST(-COALESCE(la.opening_net, 0::NUMERIC), 0::NUMERIC) AS opening_credit,
            COALESCE(la.period_debits, 0::NUMERIC) AS period_debits,
            COALESCE(la.period_credits, 0::NUMERIC) AS period_credits,
            GREATEST(
                COALESCE(la.opening_net, 0::NUMERIC)
                  + COALESCE(la.period_debits, 0::NUMERIC)
                  - COALESCE(la.period_credits, 0::NUMERIC),
                0::NUMERIC
            ) AS closing_debit,
            GREATEST(
                -(
                    COALESCE(la.opening_net, 0::NUMERIC)
                      + COALESCE(la.period_debits, 0::NUMERIC)
                      - COALESCE(la.period_credits, 0::NUMERIC)
                ),
                0::NUMERIC
            ) AS closing_credit
        FROM public.accounting_accounts AS a
        LEFT JOIN ledger_activity AS la
          ON la.account_id = a.id
        WHERE a.church_id = p_church_id
          AND (
              (a.is_active IS TRUE AND a.allow_direct_posting IS TRUE)
              OR la.account_id IS NOT NULL
          )
    ),
    totals AS (
        SELECT
            COALESCE(pg_catalog.sum(ab.opening_debit), 0::NUMERIC) AS opening_debit,
            COALESCE(pg_catalog.sum(ab.opening_credit), 0::NUMERIC) AS opening_credit,
            COALESCE(pg_catalog.sum(ab.period_debits), 0::NUMERIC) AS period_debits,
            COALESCE(pg_catalog.sum(ab.period_credits), 0::NUMERIC) AS period_credits,
            COALESCE(pg_catalog.sum(ab.closing_debit), 0::NUMERIC) AS closing_debit,
            COALESCE(pg_catalog.sum(ab.closing_credit), 0::NUMERIC) AS closing_credit
        FROM account_balances AS ab
    ),
    report_rows AS (
        SELECT
            0 AS sort_order,
            'account'::TEXT AS row_kind,
            ab.account_id,
            ab.account_code,
            ab.account_name,
            ab.account_type,
            ab.normal_balance,
            ab.is_active,
            ab.functional_currency,
            ab.opening_debit,
            ab.opening_credit,
            ab.period_debits,
            ab.period_credits,
            ab.closing_debit,
            ab.closing_credit,
            NULL::BOOLEAN AS is_balanced
        FROM account_balances AS ab

        UNION ALL

        SELECT
            1 AS sort_order,
            'total'::TEXT AS row_kind,
            NULL::UUID AS account_id,
            NULL::TEXT AS account_code,
            'TOTAL'::TEXT AS account_name,
            NULL::TEXT AS account_type,
            NULL::TEXT AS normal_balance,
            NULL::BOOLEAN AS is_active,
            v_functional_currency AS functional_currency,
            t.opening_debit,
            t.opening_credit,
            t.period_debits,
            t.period_credits,
            t.closing_debit,
            t.closing_credit,
            (
                t.opening_debit = t.opening_credit
                AND t.period_debits = t.period_credits
                AND t.closing_debit = t.closing_credit
            ) AS is_balanced
        FROM totals AS t
    )
    SELECT
        rr.row_kind,
        rr.account_id,
        rr.account_code,
        rr.account_name,
        rr.account_type,
        rr.normal_balance,
        rr.is_active,
        rr.functional_currency,
        rr.opening_debit,
        rr.opening_credit,
        rr.period_debits,
        rr.period_credits,
        rr.closing_debit,
        rr.closing_credit,
        rr.is_balanced
    FROM report_rows AS rr
    ORDER BY rr.sort_order, rr.account_code NULLS LAST;
END;
$function$
;

ALTER FUNCTION public.accounting_trial_balance(uuid, date, date, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_trial_balance(uuid, date, date, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_trial_balance(uuid, date, date, uuid) TO authenticated;

COMMIT;
