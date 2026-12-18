-- Provider-neutral accounting source capture for Flutterwave and future verified gateways.
-- Preserves the existing Pesapal-specific source function unchanged.

BEGIN;

ALTER TABLE public.transactions
    ADD COLUMN IF NOT EXISTS payment_completed_at timestamptz,
    ADD COLUMN IF NOT EXISTS payment_reversed_at timestamptz;

CREATE OR REPLACE FUNCTION public.accounting_capture_gateway_status_timestamps()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
    IF pg_catalog.lower(COALESCE(OLD.payment_method, '')) IN ('flutterwave', 'mcashpay')
       OR pg_catalog.lower(COALESCE(NEW.payment_method, '')) IN ('flutterwave', 'mcashpay') THEN
        IF OLD.status = 'REVERSED' THEN
            NEW.status := 'REVERSED';
        ELSIF OLD.status = 'COMPLETED'
              AND NEW.status IS DISTINCT FROM 'COMPLETED'
              AND NEW.status IS DISTINCT FROM 'REVERSED' THEN
            NEW.status := 'COMPLETED';
        ELSIF OLD.status = 'FAILED' AND NEW.status = 'PENDING' THEN
            NEW.status := 'FAILED';
        END IF;

        IF NEW.status = 'COMPLETED' AND NEW.payment_completed_at IS NULL THEN
            NEW.payment_completed_at := pg_catalog.clock_timestamp();
        END IF;

        IF OLD.status = 'COMPLETED'
           AND NEW.status = 'REVERSED'
           AND NEW.payment_completed_at IS NULL THEN
            NEW.payment_completed_at := COALESCE(
                OLD.updated_at, OLD.created_at, pg_catalog.clock_timestamp()
            );
        END IF;

        IF NEW.status = 'REVERSED' AND NEW.payment_reversed_at IS NULL THEN
            NEW.payment_reversed_at := pg_catalog.clock_timestamp();
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS transactions_capture_gateway_status_timestamps
    ON public.transactions;

CREATE TRIGGER transactions_capture_gateway_status_timestamps
BEFORE UPDATE OF status ON public.transactions
FOR EACH ROW
EXECUTE FUNCTION public.accounting_capture_gateway_status_timestamps();

ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_type_chk;

ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_type_chk
    CHECK (source_type IN ('pesapal_transaction', 'payment_gateway_transaction'));

ALTER TABLE public.accounting_journals
    DROP CONSTRAINT IF EXISTS accounting_journals_event_ticket_source_type_chk;

ALTER TABLE public.accounting_journals
    ADD CONSTRAINT accounting_journals_event_ticket_source_type_chk
    CHECK (
        source_type IN (
            'manual', 'pesapal_payment', 'pesapal_reversal',
            'payment_gateway', 'manual_reversal', 'fx_valuation',
            'event_ticket_payment', 'event_ticket_revenue'
        )
    );

