-- FORENSIC LIVE-STAGING EVENT-TICKET LIFECYCLE SNAPSHOT — NOT A MIGRATION.
-- Captured from BelieversMeet-Staging on 2026-12-06.
-- Do not apply this file directly to Staging or Production.
-- Definitions below depend on existing events, transactions, event_registrations,
-- event_attendees, accounting_source_events, accounting periods/journals/receipts,
-- currency catalogue, church currency enablement and other accounting objects.
--
-- These definitions are retained for provenance and comparison. They are NOT
-- guaranteed to be independently replayable without the complete dependency chain.
--
-- Function ACLs and execute flags are recorded in comments before each function.
-- The primary event-ticket checkout function is also in the tracked migration:
-- supabase/migrations/20261130231700_event_ticket_checkout_rpc_returns_title.sql
--
-- Live table definition and table RLS details are separately recorded in:
-- docs/recovery/20261206_event_ticket_orders_live_schema_snapshot.sql

-- accounting_event_ticket_create_journal(uuid,uuid,date,text,numeric,text,uuid,uuid,uuid,uuid,text,text,text)
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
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

-- accounting_event_ticket_receipt_posted_trigger()
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
CREATE OR REPLACE FUNCTION public.accounting_event_ticket_receipt_posted_trigger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_transaction_id UUID;
BEGIN
    IF NEW.status = 'posted'
       AND OLD.status IS DISTINCT FROM NEW.status
       AND NEW.source_type = 'event_ticket_payment'
       AND NEW.source_event_id IS NOT NULL THEN
        SELECT e.source_transaction_id INTO v_transaction_id
          FROM public.accounting_source_events e
         WHERE e.church_id = NEW.church_id AND e.id = NEW.source_event_id
           AND e.event_type = 'ticket_payment_completed';
        IF v_transaction_id IS NOT NULL THEN
            BEGIN
                PERFORM public.accounting_event_ticket_try_recognize_order(v_transaction_id);
            EXCEPTION WHEN OTHERS THEN
                RAISE WARNING 'Event-ticket revenue recognition retry failed for transaction %: %',
                    v_transaction_id, SQLERRM;
            END;
        END IF;
    END IF;
    RETURN NEW;
END;
$function$

-- accounting_event_ticket_snapshot_currency_precision_guard()
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
CREATE OR REPLACE FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_order RECORD;
BEGIN
    SELECT o.church_id, o.transaction_id, o.amount, o.currency_code,
           o.currency_minor_unit_exponent
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.id = NEW.order_id
       AND o.church_id = NEW.church_id
     FOR SHARE;

    IF NOT FOUND OR v_order.transaction_id IS DISTINCT FROM NEW.transaction_id THEN
        RAISE EXCEPTION 'The ticket accounting snapshot must reference the matching immutable ticket order and transaction.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_amount IS DISTINCT FROM v_order.amount
       OR NEW.source_currency IS DISTINCT FROM v_order.currency_code THEN
        RAISE EXCEPTION 'The ticket accounting snapshot source amount and currency must match the immutable ticket order.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_currency_minor_unit_exponent IS NULL THEN
        NEW.source_currency_minor_unit_exponent := v_order.currency_minor_unit_exponent;
    ELSIF NEW.source_currency_minor_unit_exponent IS DISTINCT FROM v_order.currency_minor_unit_exponent THEN
        RAISE EXCEPTION 'The ticket accounting snapshot precision must match the immutable ticket order.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_currency_minor_unit_exponent IS NULL
       OR NEW.source_currency_minor_unit_exponent < 0
       OR NEW.source_currency_minor_unit_exponent > 4
       OR NEW.source_amount <> pg_catalog.round(
            NEW.source_amount, NEW.source_currency_minor_unit_exponent
       ) THEN
        RAISE EXCEPTION 'The ticket accounting snapshot amount does not match its order-time ISO currency precision.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$

-- accounting_event_ticket_try_recognize_order(uuid)
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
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

