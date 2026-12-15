-- BelieversMeet — Event Ticketing Tranche 2C
-- Deferred ticket revenue, immutable payment-time account/rate snapshots,
-- and explicit event-delivery revenue recognition.
-- Candidate only. Apply to BelieversMeet STAGING after reviewing the preflight.
-- Existing donation accounting functions are not modified.

BEGIN;

DO $preflight$
DECLARE
    v_journal_source_constraints INTEGER;
BEGIN
    IF to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('public.accounting_source_events') IS NULL
       OR to_regclass('public.accounting_journals') IS NULL
       OR to_regclass('public.accounting_journal_lines') IS NULL
       OR to_regclass('public.accounting_accounts') IS NULL
       OR to_regclass('public.accounting_funds') IS NULL
       OR to_regclass('public.accounting_departments') IS NULL
       OR to_regclass('public.accounting_periods') IS NULL
       OR to_regclass('public.accounting_settings') IS NULL
       OR to_regclass('public.accounting_exchange_rates') IS NULL THEN
        RAISE EXCEPTION 'Tranche 2C cannot proceed: required event-ticket or accounting tables are missing.';
    END IF;

    IF to_regprocedure('public.accounting_process_event_ticket_transaction(uuid)') IS NOT NULL
       OR to_regprocedure('public.accounting_confirm_event_ticket_delivery(uuid,text)') IS NOT NULL
       OR to_regclass('public.accounting_event_ticket_mappings') IS NOT NULL
       OR to_regclass('public.accounting_event_ticket_accounting_snapshots') IS NOT NULL
       OR to_regclass('public.accounting_event_ticket_mapping_audit') IS NOT NULL
       OR to_regclass('public.event_ticket_delivery_confirmations') IS NOT NULL THEN
        RAISE EXCEPTION 'Tranche 2C objects already exist; refusing to replace or overwrite them.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint
         WHERE conrelid = 'public.accounting_source_events'::regclass
           AND conname = 'accounting_source_events_event_chk'
           AND contype = 'c'
    ) THEN
        RAISE EXCEPTION 'Tranche 2C expected accounting_source_events_event_chk was not found.';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_journal_source_constraints
      FROM pg_catalog.pg_constraint c
     WHERE c.conrelid = 'public.accounting_journals'::regclass
       AND c.contype = 'c'
       AND pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%source_type%';

    IF v_journal_source_constraints <> 1 THEN
        RAISE EXCEPTION 'Tranche 2C expected exactly one accounting_journals source_type check constraint; found %.', v_journal_source_constraints;
    END IF;
END;
$preflight$;

-- Extend the existing source-event vocabulary without changing its transaction
-- FK, idempotency key, RLS, append-only protections or existing payment events.
ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT accounting_source_events_event_chk;

ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_event_ticket_chk
    CHECK (event_type IN (
        'payment_completed',
        'payment_reversed',
        'ticket_payment_completed',
        'ticket_payment_reversed',
        'ticket_revenue_recognized'
    )) NOT VALID;
ALTER TABLE public.accounting_source_events
    VALIDATE CONSTRAINT accounting_source_events_event_ticket_chk;

-- Add two narrowly scoped journal origins. Discover the existing constraint by
-- definition because its generated name was not present in the captured export.
DO $journal_constraint$
DECLARE
    v_names TEXT[];
BEGIN
    SELECT pg_catalog.array_agg(c.conname::TEXT)
      INTO v_names
      FROM pg_catalog.pg_constraint c
     WHERE c.conrelid = 'public.accounting_journals'::regclass
       AND c.contype = 'c'
       AND pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%source_type%';

    IF v_names IS NULL OR pg_catalog.cardinality(v_names) <> 1 THEN
        RAISE EXCEPTION 'Expected exactly one source_type CHECK constraint on accounting_journals.';
    END IF;

    EXECUTE pg_catalog.format(
        'ALTER TABLE public.accounting_journals DROP CONSTRAINT %I', v_names[1]
    );
END;
$journal_constraint$;

ALTER TABLE public.accounting_journals
    ADD CONSTRAINT accounting_journals_event_ticket_source_type_chk
    CHECK (source_type IN (
        'manual',
        'pesapal_payment',
        'pesapal_reversal',
        'manual_reversal',
        'fx_valuation',
        'event_ticket_payment',
        'event_ticket_revenue'
    )) NOT VALID;
ALTER TABLE public.accounting_journals
    VALIDATE CONSTRAINT accounting_journals_event_ticket_source_type_chk;