CREATE OR REPLACE FUNCTION public.accounting_process_gateway_transaction(p_transaction_id uuid, p_exchange_rate numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_church_id UUID;
    v_transaction RECORD;
    v_event_type TEXT;
    v_event_id UUID;
    v_event_status TEXT;
    v_event_at TIMESTAMPTZ;
    v_completed_event_id UUID;
    v_existing_journal_id UUID;
    v_settings RECORD;
    v_mapping RECORD;
    v_transaction_date DATE;
    v_period_id UUID;
    v_period_count INTEGER;
    v_functional_currency TEXT;
    v_source_currency TEXT;
    v_rate NUMERIC(20,10);
    v_functional_amount NUMERIC(20,4);
    v_currency_scale INTEGER;
    v_journal_number TEXT;
    v_next_number BIGINT;
    v_prefix TEXT;
    v_journal_id UUID;
    v_original_journal RECORD;
    v_review_message TEXT;
BEGIN
    IF COALESCE(auth.role(), pg_catalog.current_setting('request.jwt.claim.role', TRUE), '')
       IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server payment integration may capture payment gateway accounting events' USING ERRCODE = '42501';
    END IF;

    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'Transaction ID is required' USING ERRCODE = '22023';
    END IF;

    SELECT t.church_id INTO v_church_id
      FROM public.transactions t
     WHERE t.id = p_transaction_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Payment transaction was not found' USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));

    SELECT t.id, t.church_id, t.merchant_reference, t.amount,
           COALESCE(pg_catalog.upper(t.currency), 'UGX') AS currency,
           t.payment_type, t.payment_method, t.status,
           t.payment_completed_at, t.payment_reversed_at
      INTO v_transaction
      FROM public.transactions t
     WHERE t.id = p_transaction_id
       AND t.church_id = v_church_id
     FOR UPDATE;

    IF NOT FOUND OR pg_catalog.lower(COALESCE(v_transaction.payment_method, '')) NOT IN ('flutterwave', 'mcashpay') THEN
        RAISE EXCEPTION 'Only an existing payment gateway transaction can be captured' USING ERRCODE = '23514';
    END IF;

    IF v_transaction.status NOT IN ('COMPLETED', 'REVERSED') THEN
        RAISE EXCEPTION 'Only verified COMPLETED or REVERSED transactions can create accounting source events' USING ERRCODE = '55000';
    END IF;

    v_event_type := CASE v_transaction.status
        WHEN 'COMPLETED' THEN 'payment_completed'
        ELSE 'payment_reversed'
    END;
    v_event_at := CASE v_event_type
        WHEN 'payment_completed' THEN v_transaction.payment_completed_at
        ELSE v_transaction.payment_reversed_at
    END;
    v_source_currency := v_transaction.currency;

    IF v_transaction.amount IS NULL
       OR v_transaction.amount::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR v_transaction.amount <= 0 THEN
        RAISE EXCEPTION 'Payment transaction amount must be a finite positive number' USING ERRCODE = '23514';
    END IF;
    IF v_source_currency NOT IN ('UGX', 'USD') THEN
        RAISE EXCEPTION 'Migration 004 accepts payment gateway source currencies UGX and USD only' USING ERRCODE = '22023';
    END IF;
    IF (v_source_currency = 'UGX' AND v_transaction.amount <> pg_catalog.trunc(v_transaction.amount))
       OR (v_source_currency = 'USD' AND v_transaction.amount <> pg_catalog.round(v_transaction.amount, 2)) THEN
        RAISE EXCEPTION 'payment gateway transaction amount exceeds the precision supported by %', v_source_currency USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_source_events (
        church_id, source_type, source_transaction_id, event_type,
        source_event_at, status, source_reference, source_amount, source_currency
    ) VALUES (
        v_church_id, 'payment_gateway_transaction', p_transaction_id, v_event_type,
        v_event_at, 'requires_review', v_transaction.merchant_reference,
        v_transaction.amount, v_source_currency
    )
    ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

    SELECT e.id, e.status, e.source_event_at
      INTO v_event_id, v_event_status, v_event_at
      FROM public.accounting_source_events e
     WHERE e.church_id = v_church_id
       AND e.source_type = 'payment_gateway_transaction'
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = v_event_type
     FOR UPDATE;

    IF v_event_status IN (
        'journal_created', 'journal_posted', 'voided', 'no_journal_to_reverse'
    ) THEN
        SELECT j.id INTO v_existing_journal_id
          FROM public.accounting_journals j
         WHERE j.church_id = v_church_id
           AND j.source_event_id = v_event_id;
        RETURN pg_catalog.jsonb_build_object(
            'event_id', v_event_id,
            'journal_id', v_existing_journal_id,
            'status', v_event_status,
            'idempotent_replay', TRUE
        );
    END IF;

    IF v_event_at IS NULL AND v_transaction.status = 'COMPLETED' THEN
        v_event_at := v_transaction.payment_completed_at;
    ELSIF v_event_at IS NULL THEN
        v_event_at := v_transaction.payment_reversed_at;
    END IF;

    IF v_event_at IS NOT NULL THEN
        UPDATE public.accounting_source_events
           SET source_event_at = COALESCE(source_event_at, v_event_at)
         WHERE church_id = v_church_id AND id = v_event_id;
        SELECT e.source_event_at INTO v_event_at
          FROM public.accounting_source_events e
         WHERE e.church_id = v_church_id AND e.id = v_event_id;
    END IF;

    IF v_event_at IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_church_id, v_event_id,
            'No first-verified payment gateway status timestamp is available; manual accounting date review is required.',
            'Verified payment gateway transaction has no reliable first-verification timestamp.',
            pg_catalog.jsonb_build_object('merchant_reference', v_transaction.merchant_reference, 'event_type', v_event_type)
        );
        RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
    END IF;

    IF v_event_type = 'payment_completed' THEN
        SELECT s.functional_currency, s.timezone_name,
               s.journal_approval_threshold, s.setup_completed_at
          INTO v_settings
          FROM public.accounting_settings s
         WHERE s.church_id = v_church_id
         FOR SHARE;

        IF NOT FOUND OR v_settings.setup_completed_at IS NULL THEN
            PERFORM public.accounting_mark_source_event_review(
                v_church_id, v_event_id,
                'Church accounting has not been initialized.',
                'Verified payment gateway payment requires accounting setup.',
                pg_catalog.jsonb_build_object('merchant_reference', v_transaction.merchant_reference)
            );
            RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
        END IF;

        v_functional_currency := v_settings.functional_currency;
        IF v_functional_currency NOT IN ('UGX', 'USD') THEN
            PERFORM public.accounting_mark_source_event_review(
                v_church_id, v_event_id,
                'The church functional currency is outside the UGX/USD scope of Migration 004.',
                'Verified payment gateway payment requires manual currency review.',
                pg_catalog.jsonb_build_object('source_currency', v_source_currency, 'functional_currency', v_functional_currency)
            );
            RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
        END IF;

        SELECT m.income_account_id, m.clearing_account_id,
               m.fund_id, m.department_id
          INTO v_mapping
          FROM public.accounting_giving_category_mappings m
         WHERE m.church_id = v_church_id
           AND m.giving_category = v_transaction.payment_type
           AND m.is_active IS TRUE
         FOR SHARE;

        IF NOT FOUND THEN
            PERFORM public.accounting_mark_source_event_review(
                v_church_id, v_event_id,
                'No active giving-category accounting mapping exists.',
                'Verified payment gateway payment has no active accounting category mapping.',
                pg_catalog.jsonb_build_object('payment_type', v_transaction.payment_type)
            );
            RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
        END IF;

        IF NOT EXISTS (
            SELECT 1
              FROM public.accounting_accounts income_account
              JOIN public.accounting_accounts clearing_account
                ON clearing_account.church_id = income_account.church_id
              JOIN public.accounting_funds f
                ON f.church_id = income_account.church_id
             WHERE income_account.church_id = v_church_id
               AND income_account.id = v_mapping.income_account_id
               AND income_account.account_type = 'income'
               AND income_account.normal_balance = 'credit'
               AND income_account.is_active IS TRUE
               AND income_account.allow_direct_posting IS TRUE
               AND clearing_account.id = v_mapping.clearing_account_id
               AND clearing_account.account_type = 'asset'
               AND clearing_account.normal_balance = 'debit'
               AND clearing_account.is_active IS TRUE
               AND clearing_account.allow_direct_posting IS TRUE
               AND f.id = v_mapping.fund_id
               AND f.is_active IS TRUE
        ) OR (
            v_mapping.department_id IS NOT NULL
            AND NOT EXISTS (
                SELECT 1 FROM public.accounting_departments d
                 WHERE d.church_id = v_church_id
                   AND d.id = v_mapping.department_id
                   AND d.is_active IS TRUE
            )
        ) THEN
            PERFORM public.accounting_mark_source_event_review(
                v_church_id, v_event_id,
                'Giving mapping references an inactive, non-postable, or unsuitable accounting dimension.',
                'Verified payment gateway payment mapping failed live account/fund/department validation.',
                pg_catalog.jsonb_build_object('payment_type', v_transaction.payment_type)
            );
            RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
        END IF;

        IF v_source_currency = v_functional_currency THEN
            v_rate := 1;
        ELSE
            IF p_exchange_rate IS NOT NULL
               AND p_exchange_rate::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
                PERFORM public.accounting_mark_source_event_review(
                    v_church_id, v_event_id,
                    'A finite exchange rate is required for foreign-currency recognition.',
                    'Verified foreign-currency payment gateway payment supplied a non-finite exchange rate.',
                    pg_catalog.jsonb_build_object('source_currency', v_source_currency, 'functional_currency', v_functional_currency)
                );
                RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
            END IF;

            IF p_exchange_rate IS NULL OR p_exchange_rate <= 0
               OR pg_catalog.round(p_exchange_rate, 10) <> p_exchange_rate THEN
                PERFORM public.accounting_mark_source_event_review(
                    v_church_id, v_event_id,
                    'A positive exchange rate with at most ten decimal places is required for foreign-currency recognition.',
                    'Verified foreign-currency payment gateway payment requires an exchange rate.',
                    pg_catalog.jsonb_build_object('source_currency', v_source_currency, 'functional_currency', v_functional_currency)
                );
                RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
            END IF;
            v_rate := p_exchange_rate;
        END IF;

        v_currency_scale := CASE v_functional_currency WHEN 'UGX' THEN 0 WHEN 'USD' THEN 2 END;
        v_functional_amount := pg_catalog.round(v_transaction.amount * v_rate, v_currency_scale);
        IF v_functional_amount::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            PERFORM public.accounting_mark_source_event_review(
                v_church_id, v_event_id,
                'Converted functional amount is not finite.',
                'Verified payment gateway payment produced a non-finite functional amount.',
                pg_catalog.jsonb_build_object('source_amount', v_transaction.amount, 'source_currency', v_source_currency, 'functional_currency', v_functional_currency, 'exchange_rate', v_rate)
            );
            RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
        END IF;

        IF v_functional_amount <= 0 THEN
            PERFORM public.accounting_mark_source_event_review(
                v_church_id, v_event_id,
                'Converted functional amount rounds to zero.',
                'Verified payment gateway payment could not be recognized because its converted amount rounds to zero.',
                pg_catalog.jsonb_build_object('source_amount', v_transaction.amount, 'source_currency', v_source_currency, 'functional_currency', v_functional_currency, 'exchange_rate', v_rate)
            );
            RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
        END IF;

        v_transaction_date := (v_event_at AT TIME ZONE v_settings.timezone_name)::DATE;
        SELECT pg_catalog.count(*) INTO v_period_count
          FROM public.accounting_periods p
         WHERE p.church_id = v_church_id
           AND p.status = 'open'
           AND p.start_date <= v_transaction_date
           AND p.end_date >= v_transaction_date;

        IF v_period_count <> 1 THEN
            PERFORM public.accounting_mark_source_event_review(
                v_church_id, v_event_id,
                'The transaction date does not belong to exactly one open accounting period.',
                'Verified payment gateway payment could not be assigned to one open accounting period.',
                pg_catalog.jsonb_build_object('transaction_date', v_transaction_date, 'matching_open_periods', v_period_count)
            );
            RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
        END IF;

        SELECT p.id INTO v_period_id
          FROM public.accounting_periods p
         WHERE p.church_id = v_church_id
           AND p.status = 'open'
           AND p.start_date <= v_transaction_date
           AND p.end_date >= v_transaction_date
         FOR UPDATE;

        IF NOT FOUND THEN
            PERFORM public.accounting_mark_source_event_review(
                v_church_id, v_event_id,
                'The matching accounting period closed during source-event processing.',
                'Verified payment gateway payment lost its open accounting period during processing.',
                pg_catalog.jsonb_build_object('transaction_date', v_transaction_date)
            );
            RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
        END IF;

        UPDATE public.accounting_source_events
           SET functional_currency = v_functional_currency,
               exchange_rate = v_rate,
               functional_amount = v_functional_amount,
               error_message = NULL
         WHERE church_id = v_church_id AND id = v_event_id;

        v_prefix := 'PJ-' || pg_catalog.to_char(v_transaction_date, 'YYYY') || '-';
        SELECT pg_catalog.count(*) + 1 INTO v_next_number
          FROM public.accounting_journals j
         WHERE j.church_id = v_church_id
           AND j.journal_number LIKE v_prefix || '%';
        v_journal_number := v_prefix || pg_catalog.lpad(v_next_number::TEXT, 6, '0');

        INSERT INTO public.accounting_journals (
            church_id, journal_number, period_id, journal_date, description,
            functional_currency, source_type, source_event_id,
            status, total_debits, total_credits, approval_required, created_by
        ) VALUES (
            v_church_id, v_journal_number, v_period_id, v_transaction_date,
            'payment gateway giving: ' || COALESCE(v_transaction.payment_type, 'Giving') || ' (' || v_transaction.merchant_reference || ')',
            v_functional_currency, 'payment_gateway', v_event_id,
            'draft', v_functional_amount, v_functional_amount,
            v_functional_amount >= v_settings.journal_approval_threshold,
            NULL
        ) RETURNING id INTO v_journal_id;

        INSERT INTO public.accounting_journal_lines (
            church_id, journal_id, line_number, account_id,
            fund_id, department_id, line_description,
            debit_amount, credit_amount
        ) VALUES
        (
            v_church_id, v_journal_id, 1, v_mapping.clearing_account_id,
            v_mapping.fund_id, v_mapping.department_id,
            'payment gateway clearing for ' || v_transaction.merchant_reference,
            v_functional_amount, 0
        ),
        (
            v_church_id, v_journal_id, 2, v_mapping.income_account_id,
            v_mapping.fund_id, v_mapping.department_id,
            v_transaction.payment_type || ' income for ' || v_transaction.merchant_reference,
            0, v_functional_amount
        );

        UPDATE public.accounting_journals
           SET status = 'submitted',
               submitted_at = pg_catalog.clock_timestamp(),
               submitted_by = NULL
         WHERE church_id = v_church_id AND id = v_journal_id;

        UPDATE public.accounting_source_events
           SET status = 'journal_created',
               processed_at = pg_catalog.clock_timestamp(),
               error_message = NULL
         WHERE church_id = v_church_id AND id = v_event_id;

        INSERT INTO public.accounting_audit_log (
            church_id, actor_user_id, action, entity_type, entity_id,
            description, metadata
        ) VALUES (
            v_church_id, NULL, 'payment_event_recorded', 'source_event', v_event_id,
            'Verified payment gateway payment converted into a submitted draft ledger journal.',
            pg_catalog.jsonb_build_object(
                'journal_id', v_journal_id,
                'journal_number', v_journal_number,
                'transaction_id', p_transaction_id,
                'merchant_reference', v_transaction.merchant_reference,
                'source_amount', v_transaction.amount,
                'source_currency', v_source_currency,
                'functional_amount', v_functional_amount,
                'functional_currency', v_functional_currency,
                'exchange_rate', v_rate,
                'payment_type', v_transaction.payment_type
            )
        );

        RETURN pg_catalog.jsonb_build_object(
            'event_id', v_event_id,
            'journal_id', v_journal_id,
            'journal_number', v_journal_number,
            'status', 'journal_created',
            'approval_required', v_functional_amount >= v_settings.journal_approval_threshold,
            'idempotent_replay', FALSE
        );
    END IF;

    -- Any provider reversal requires settlement/refund reconciliation. If the
    -- receipt journal is not yet posted, void it to prevent later recognition,
    -- but keep both source events under review because settlement may already
    -- have occurred outside the accounting ledger. A posted journal is never
    -- automatically reversed in Migration 004.
    SELECT j.*
      INTO v_original_journal
      FROM public.accounting_source_events payment_event
      JOIN public.accounting_journals j
        ON j.church_id = payment_event.church_id
       AND j.source_event_id = payment_event.id
     WHERE payment_event.church_id = v_church_id
       AND payment_event.source_type = 'payment_gateway_transaction'
       AND payment_event.source_transaction_id = p_transaction_id
       AND payment_event.event_type = 'payment_completed'
     FOR UPDATE OF j;

    IF NOT FOUND THEN
        -- A missing receipt journal does not prove that the payment never
        -- completed, was never settled, or had no financial impact. This can
        -- happen when completion capture failed, callbacks arrived out of
        -- order, or a legacy transaction predates the timestamp columns.
        -- Preserve both provider events where the completion timestamp exists.
        IF v_transaction.payment_completed_at IS NOT NULL THEN
            INSERT INTO public.accounting_source_events (
                church_id, source_type, source_transaction_id, event_type,
                source_event_at, status, source_reference, source_amount,
                source_currency, error_message, processed_at
            ) VALUES (
                v_church_id, 'payment_gateway_transaction', p_transaction_id,
                'payment_completed', v_transaction.payment_completed_at,
                'requires_review', v_transaction.merchant_reference,
                v_transaction.amount, v_source_currency,
                'Completion was verified before reversal, but no receipt journal was captured; manual accounting reconciliation is required.',
                pg_catalog.clock_timestamp()
            )
            ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

            SELECT e.id INTO v_completed_event_id
              FROM public.accounting_source_events e
             WHERE e.church_id = v_church_id
               AND e.source_type = 'payment_gateway_transaction'
               AND e.source_transaction_id = p_transaction_id
               AND e.event_type = 'payment_completed'
             FOR UPDATE;

            IF FOUND THEN
                PERFORM public.accounting_mark_source_event_review(
                    v_church_id, v_completed_event_id,
                    'Completion was verified before reversal, but no receipt journal exists. Confirm payment recognition and any settlement before resolving the completion event.',
                    'Previously completed payment gateway payment has no matching receipt journal and requires manual recognition review.',
                    pg_catalog.jsonb_build_object(
                        'merchant_reference', v_transaction.merchant_reference,
                        'transaction_id', p_transaction_id,
                        'payment_completed_at', v_transaction.payment_completed_at
                    )
                );
            END IF;
        END IF;

        -- Keep the reversal unresolved as well. The two events must not be
        -- silently closed merely because their receipt journal is missing.
        PERFORM public.accounting_mark_source_event_review(
            v_church_id, v_event_id,
            'No original receipt journal exists for this provider-verified reversal. Confirm whether the payment previously completed, was settled, or requires manual recognition before resolving this event.',
            'Provider-verified payment gateway reversal has no matching receipt journal and requires manual reconciliation.',
            pg_catalog.jsonb_build_object(
                'merchant_reference', v_transaction.merchant_reference,
                'transaction_id', p_transaction_id,
                'payment_completed_at', v_transaction.payment_completed_at,
                'payment_reversed_at', v_transaction.payment_reversed_at
            )
        );
        RETURN pg_catalog.jsonb_build_object(
            'event_id', v_event_id,
            'status', 'requires_review',
            'automatic_reversal', FALSE
        );
    END IF;

    IF v_original_journal.status IN ('draft', 'submitted', 'approved') THEN
        UPDATE public.accounting_journals
           SET status = 'voided',
               voided_by = NULL,
               voided_at = pg_catalog.clock_timestamp(),
               void_reason = 'payment gateway payment was verified as reversed before ledger posting; settlement/refund review remains required.'
         WHERE church_id = v_church_id AND id = v_original_journal.id;

        PERFORM public.accounting_mark_source_event_review(
            v_church_id, v_original_journal.source_event_id,
            'The unposted receipt journal was voided after provider reversal, but settlement may already have occurred. Reconcile bank/payment settlement and refund activity before closing the completed event.',
            'Unposted payment gateway receipt journal was voided; completion event remains open for settlement/refund review.',
            pg_catalog.jsonb_build_object(
                'journal_id', v_original_journal.id,
                'merchant_reference', v_transaction.merchant_reference
            )
        );

        PERFORM public.accounting_mark_source_event_review(
            v_church_id, v_event_id,
            'The provider reversed this payment before ledger posting. Confirm whether any funds were settled or refunded before resolving the reversal event.',
            'payment gateway reversal before ledger posting requires settlement/refund reconciliation.',
            pg_catalog.jsonb_build_object(
                'journal_id', v_original_journal.id,
                'merchant_reference', v_transaction.merchant_reference
            )
        );

        INSERT INTO public.accounting_audit_log (
            church_id, actor_user_id, action, entity_type, entity_id,
            description, metadata
        ) VALUES (
            v_church_id, NULL, 'journal_voided', 'journal', v_original_journal.id,
            'Unposted payment gateway receipt journal voided after provider-verified reversal; source events remain under manual settlement/refund review.',
            pg_catalog.jsonb_build_object('source_event_id', v_event_id, 'merchant_reference', v_transaction.merchant_reference)
        );

        RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'journal_id', v_original_journal.id, 'status', 'requires_review', 'journal_voided', TRUE);
    ELSIF v_original_journal.status = 'posted' THEN
        PERFORM public.accounting_mark_source_event_review(
            v_church_id, v_event_id,
            'payment gateway verified a reversal after the receipt journal was posted. Manual settlement/refund reconciliation and a separately approved reversing journal are required; automatic reversal is disabled in Migration 004.',
            'Posted payment gateway payment reversal requires manual settlement and refund accounting review.',
            pg_catalog.jsonb_build_object(
                'original_journal_id', v_original_journal.id,
                'original_journal_number', v_original_journal.journal_number,
                'merchant_reference', v_transaction.merchant_reference
            )
        );
        RETURN pg_catalog.jsonb_build_object(
            'event_id', v_event_id,
            'journal_id', v_original_journal.id,
            'status', 'requires_review',
            'automatic_reversal', FALSE
        );
    ELSIF v_original_journal.status = 'reversed' THEN
        PERFORM public.accounting_mark_source_event_review(
            v_church_id, v_event_id,
            'The receipt journal is already marked reversed. Reconcile the provider reversal against the existing reversing journal before closing this source event.',
            'payment gateway reversal requires reconciliation with an existing manual journal reversal.',
            pg_catalog.jsonb_build_object('original_journal_id', v_original_journal.id)
        );
        RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
    ELSE
        PERFORM public.accounting_mark_source_event_review(
            v_church_id, v_event_id,
            'The receipt journal was already voided, but settlement/refund activity cannot be inferred from the ledger. Verify provider and bank records before resolving this reversal.',
            'payment gateway reversal references an already-voided receipt journal and still requires settlement/refund review.',
            pg_catalog.jsonb_build_object(
                'original_journal_id', v_original_journal.id,
                'merchant_reference', v_transaction.merchant_reference
            )
        );
        RETURN pg_catalog.jsonb_build_object('event_id', v_event_id, 'status', 'requires_review');
    END IF;
END;
$function$;

ALTER FUNCTION public.accounting_process_gateway_transaction(uuid, numeric)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.accounting_process_gateway_transaction(uuid, numeric)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.accounting_process_gateway_transaction(uuid, numeric)
    TO service_role;

REVOKE ALL ON FUNCTION public.accounting_capture_gateway_status_timestamps()
    FROM PUBLIC, anon, authenticated;

COMMIT;