-- event_ticket_attach_transaction(uuid,text,text,text,text)
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres,service_role=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
CREATE OR REPLACE FUNCTION public.event_ticket_attach_transaction(p_order_id uuid, p_payer_name text, p_payer_email text, p_payer_phone text, p_payer_country text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(
        auth.role(),
        pg_catalog.current_setting('request.jwt.claim.role', TRUE),
        ''
    );
    v_order RECORD;
    v_transaction_id UUID;
    v_name TEXT := pg_catalog.regexp_replace(pg_catalog.btrim(COALESCE(p_payer_name, '')), '[[:space:]]+', ' ', 'g');
    v_email TEXT := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_payer_email, '')));
    v_phone TEXT := pg_catalog.btrim(COALESCE(p_payer_phone, ''));
    v_country TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_payer_country, '')));
    v_digits TEXT;
    v_description TEXT;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server checkout integration may attach ticket payment transactions.'
            USING ERRCODE = '42501';
    END IF;

    IF p_order_id IS NULL THEN
        RAISE EXCEPTION 'A ticket order ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.merchant_reference, o.transaction_id, o.amount, o.currency_code,
           o.payment_status, e.title
      INTO v_order
      FROM public.event_ticket_orders o
      JOIN public.events e ON e.id = o.event_id
     WHERE o.id = p_order_id
     FOR UPDATE OF o;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event-ticket order was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_order.transaction_id IS NOT NULL THEN
        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', v_order.transaction_id,
            'merchant_reference', v_order.merchant_reference,
            'amount', v_order.amount,
            'currency', v_order.currency_code,
            'existing_transaction', TRUE
        );
    END IF;

    IF v_order.payment_status IS DISTINCT FROM 'PENDING' THEN
        RAISE EXCEPTION 'Only a pending ticket order without a transaction can be attached.'
            USING ERRCODE = '55000';
    END IF;

    IF pg_catalog.length(v_name) NOT BETWEEN 2 AND 100 THEN
        RAISE EXCEPTION 'Enter a payer name between 2 and 100 characters.' USING ERRCODE = '22023';
    END IF;
    IF pg_catalog.length(v_email) > 254
       OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' THEN
        RAISE EXCEPTION 'Enter a valid payer email address.' USING ERRCODE = '22023';
    END IF;
    IF pg_catalog.length(v_phone) > 20
       OR v_phone !~ '^[+0-9[:space:]().-]+$' THEN
        RAISE EXCEPTION 'Enter a valid payer phone number.' USING ERRCODE = '22023';
    END IF;
    v_digits := pg_catalog.regexp_replace(v_phone, '[^0-9]', '', 'g');
    IF pg_catalog.length(v_digits) NOT BETWEEN 7 AND 15 THEN
        RAISE EXCEPTION 'Payer phone number must contain between 7 and 15 digits.' USING ERRCODE = '22023';
    END IF;
    IF v_country NOT IN (
        'UG', 'US', 'GB', 'CA', 'AU', 'DE', 'FR', 'NL', 'IE',
        'ZA', 'KE', 'TZ', 'RW', 'NG', 'GH'
    ) THEN
        RAISE EXCEPTION 'Choose a supported payer country.' USING ERRCODE = '22023';
    END IF;
    IF v_order.amount > 1000000000 THEN
        RAISE EXCEPTION 'The event ticket amount exceeds the currently supported Pesapal checkout limit.'
            USING ERRCODE = '22023';
    END IF;

    v_description := pg_catalog.left(
        'BelieversMeet Event Ticket - ' || COALESCE(v_order.title, 'Event'),
        100
    );

    INSERT INTO public.transactions (
        user_id, church_id, merchant_reference, amount, currency,
        payment_type, payment_method, status, payer_name, payer_email,
        payer_phone, payer_country, description
    ) VALUES (
        v_order.buyer_user_id, v_order.church_id, v_order.merchant_reference,
        v_order.amount, v_order.currency_code, 'event_ticket', 'pesapal', 'PENDING',
        v_name, v_email, v_phone, v_country, v_description
    )
    RETURNING id INTO v_transaction_id;

    UPDATE public.event_ticket_orders o
       SET transaction_id = v_transaction_id
     WHERE o.id = v_order.id;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'transaction_id', v_transaction_id,
        'merchant_reference', v_order.merchant_reference,
        'amount', v_order.amount,
        'currency', v_order.currency_code,
        'existing_transaction', FALSE
    );
END;
$function$