-- One active mapping per church. All three ledger accounts are required to be
-- functional-currency accounts; ticket FX is translated once at payment time.
CREATE TABLE public.accounting_event_ticket_mappings (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id UUID NOT NULL UNIQUE REFERENCES public.churches(id) ON DELETE RESTRICT,
    mapping_version INTEGER NOT NULL DEFAULT 1,
    clearing_account_id UUID NOT NULL,
    deferred_revenue_account_id UUID NOT NULL,
    ticket_income_account_id UUID NOT NULL,
    fund_id UUID NOT NULL,
    department_id UUID,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_by UUID REFERENCES auth.users(id) ON DELETE RESTRICT,
    updated_by UUID REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT accounting_event_ticket_mappings_version_chk CHECK (mapping_version > 0),
    CONSTRAINT accounting_event_ticket_mappings_distinct_accounts_chk CHECK (
        clearing_account_id <> deferred_revenue_account_id
        AND clearing_account_id <> ticket_income_account_id
        AND deferred_revenue_account_id <> ticket_income_account_id
    ),
    CONSTRAINT accounting_event_ticket_mappings_clearing_fk
        FOREIGN KEY (church_id, clearing_account_id)
        REFERENCES public.accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_mappings_deferred_fk
        FOREIGN KEY (church_id, deferred_revenue_account_id)
        REFERENCES public.accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_mappings_income_fk
        FOREIGN KEY (church_id, ticket_income_account_id)
        REFERENCES public.accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_mappings_fund_fk
        FOREIGN KEY (church_id, fund_id)
        REFERENCES public.accounting_funds(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_mappings_department_fk
        FOREIGN KEY (church_id, department_id)
        REFERENCES public.accounting_departments(church_id, id) ON DELETE RESTRICT
);

ALTER TABLE public.accounting_event_ticket_mappings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_mappings FORCE ROW LEVEL SECURITY;
CREATE POLICY accounting_event_ticket_mappings_financial_read
ON public.accounting_event_ticket_mappings
FOR SELECT TO authenticated
USING (public.has_church_financial_permission(church_id, 'accounting.journals.read'));
REVOKE ALL ON TABLE public.accounting_event_ticket_mappings FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_mappings TO authenticated, service_role;

-- Append-only audit snapshots for changes to a church's mapping configuration.
CREATE TABLE public.accounting_event_ticket_mapping_audit (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id UUID NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    mapping_id UUID NOT NULL REFERENCES public.accounting_event_ticket_mappings(id) ON DELETE RESTRICT,
    actor_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    action TEXT NOT NULL CHECK (action IN ('created', 'updated')),
    old_snapshot JSONB,
    new_snapshot JSONB NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT accounting_event_ticket_mapping_audit_snapshot_chk
        CHECK (pg_catalog.jsonb_typeof(new_snapshot) = 'object'
           AND (old_snapshot IS NULL OR pg_catalog.jsonb_typeof(old_snapshot) = 'object'))
);
ALTER TABLE public.accounting_event_ticket_mapping_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_mapping_audit FORCE ROW LEVEL SECURITY;
CREATE POLICY accounting_event_ticket_mapping_audit_financial_read
ON public.accounting_event_ticket_mapping_audit
FOR SELECT TO authenticated
USING (public.has_church_financial_permission(church_id, 'accounting.journals.read'));
REVOKE ALL ON TABLE public.accounting_event_ticket_mapping_audit FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_mapping_audit TO authenticated, service_role;
CREATE TRIGGER accounting_event_ticket_mapping_audit_immutable_trg
BEFORE UPDATE OR DELETE ON public.accounting_event_ticket_mapping_audit
FOR EACH ROW EXECUTE FUNCTION public.accounting_prevent_audit_mutation();
CREATE TRIGGER accounting_event_ticket_mapping_audit_no_truncate_trg
BEFORE TRUNCATE ON public.accounting_event_ticket_mapping_audit
FOR EACH STATEMENT EXECUTE FUNCTION public.accounting_prevent_ledger_truncate();

-- Immutable payment-time snapshot. This prevents later mapping edits from
-- changing which deferred account is debited when the event is delivered.
CREATE TABLE public.accounting_event_ticket_accounting_snapshots (
    transaction_id UUID PRIMARY KEY,
    church_id UUID NOT NULL,
    order_id UUID NOT NULL UNIQUE,
    payment_source_event_id UUID NOT NULL,
    mapping_id UUID NOT NULL REFERENCES public.accounting_event_ticket_mappings(id) ON DELETE RESTRICT,
    mapping_version INTEGER NOT NULL,
    clearing_account_id UUID NOT NULL,
    deferred_revenue_account_id UUID NOT NULL,
    ticket_income_account_id UUID NOT NULL,
    fund_id UUID NOT NULL,
    department_id UUID,
    source_amount NUMERIC(20,4) NOT NULL,
    source_currency TEXT NOT NULL,
    functional_currency TEXT NOT NULL,
    exchange_rate NUMERIC(20,10) NOT NULL,
    exchange_rate_id UUID,
    functional_amount NUMERIC(20,4) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT accounting_event_ticket_snapshots_mapping_version_chk CHECK (mapping_version > 0),
    CONSTRAINT accounting_event_ticket_snapshots_source_currency_chk CHECK (source_currency IN ('UGX','USD')),
    CONSTRAINT accounting_event_ticket_snapshots_functional_currency_chk CHECK (functional_currency IN ('UGX','USD')),
    CONSTRAINT accounting_event_ticket_snapshots_source_amount_chk CHECK (
        source_amount > 0 AND source_amount::TEXT NOT IN ('NaN','Infinity','-Infinity')
        AND ((source_currency = 'UGX' AND source_amount = pg_catalog.trunc(source_amount))
          OR (source_currency = 'USD' AND source_amount = pg_catalog.round(source_amount, 2)))
    ),
    CONSTRAINT accounting_event_ticket_snapshots_rate_chk CHECK (
        exchange_rate > 0 AND exchange_rate::TEXT NOT IN ('NaN','Infinity','-Infinity')
        AND exchange_rate = pg_catalog.round(exchange_rate, 10)
        AND (
            (source_currency = functional_currency AND exchange_rate = 1 AND exchange_rate_id IS NULL)
            OR (source_currency <> functional_currency AND exchange_rate_id IS NOT NULL)
        )
    ),
    CONSTRAINT accounting_event_ticket_snapshots_functional_amount_chk CHECK (
        functional_amount > 0 AND functional_amount::TEXT NOT IN ('NaN','Infinity','-Infinity')
        AND ((functional_currency = 'UGX' AND functional_amount = pg_catalog.trunc(functional_amount))
          OR (functional_currency = 'USD' AND functional_amount = pg_catalog.round(functional_amount, 2)))
    ),
    CONSTRAINT accounting_event_ticket_snapshots_church_transaction_fk
        FOREIGN KEY (church_id, transaction_id)
        REFERENCES public.transactions(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_snapshots_church_order_fk
        FOREIGN KEY (church_id, order_id)
        REFERENCES public.event_ticket_orders(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_snapshots_source_event_fk
        FOREIGN KEY (church_id, payment_source_event_id)
        REFERENCES public.accounting_source_events(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_snapshots_clearing_fk
        FOREIGN KEY (church_id, clearing_account_id)
        REFERENCES public.accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_snapshots_deferred_fk
        FOREIGN KEY (church_id, deferred_revenue_account_id)
        REFERENCES public.accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_snapshots_income_fk
        FOREIGN KEY (church_id, ticket_income_account_id)
        REFERENCES public.accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_snapshots_fund_fk
        FOREIGN KEY (church_id, fund_id)
        REFERENCES public.accounting_funds(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_snapshots_department_fk
        FOREIGN KEY (church_id, department_id)
        REFERENCES public.accounting_departments(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT accounting_event_ticket_snapshots_exchange_rate_fk
        FOREIGN KEY (church_id, exchange_rate_id)
        REFERENCES public.accounting_exchange_rates(church_id, id) ON DELETE RESTRICT
);
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots FORCE ROW LEVEL SECURITY;
CREATE POLICY accounting_event_ticket_snapshots_financial_read
ON public.accounting_event_ticket_accounting_snapshots
FOR SELECT TO authenticated
USING (public.has_church_financial_permission(church_id, 'accounting.journals.read'));
REVOKE ALL ON TABLE public.accounting_event_ticket_accounting_snapshots FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_accounting_snapshots TO authenticated, service_role;
CREATE TRIGGER accounting_event_ticket_snapshots_immutable_trg
BEFORE UPDATE OR DELETE ON public.accounting_event_ticket_accounting_snapshots
FOR EACH ROW EXECUTE FUNCTION public.accounting_prevent_audit_mutation();
CREATE TRIGGER accounting_event_ticket_snapshots_no_truncate_trg
BEFORE TRUNCATE ON public.accounting_event_ticket_accounting_snapshots
FOR EACH STATEMENT EXECUTE FUNCTION public.accounting_prevent_ledger_truncate();

-- Delivery must be explicitly confirmed by an event manager. Passage of the
-- event date alone never recognizes income.
CREATE TABLE public.event_ticket_delivery_confirmations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id UUID NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    event_id UUID NOT NULL UNIQUE REFERENCES public.events(id) ON DELETE RESTRICT,
    confirmed_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    confirmed_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    reason TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_delivery_confirmations_reason_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(reason)) BETWEEN 10 AND 500),
    CONSTRAINT event_ticket_delivery_confirmations_church_event_uk UNIQUE (church_id, event_id)
);
ALTER TABLE public.event_ticket_delivery_confirmations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.event_ticket_delivery_confirmations FORCE ROW LEVEL SECURITY;
CREATE POLICY event_ticket_delivery_confirmations_manager_or_finance_read
ON public.event_ticket_delivery_confirmations
FOR SELECT TO authenticated
USING (
    public.can_manage_event(event_id)
    OR public.has_church_financial_permission(church_id, 'accounting.journals.read')
);
REVOKE ALL ON TABLE public.event_ticket_delivery_confirmations FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.event_ticket_delivery_confirmations TO authenticated, service_role;
CREATE TRIGGER event_ticket_delivery_confirmations_immutable_trg
BEFORE UPDATE OR DELETE ON public.event_ticket_delivery_confirmations
FOR EACH ROW EXECUTE FUNCTION public.accounting_prevent_audit_mutation();
CREATE TRIGGER event_ticket_delivery_confirmations_no_truncate_trg
BEFORE TRUNCATE ON public.event_ticket_delivery_confirmations
FOR EACH STATEMENT EXECUTE FUNCTION public.accounting_prevent_ledger_truncate();

-- Finance-authorized mapping configuration. The existing journals.create
-- permission is reused because it is present in the installed accounting ACL.
CREATE FUNCTION public.accounting_set_event_ticket_mapping(
    p_church_id UUID,
    p_clearing_account_id UUID,
    p_deferred_revenue_account_id UUID,
    p_ticket_income_account_id UUID,
    p_fund_id UUID,
    p_department_id UUID DEFAULT NULL
)
RETURNS JSONB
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
$function$;
REVOKE ALL ON FUNCTION public.accounting_set_event_ticket_mapping(UUID,UUID,UUID,UUID,UUID,UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_set_event_ticket_mapping(UUID,UUID,UUID,UUID,UUID,UUID) TO authenticated;

-- Internal helper: builds a submitted journal using the existing central line
-- replacement engine. The journal remains subject to normal approval/posting.
CREATE FUNCTION public.accounting_event_ticket_create_journal(
    p_church_id UUID,
    p_source_event_id UUID,
    p_journal_date DATE,
    p_functional_currency TEXT,
    p_amount NUMERIC,
    p_source_type TEXT,
    p_debit_account_id UUID,
    p_credit_account_id UUID,
    p_fund_id UUID,
    p_department_id UUID,
    p_description TEXT,
    p_debit_description TEXT,
    p_credit_description TEXT
)
RETURNS JSONB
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
$function$;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_create_journal(UUID,UUID,DATE,TEXT,NUMERIC,TEXT,UUID,UUID,UUID,UUID,TEXT,TEXT,TEXT) FROM PUBLIC, anon, authenticated, service_role;

-- Internal helper: recognize deferred ticket revenue only when (a) an event
-- manager has explicitly confirmed delivery and (b) the receipt journal is
-- already posted. It reuses the exact payment-time account/rate snapshot.
CREATE FUNCTION public.accounting_event_ticket_try_recognize_order(p_transaction_id UUID)
RETURNS JSONB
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
$function$;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_try_recognize_order(UUID) FROM PUBLIC, anon, authenticated, service_role;

-- Trusted server-only Pesapal accounting processor. The receipt is recorded as
-- a liability: DR Pesapal clearing / CR Deferred ticket revenue.
CREATE FUNCTION public.accounting_process_event_ticket_transaction(p_transaction_id UUID)
RETURNS JSONB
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
           o.amount, o.currency_code, o.payment_status, o.ticket_status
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
        source_event_at, status, source_reference, source_amount, source_currency
    ) VALUES (
        v_tx.church_id, 'pesapal_transaction', p_transaction_id, v_event_type,
        v_event_at, 'requires_review', v_tx.merchant_reference,
        v_tx.amount, v_tx.currency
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
                    source_currency, error_message, processed_at
                ) VALUES (
                    v_tx.church_id, 'pesapal_transaction', p_transaction_id,
                    'ticket_payment_completed', v_tx.pesapal_completed_at,