-- event_ticket_create_order(uuid)
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres,authenticated=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: true
CREATE OR REPLACE FUNCTION public.event_ticket_create_order(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_buyer UUID := auth.uid();
    v_event RECORD;
    v_existing RECORD;
    v_order_id UUID;
    v_reference TEXT;
    v_now TIMESTAMPTZ := pg_catalog.clock_timestamp();
    v_event_deadline TIMESTAMPTZ;
    v_minor_unit SMALLINT;
BEGIN
    IF v_buyer IS NULL OR NOT public.is_current_user_active() THEN
        RAISE EXCEPTION 'An active, unblocked signed-in member is required to purchase an event ticket.'
            USING ERRCODE = '42501';
    END IF;

    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'An event is required.' USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_event_id::TEXT || ':' || v_buyer::TEXT, 0)
    );

    SELECT e.id, e.church_id, e.host_church_id, e.pricing_type,
           e.ticket_price, pg_catalog.upper(e.currency_code) AS currency_code,
           e.event_date, e.title
      INTO v_event
      FROM public.events e
     WHERE e.id = p_event_id
       AND public.can_view_event(e.id)
     FOR SHARE OF e;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'You are not authorised to purchase a ticket for this event.'
            USING ERRCODE = '42501';
    END IF;

    IF v_event.pricing_type IS DISTINCT FROM 'paid'
       OR v_event.ticket_price IS NULL
       OR v_event.ticket_price <= 0
       OR v_event.ticket_price > 1000000000 THEN
        RAISE EXCEPTION 'Ticket checkout is available only for positively priced paid events.'
            USING ERRCODE = '55000';
    END IF;

    IF v_event.event_date IS NULL THEN
        RAISE EXCEPTION 'This event has no valid event date; ticket checkout cannot proceed.'
            USING ERRCODE = '23514';
    END IF;

    IF v_event.church_id IS NULL THEN
        RAISE EXCEPTION 'This event does not have a configured revenue-recipient church.'
            USING ERRCODE = '23514';
    END IF;

    IF v_event.host_church_id IS NOT NULL
       AND v_event.host_church_id IS DISTINCT FROM v_event.church_id THEN
        RAISE EXCEPTION 'Ticket checkout is disabled because the event host and revenue-recipient church differ.'
            USING ERRCODE = '23514';
    END IF;

    IF v_event.currency_code IS NULL OR v_event.currency_code !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'The event ticket currency is missing or invalid.'
            USING ERRCODE = '22023';
    END IF;

    v_minor_unit := public.accounting_currency_minor_unit(v_event.currency_code);

    IF NOT EXISTS (
        SELECT 1
          FROM public.accounting_church_currencies cc
         WHERE cc.church_id = v_event.church_id
           AND cc.currency_code = v_event.currency_code
           AND cc.is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'The event currency is not enabled for the receiving church.'
            USING ERRCODE = '22023';
    END IF;

    IF v_minor_unit IS NULL OR v_minor_unit < 0 OR v_minor_unit > 4
       OR v_event.ticket_price <> pg_catalog.round(v_event.ticket_price, v_minor_unit) THEN
        RAISE EXCEPTION 'The event ticket price exceeds the ISO currency precision.'
            USING ERRCODE = '23514';
    END IF;

    v_event_deadline :=
        (((v_event.event_date AT TIME ZONE 'UTC')::DATE + 1)::TIMESTAMP AT TIME ZONE 'UTC');

    IF v_now >= v_event_deadline THEN
        RAISE EXCEPTION 'Ticket checkout is closed because this event has ended.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.churches c
        WHERE c.id = v_event.church_id
          AND pg_catalog.lower(COALESCE(c.status, '')) = 'approved'
          AND NULLIF(pg_catalog.btrim(c.pesapal_consumer_key), '') IS NOT NULL
          AND NULLIF(pg_catalog.btrim(c.pesapal_consumer_secret), '') IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'The event church is not approved or has not completed Pesapal setup.'
            USING ERRCODE = '55000';
    END IF;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.merchant_reference, o.transaction_id, o.amount, o.currency_code,
           o.currency_minor_unit_exponent,
           o.payment_status, o.ticket_status, o.expires_at,
           o.pesapal_redirect_url, o.pesapal_submitted_at
      INTO v_existing
      FROM public.event_ticket_orders o
     WHERE o.event_id = p_event_id
       AND o.buyer_user_id = v_buyer
       AND o.payment_status IN ('PENDING', 'COMPLETED')
     ORDER BY o.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF FOUND THEN
        IF v_existing.payment_status = 'PENDING'
           AND v_existing.transaction_id IS NULL THEN
            UPDATE public.event_ticket_orders o
               SET expires_at = v_now + INTERVAL '30 minutes'
             WHERE o.id = v_existing.id;

            SELECT o.expires_at INTO v_existing.expires_at
              FROM public.event_ticket_orders o WHERE o.id = v_existing.id;
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_existing.id,
            'merchant_reference', v_existing.merchant_reference,
            'church_id', v_existing.church_id,
            'event_id', v_existing.event_id,
            'event_title', v_event.title,
            'amount', v_existing.amount,
            'currency_code', v_existing.currency_code,
            'currency_minor_unit_exponent', v_existing.currency_minor_unit_exponent,
            'payment_status', v_existing.payment_status,
            'ticket_status', v_existing.ticket_status,
            'transaction_id', v_existing.transaction_id,
            'expires_at', v_existing.expires_at,
            'pesapal_redirect_url', v_existing.pesapal_redirect_url,
            'existing_order', TRUE,
            'already_issued', (v_existing.ticket_status = 'ISSUED')
        );
    END IF;

    v_order_id := gen_random_uuid();
    v_reference := 'BM-TICKET-' || gen_random_uuid()::TEXT;

    INSERT INTO public.event_ticket_orders (
        id, church_id, event_id, buyer_user_id,
        merchant_reference, amount, currency_code, currency_minor_unit_exponent
    ) VALUES (
        v_order_id, v_event.church_id, v_event.id, v_buyer,
        v_reference, v_event.ticket_price, v_event.currency_code, v_minor_unit
    );

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order_id,
        'merchant_reference', v_reference,
        'church_id', v_event.church_id,
        'event_id', v_event.id,
        'event_title', v_event.title,
        'amount', v_event.ticket_price,
        'currency_code', v_event.currency_code,
        'currency_minor_unit_exponent', v_minor_unit,
        'payment_status', 'PENDING',
        'ticket_status', 'NOT_ISSUED',
        'transaction_id', NULL,
        'expires_at', v_now + INTERVAL '30 minutes',
        'pesapal_redirect_url', NULL,
        'existing_order', FALSE,
        'already_issued', FALSE
    );
END;
$function$

-- event_ticket_guard_registration_delete()
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
CREATE OR REPLACE FUNCTION public.event_ticket_guard_registration_delete()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_payment_status TEXT;
    v_ticket_status TEXT;
BEGIN
    IF OLD.event_ticket_order_id IS NULL THEN
        RETURN OLD;
    END IF;

    SELECT o.payment_status, o.ticket_status
      INTO v_payment_status, v_ticket_status
      FROM public.event_ticket_orders AS o
     WHERE o.id = OLD.event_ticket_order_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The linked ticket order was not found; registration deletion is blocked.'
            USING ERRCODE = '23503';
    END IF;

    IF v_payment_status IS DISTINCT FROM 'REVERSED'
       OR v_ticket_status IS DISTINCT FROM 'REVOKED' THEN
        RAISE EXCEPTION 'An active paid ticket registration cannot be removed from the event roster.'
            USING ERRCODE = '55000';
    END IF;

    RETURN OLD;
END;
$function$

-- event_ticket_mark_fulfillment_failed(uuid,text)
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres,service_role=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
CREATE OR REPLACE FUNCTION public.event_ticket_mark_fulfillment_failed(p_transaction_id uuid, p_error text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(
        auth.role(),
        pg_catalog.current_setting('request.jwt.claim.role', TRUE),
        ''
    );
    v_transaction_status TEXT;
    v_order RECORD;
    v_message TEXT;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server payment integration may record ticket-fulfillment failure.'
            USING ERRCODE = '42501';
    END IF;

    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    v_message := pg_catalog.left(
        COALESCE(NULLIF(pg_catalog.btrim(p_error), ''), 'Ticket fulfillment requires manual review.'),
        1000
    );

    SELECT t.status INTO v_transaction_status
      FROM public.transactions t
     WHERE t.id = p_transaction_id
       AND t.payment_type = 'event_ticket'
       AND pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
     FOR UPDATE;

    IF NOT FOUND OR v_transaction_status <> 'COMPLETED' THEN
        RAISE EXCEPTION 'Only a verified completed event-ticket payment can be marked as fulfillment failed.'
            USING ERRCODE = '55000';
    END IF;

    SELECT o.id, o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No event-ticket order is linked to this payment transaction.' USING ERRCODE = '23503';
    END IF;

    IF v_order.ticket_status = 'ISSUED' THEN
        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'payment_status', v_order.payment_status,
            'ticket_status', v_order.ticket_status,
            'already_issued', TRUE
        );
    END IF;

    IF v_order.payment_status IN ('REVERSED', 'REFUNDED')
       OR v_order.ticket_status = 'REVOKED' THEN
        RAISE EXCEPTION 'A reversed or revoked ticket cannot be marked as a fulfillment failure.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.event_ticket_orders o
       SET payment_status = 'COMPLETED',
           payment_completed_at = COALESCE(
               o.payment_completed_at,
               (SELECT t.pesapal_completed_at FROM public.transactions t WHERE t.id = p_transaction_id),
               pg_catalog.clock_timestamp()
           ),
           ticket_status = 'FULFILLMENT_FAILED',
           fulfillment_error = v_message
     WHERE o.id = v_order.id;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'payment_status', 'COMPLETED',
        'ticket_status', 'FULFILLMENT_FAILED',
        'already_issued', FALSE
    );
END;
$function$

-- event_ticket_process_verified_transaction(uuid)
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres,service_role=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
CREATE OR REPLACE FUNCTION public.event_ticket_process_verified_transaction(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(
        auth.role(),
        pg_catalog.current_setting('request.jwt.claim.role', TRUE),
        ''
    );
    v_transaction RECORD;
    v_order RECORD;
    v_now TIMESTAMPTZ := pg_catalog.clock_timestamp();
    v_sync_result JSONB;
    v_error TEXT;
    v_sqlstate TEXT;
    v_was_issued BOOLEAN := FALSE;
    v_cleanup_error TEXT;
    v_already_reversed BOOLEAN := FALSE;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server payment integration may fulfill event tickets.'
            USING ERRCODE = '42501';
    END IF;

    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference,
           t.amount, pg_catalog.upper(COALESCE(t.currency, 'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           t.pesapal_completed_at, t.pesapal_reversed_at
      INTO v_transaction
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The payment transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_transaction.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_transaction.payment_method, '')) IS DISTINCT FROM 'pesapal'
       OR v_transaction.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'The transaction is not a valid Pesapal event-ticket payment.'
            USING ERRCODE = '23514';
    END IF;

    IF v_transaction.status NOT IN ('COMPLETED', 'FAILED', 'REVERSED') THEN
        RAISE EXCEPTION 'Only verified COMPLETED, FAILED or REVERSED transactions can change ticket status.'
            USING ERRCODE = '55000';
    END IF;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.merchant_reference, o.transaction_id, o.amount,
           o.currency_code, o.payment_status, o.ticket_status,
           o.payment_completed_at, o.ticket_issued_at, o.ticket_revoked_at
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No event-ticket order is linked to this payment transaction.'
            USING ERRCODE = '23503';
    END IF;

    IF v_order.church_id IS DISTINCT FROM v_transaction.church_id
       OR v_order.buyer_user_id IS DISTINCT FROM v_transaction.user_id
       OR v_order.merchant_reference IS DISTINCT FROM v_transaction.merchant_reference
       OR v_order.amount IS DISTINCT FROM v_transaction.amount
       OR v_order.currency_code IS DISTINCT FROM v_transaction.currency THEN
        RAISE EXCEPTION 'The event-ticket order does not match the verified payment transaction.'
            USING ERRCODE = '23514';
    END IF;

    IF v_transaction.status = 'FAILED' THEN
        IF v_order.payment_status IN ('COMPLETED', 'REVERSED', 'REFUNDED')
           OR v_order.ticket_status IN ('ISSUED', 'REVOKED') THEN
            RAISE EXCEPTION 'A terminal ticket order cannot be downgraded to a failed payment.'
                USING ERRCODE = '55000';
        END IF;

        UPDATE public.event_ticket_orders o
           SET payment_status = 'FAILED',
               payment_failure_reason = 'Pesapal verified that the payment failed or was invalid.',
               fulfillment_error = NULL
         WHERE o.id = v_order.id;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', p_transaction_id,
            'payment_status', 'FAILED',
            'ticket_status', v_order.ticket_status,
            'idempotent_replay', FALSE
        );
    END IF;

    IF v_transaction.status = 'COMPLETED' THEN
        IF v_order.payment_status IN ('REVERSED', 'REFUNDED')
           OR v_order.ticket_status = 'REVOKED' THEN
            RAISE EXCEPTION 'A reversed or revoked ticket order cannot be reactivated by a completion notification.'
                USING ERRCODE = '55000';
        END IF;

        v_was_issued := v_order.payment_status = 'COMPLETED'
                        AND v_order.ticket_status = 'ISSUED';

        -- This update is deliberately outside the exception sub-block below.
        UPDATE public.event_ticket_orders o
           SET payment_status = 'COMPLETED',
               payment_completed_at = COALESCE(
                   o.payment_completed_at,
                   v_transaction.pesapal_completed_at,
                   v_now
               ),
               payment_failure_reason = NULL
         WHERE o.id = v_order.id;

        BEGIN
            UPDATE public.event_ticket_orders o
               SET ticket_status = 'ISSUED',
                   ticket_issued_at = COALESCE(o.ticket_issued_at, v_now),
                   ticket_revoked_at = NULL,
                   fulfillment_error = NULL
             WHERE o.id = v_order.id;

            v_sync_result := public.event_ticket_sync_registration(v_order.id);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS
                v_error = MESSAGE_TEXT,
                v_sqlstate = RETURNED_SQLSTATE;

            UPDATE public.event_ticket_orders o
               SET payment_status = 'COMPLETED',
                   ticket_status = 'FULFILLMENT_FAILED',
                   fulfillment_error = pg_catalog.left(
                       'Attendee registration integration failed [' || COALESCE(v_sqlstate, 'unknown') || ']: ' ||
                       COALESCE(v_error, 'Unknown registration integration error.'),
                       1000
                   )
             WHERE o.id = v_order.id;

            RETURN pg_catalog.jsonb_build_object(
                'order_id', v_order.id,
                'transaction_id', p_transaction_id,
                'payment_status', 'COMPLETED',
                'ticket_status', 'FULFILLMENT_FAILED',
                'idempotent_replay', FALSE,
                'retry_required', TRUE,
                'fulfillment_error', pg_catalog.left(COALESCE(v_error, 'Registration integration failed.'), 1000)
            );
        END;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', p_transaction_id,
            'payment_status', 'COMPLETED',
            'ticket_status', 'ISSUED',
            'idempotent_replay', v_was_issued,
            'retry_required', FALSE,
            'registration', v_sync_result
        );
    END IF;

    -- A verified reversal revokes the order and removes only the attendee rows
    -- linked to this order. The transaction/payment audit record is untouched.
    v_already_reversed := v_order.payment_status = 'REVERSED'
                          AND v_order.ticket_status = 'REVOKED';

    UPDATE public.event_ticket_orders o
       SET payment_status = 'REVERSED',
           ticket_status = 'REVOKED',
           ticket_revoked_at = COALESCE(o.ticket_revoked_at, v_now),
           fulfillment_error = NULL
     WHERE o.id = v_order.id;

    BEGIN
        DELETE FROM public.event_registrations r
         WHERE r.event_ticket_order_id = v_order.id;

        UPDATE public.event_attendees a
           SET status = 'revoked',
               updated_at = pg_catalog.clock_timestamp()
         WHERE a.event_ticket_order_id = v_order.id;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS
            v_cleanup_error = MESSAGE_TEXT;
        UPDATE public.event_ticket_orders o
           SET fulfillment_error = pg_catalog.left(
               'Ticket is revoked; attendee-roster cleanup requires review: ' ||
               COALESCE(v_cleanup_error, 'Unknown cleanup error.'),
               1000
           )
         WHERE o.id = v_order.id;
    END;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'transaction_id', p_transaction_id,
        'payment_status', 'REVERSED',
        'ticket_status', 'REVOKED',
        'idempotent_replay', v_already_reversed,
        'attendee_cleanup_required', EXISTS (
            SELECT 1 FROM public.event_registrations r
            WHERE r.event_ticket_order_id = v_order.id
        ) OR EXISTS (
            SELECT 1 FROM public.event_attendees a
            WHERE a.event_ticket_order_id = v_order.id
              AND a.status IS DISTINCT FROM 'revoked'
        )
    );
END;
$function$

-- event_ticket_sync_registration(uuid)
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
CREATE OR REPLACE FUNCTION public.event_ticket_sync_registration(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_order RECORD;
    v_deadline TIMESTAMPTZ;
    v_email TEXT;
    v_name TEXT;
    v_registration_id UUID;
    v_attendee_id UUID;
BEGIN
    IF p_order_id IS NULL THEN
        RAISE EXCEPTION 'A ticket order ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT
        o.id, o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
        o.transaction_id, o.amount, o.currency_code, o.payment_status,
        o.ticket_status, o.created_at, o.ticket_issued_at,
        e.church_id AS event_church_id, e.host_church_id, e.event_date,
        p.full_name, p.email AS profile_email, p.avatar_url,
        t.status AS transaction_status, t.payment_type, t.payment_method,
        t.user_id AS transaction_user_id, t.church_id AS transaction_church_id,
        t.merchant_reference AS transaction_reference,
        t.amount AS transaction_amount, t.currency AS transaction_currency,
        t.payer_name, t.payer_email
      INTO v_order
      FROM public.event_ticket_orders AS o
      JOIN public.events AS e ON e.id = o.event_id
      JOIN public.profiles AS p ON p.id = o.buyer_user_id
      JOIN public.transactions AS t ON t.id = o.transaction_id
     WHERE o.id = p_order_id
     FOR UPDATE OF o;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The ticket order, event, buyer profile, or linked payment transaction was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
       OR v_order.transaction_user_id IS DISTINCT FROM v_order.buyer_user_id
       OR v_order.transaction_church_id IS DISTINCT FROM v_order.church_id
       OR v_order.transaction_reference IS DISTINCT FROM v_order.merchant_reference
       OR v_order.transaction_amount IS DISTINCT FROM v_order.amount
       OR pg_catalog.upper(COALESCE(v_order.transaction_currency, 'UGX')) IS DISTINCT FROM v_order.currency_code
       OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'The ticket order is not linked to a matching verified completed Pesapal payment.'
            USING ERRCODE = '23514';
    END IF;

    IF v_order.event_church_id IS DISTINCT FROM v_order.church_id
       OR (v_order.host_church_id IS NOT NULL
           AND v_order.host_church_id IS DISTINCT FROM v_order.church_id) THEN
        RAISE EXCEPTION 'The event revenue-recipient or host church no longer matches the ticket order.'
            USING ERRCODE = '23514';
    END IF;

    v_deadline :=
        (((v_order.event_date AT TIME ZONE 'UTC')::date + 1)::timestamp
          AT TIME ZONE 'UTC');
    IF v_order.created_at >= v_deadline THEN
        RAISE EXCEPTION 'The ticket order was not created before the event registration deadline.'
            USING ERRCODE = '55000';
    END IF;

    v_email := COALESCE(
        NULLIF(pg_catalog.btrim(v_order.profile_email), ''),
        NULLIF(pg_catalog.btrim(v_order.payer_email), '')
    );
    IF v_email IS NULL THEN
        RAISE EXCEPTION 'No usable email address is available for the ticket buyer.'
            USING ERRCODE = '23502';
    END IF;

    v_name := COALESCE(
        NULLIF(pg_catalog.btrim(v_order.full_name), ''),
        NULLIF(pg_catalog.btrim(v_order.payer_name), ''),
        'Member'
    );

    INSERT INTO public.event_registrations AS current_registration (
        event_id, profile_id, registered_at, amount_paid, coupon_number,
        is_free, attendee_name, attendee_email, photo_url, user_id,
        event_ticket_order_id
    ) VALUES (
        v_order.event_id, v_order.buyer_user_id,
        COALESCE(v_order.ticket_issued_at, pg_catalog.clock_timestamp()),
        v_order.amount, NULL, FALSE, v_name, v_email,
        v_order.avatar_url, v_order.buyer_user_id, v_order.id
    )
    ON CONFLICT (event_id, profile_id) DO UPDATE
       SET registered_at = LEAST(current_registration.registered_at, EXCLUDED.registered_at),
           amount_paid = EXCLUDED.amount_paid,
           is_free = FALSE,
           attendee_name = EXCLUDED.attendee_name,
           attendee_email = EXCLUDED.attendee_email,
           photo_url = EXCLUDED.photo_url,
           user_id = EXCLUDED.user_id
     WHERE current_registration.event_ticket_order_id = EXCLUDED.event_ticket_order_id
    RETURNING current_registration.id INTO v_registration_id;

    IF v_registration_id IS NULL THEN
        RAISE EXCEPTION 'An unrelated event registration already exists for this member. Manual review is required; it was not overwritten.'
            USING ERRCODE = '23505';
    END IF;

    INSERT INTO public.event_attendees AS current_attendee (
        event_id, user_id, user_email, status, event_ticket_order_id
    ) VALUES (
        v_order.event_id, v_order.buyer_user_id, v_email, 'registered', v_order.id
    )
    ON CONFLICT (event_id, user_id) DO UPDATE
       SET user_email = EXCLUDED.user_email,
           status = CASE
               WHEN pg_catalog.lower(COALESCE(current_attendee.status, '')) IN ('revoked', 'cancelled')
                   THEN 'registered'
               ELSE current_attendee.status
           END,
           updated_at = pg_catalog.clock_timestamp()
     WHERE current_attendee.event_ticket_order_id = EXCLUDED.event_ticket_order_id
    RETURNING current_attendee.id INTO v_attendee_id;

    IF v_attendee_id IS NULL THEN
        RAISE EXCEPTION 'An unrelated event attendee record already exists for this member. Manual review is required; it was not overwritten.'
            USING ERRCODE = '23505';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'event_id', v_order.event_id,
        'buyer_user_id', v_order.buyer_user_id,
        'event_registration_id', v_registration_id,
        'event_attendee_id', v_attendee_id,
        'registration_synced', TRUE,
        'attendee_synced', TRUE
    );
END;
$function$

-- guard_event_ticket_order()
-- Owner: postgres
-- SECURITY DEFINER: true
-- Settings: ["search_path=\"\""]
-- ACL: {postgres=X/postgres}
-- anon EXECUTE: false
-- authenticated EXECUTE: false
CREATE OR REPLACE FUNCTION public.guard_event_ticket_order()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_event_church_id UUID;
    v_host_church_id UUID;
    v_pricing_type TEXT;
    v_ticket_price NUMERIC;
    v_event_currency TEXT;
    v_currency_minor_unit SMALLINT;

    v_transaction_church_id UUID;
    v_transaction_user_id UUID;
    v_transaction_reference TEXT;
    v_transaction_amount NUMERIC;
    v_transaction_currency TEXT;
    v_transaction_type TEXT;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.id IS DISTINCT FROM OLD.id
           OR NEW.church_id IS DISTINCT FROM OLD.church_id
           OR NEW.event_id IS DISTINCT FROM OLD.event_id
           OR NEW.buyer_user_id IS DISTINCT FROM OLD.buyer_user_id
           OR NEW.merchant_reference IS DISTINCT FROM OLD.merchant_reference
           OR NEW.amount IS DISTINCT FROM OLD.amount
           OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
           OR NEW.currency_minor_unit_exponent IS DISTINCT FROM OLD.currency_minor_unit_exponent
           OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
            RAISE EXCEPTION 'Event-ticket order identity and price snapshots are immutable.'
                USING ERRCODE = '55000';
        END IF;

        IF OLD.transaction_id IS NOT NULL
           AND NEW.transaction_id IS DISTINCT FROM OLD.transaction_id THEN
            RAISE EXCEPTION 'An event-ticket order transaction link cannot be replaced.'
                USING ERRCODE = '55000';
        END IF;
    ELSE
        SELECT e.church_id, e.host_church_id, e.pricing_type, e.ticket_price, e.currency_code
          INTO v_event_church_id, v_host_church_id, v_pricing_type, v_ticket_price, v_event_currency
          FROM public.events e
         WHERE e.id = NEW.event_id
         FOR KEY SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The event for this ticket order does not exist.' USING ERRCODE = '23503';
        END IF;

        IF v_event_church_id IS NULL OR NEW.church_id IS DISTINCT FROM v_event_church_id THEN
            RAISE EXCEPTION 'Ticket revenue must belong to the event''s configured church.' USING ERRCODE = '23514';
        END IF;

        IF v_host_church_id IS NOT NULL AND v_host_church_id IS DISTINCT FROM v_event_church_id THEN
            RAISE EXCEPTION 'Ticket checkout is disabled when the event host and revenue-recipient church differ.'
                USING ERRCODE = '23514';
        END IF;

        IF v_pricing_type IS DISTINCT FROM 'paid'
           OR v_ticket_price IS NULL OR v_ticket_price <= 0 THEN
            RAISE EXCEPTION 'Only positively priced paid events can have ticket orders.' USING ERRCODE = '23514';
        END IF;

        IF v_event_currency IS NULL OR v_event_currency !~ '^[A-Z]{3}$' THEN
            RAISE EXCEPTION 'The event ticket currency is missing or invalid.' USING ERRCODE = '22023';
        END IF;

        v_currency_minor_unit := public.accounting_currency_minor_unit(v_event_currency);
        IF NOT EXISTS (
            SELECT 1 FROM public.accounting_church_currencies cc
             WHERE cc.church_id = v_event_church_id
               AND cc.currency_code = v_event_currency
               AND cc.is_enabled IS TRUE
        ) THEN
            RAISE EXCEPTION 'The event currency is not enabled for the receiving church.' USING ERRCODE = '22023';
        END IF;

        IF NEW.currency_minor_unit_exponent IS DISTINCT FROM v_currency_minor_unit
           OR v_ticket_price <> pg_catalog.round(v_ticket_price, v_currency_minor_unit) THEN
            RAISE EXCEPTION 'Ticket order precision must match the current platform-supported ISO currency precision.'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.amount IS DISTINCT FROM v_ticket_price
           OR NEW.currency_code IS DISTINCT FROM v_event_currency THEN
            RAISE EXCEPTION 'Ticket order amount and currency must match the event price snapshot.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    -- A transaction may be attached at creation or linked once after it is created.
    IF NEW.transaction_id IS NOT NULL
       AND (TG_OP = 'INSERT' OR NEW.transaction_id IS DISTINCT FROM OLD.transaction_id) THEN
        SELECT t.church_id, t.user_id, t.merchant_reference, t.amount, t.currency, t.payment_type
          INTO v_transaction_church_id, v_transaction_user_id, v_transaction_reference,
               v_transaction_amount, v_transaction_currency, v_transaction_type
          FROM public.transactions t
         WHERE t.id = NEW.transaction_id
         FOR KEY SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The linked payment transaction does not exist.' USING ERRCODE = '23503';
        END IF;

        IF v_transaction_church_id IS DISTINCT FROM NEW.church_id
           OR v_transaction_user_id IS DISTINCT FROM NEW.buyer_user_id
           OR v_transaction_reference IS DISTINCT FROM NEW.merchant_reference
           OR v_transaction_amount IS DISTINCT FROM NEW.amount
           OR pg_catalog.upper(v_transaction_currency) IS DISTINCT FROM NEW.currency_code
           OR v_transaction_type IS DISTINCT FROM 'event_ticket' THEN
            RAISE EXCEPTION 'The linked transaction does not match this event-ticket order.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$

-- Live trigger wiring
-- Table: accounting_event_ticket_accounting_snapshots; enabled: O
CREATE TRIGGER accounting_event_ticket_snapshot_currency_precision_guard_trg BEFORE INSERT ON public.accounting_event_ticket_accounting_snapshots FOR EACH ROW EXECUTE FUNCTION accounting_event_ticket_snapshot_currency_precision_guard();

-- Table: accounting_event_ticket_accounting_snapshots; enabled: O
CREATE TRIGGER accounting_event_ticket_snapshots_immutable_trg BEFORE DELETE OR UPDATE ON public.accounting_event_ticket_accounting_snapshots FOR EACH ROW EXECUTE FUNCTION accounting_prevent_audit_mutation();

-- Table: accounting_event_ticket_accounting_snapshots; enabled: O
CREATE TRIGGER accounting_event_ticket_snapshots_no_truncate_trg BEFORE TRUNCATE ON public.accounting_event_ticket_accounting_snapshots FOR EACH STATEMENT EXECUTE FUNCTION accounting_prevent_ledger_truncate();

-- Table: accounting_source_events; enabled: O
CREATE TRIGGER accounting_source_events_currency_precision_guard_trg BEFORE INSERT OR UPDATE ON public.accounting_source_events FOR EACH ROW EXECUTE FUNCTION accounting_source_event_currency_precision_guard();

-- Table: accounting_source_events; enabled: O
CREATE TRIGGER accounting_source_events_no_delete BEFORE DELETE ON public.accounting_source_events FOR EACH ROW EXECUTE FUNCTION accounting_prevent_source_event_delete();

-- Table: accounting_source_events; enabled: O
CREATE TRIGGER accounting_source_events_no_truncate BEFORE TRUNCATE ON public.accounting_source_events FOR EACH STATEMENT EXECUTE FUNCTION accounting_prevent_ledger_truncate();

-- Table: event_registrations; enabled: O
CREATE TRIGGER enforce_admin_only_event_coupons BEFORE INSERT OR UPDATE ON public.event_registrations FOR EACH ROW EXECUTE FUNCTION enforce_admin_only_event_coupons();

-- Table: event_registrations; enabled: O
CREATE TRIGGER event_registrations_guard_ticket_delete_trg BEFORE DELETE ON public.event_registrations FOR EACH ROW EXECUTE FUNCTION event_ticket_guard_registration_delete();

-- Table: event_registrations; enabled: O
CREATE TRIGGER tr_check_event_active_registration BEFORE INSERT OR UPDATE ON public.event_registrations FOR EACH ROW EXECUTE FUNCTION check_event_active_before_registration();

-- Table: event_ticket_orders; enabled: O
CREATE TRIGGER event_ticket_orders_guard_trg BEFORE INSERT OR UPDATE ON public.event_ticket_orders FOR EACH ROW EXECUTE FUNCTION guard_event_ticket_order();

-- Table: transactions; enabled: O
CREATE TRIGGER set_transactions_updated_at BEFORE UPDATE ON public.transactions FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- Table: transactions; enabled: O
CREATE TRIGGER transactions_capture_pesapal_status_timestamps BEFORE UPDATE OF status ON public.transactions FOR EACH ROW EXECUTE FUNCTION accounting_capture_pesapal_status_timestamps();
