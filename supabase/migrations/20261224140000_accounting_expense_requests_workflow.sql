-- BelieversMeet Accounting — Expense Requests V1.
-- Source-document workflow only: approval does not create a journal, payment,
-- reimbursement, or settlement. Settlement and supplier bills are separate tranches.
-- Forward-only migration; review and test on disposable PostgreSQL before rollout.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
DECLARE
    v_required RECORD;
    v_action_definition text;
    v_entity_definition text;
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Expense Requests V1 migration must run as postgres.';
    END IF;

    IF pg_catalog.to_regprocedure('public.has_church_financial_permission(uuid,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.assert_church_accounting_permission(uuid,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_set_updated_at()') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_prevent_audit_mutation()') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_currency_minor_unit(text)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_select_approved_exchange_rate(uuid,text,text,date,text)') IS NULL THEN
        RAISE EXCEPTION 'Expense Requests V1 requires the Accounting permission, audit, currency precision and approved FX-rate helpers.';
    END IF;

    IF pg_catalog.to_regclass('public.accounting_settings') IS NULL
       OR pg_catalog.to_regclass('public.accounting_accounts') IS NULL
       OR pg_catalog.to_regclass('public.accounting_funds') IS NULL
       OR pg_catalog.to_regclass('public.accounting_departments') IS NULL
       OR pg_catalog.to_regclass('public.accounting_church_currencies') IS NULL
       OR pg_catalog.to_regclass('public.accounting_exchange_rates') IS NULL
       OR pg_catalog.to_regclass('public.accounting_currency_catalog') IS NULL
       OR pg_catalog.to_regclass('public.accounting_audit_log') IS NULL
       OR pg_catalog.to_regclass('public.church_financial_roles') IS NULL
       OR pg_catalog.to_regclass('public.church_financial_role_permissions') IS NULL THEN
        RAISE EXCEPTION 'Expense Requests V1 prerequisites are missing; replay the canonical Accounting and multicurrency foundations first.';
    END IF;

    FOR v_required IN
        SELECT * FROM (VALUES
            ('accounting_accounts','currency_code'),
            ('accounting_accounts','account_type'),
            ('accounting_accounts','allow_direct_posting'),
            ('accounting_accounts','is_active'),
            ('accounting_settings','functional_currency'),
            ('accounting_settings','setup_completed_at'),
            ('accounting_church_currencies','currency_code'),
            ('accounting_church_currencies','is_enabled'),
            ('accounting_exchange_rates','rate_value'),
            ('accounting_exchange_rates','effective_date'),
            ('accounting_exchange_rates','status'),
            ('accounting_audit_log','action'),
            ('accounting_audit_log','entity_type'),
            ('accounting_audit_log','actor_user_id')
        ) AS required(table_name,column_name)
    LOOP
        IF NOT EXISTS (
            SELECT 1 FROM information_schema.columns c
            WHERE c.table_schema='public'
              AND c.table_name=v_required.table_name
              AND c.column_name=v_required.column_name
        ) THEN
            RAISE EXCEPTION 'Expense Requests V1 prerequisite column public.%.% is missing.',
                v_required.table_name,v_required.column_name;
        END IF;
    END LOOP;

    IF pg_catalog.to_regclass('public.accounting_expense_requests') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_expense_request_decisions') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_expense_request_resolve_snapshot(uuid,date,numeric,text,uuid,uuid,uuid)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_create_expense_request(uuid,date,text,text,numeric,text,uuid,uuid,uuid)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_update_expense_request(uuid,date,text,text,numeric,text,uuid,uuid,uuid)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_submit_expense_request(uuid)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_approve_expense_request(uuid)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_return_expense_request(uuid,text)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_reject_expense_request(uuid,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Expense Requests V1 table or function names already exist; inspect migration provenance before proceeding.';
    END IF;

    -- Fail closed unless the existing seed grants the expected role boundaries.
    IF EXISTS (
        SELECT 1
        FROM (VALUES
            ('finance_administrator','accounting.expenses.read'),
            ('finance_administrator','accounting.expenses.create'),
            ('finance_administrator','accounting.expenses.submit'),
            ('finance_administrator','accounting.expenses.approve'),
            ('accountant','accounting.expenses.read'),
            ('accountant','accounting.expenses.create'),
            ('accountant','accounting.expenses.submit'),
            ('financial_approver','accounting.expenses.read'),
            ('financial_approver','accounting.expenses.approve'),
            ('treasurer','accounting.expenses.read'),
            ('treasurer','accounting.expenses.approve'),
            ('financial_viewer','accounting.expenses.read'),
            ('budget_manager','accounting.expenses.read')
        ) AS expected(role_code,permission_key)
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.church_financial_roles r
            JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
            WHERE r.role_code=expected.role_code
              AND r.is_active IS TRUE
              AND rp.permission_key=expected.permission_key
        )
    ) THEN
        RAISE EXCEPTION 'Expense Requests V1 role permission seed differs from the audited role matrix; do not silently repair it in this workflow migration.';
    END IF;

    SELECT pg_catalog.pg_get_constraintdef(c.oid)
      INTO v_action_definition
      FROM pg_catalog.pg_constraint c
     WHERE c.conrelid='public.accounting_audit_log'::regclass
       AND c.conname='accounting_audit_log_action_chk'
       AND c.contype='c';

    SELECT pg_catalog.pg_get_constraintdef(c.oid)
      INTO v_entity_definition
      FROM pg_catalog.pg_constraint c
     WHERE c.conrelid='public.accounting_audit_log'::regclass
       AND c.conname='accounting_audit_log_entity_chk'
       AND c.contype='c';

    IF v_action_definition IS NULL OR v_entity_definition IS NULL
       OR pg_catalog.strpos(v_action_definition,pg_catalog.quote_literal('journal_created'))=0
       OR pg_catalog.strpos(v_action_definition,pg_catalog.quote_literal('reconciliation_completed'))=0
       OR pg_catalog.strpos(v_action_definition,pg_catalog.quote_literal('accounting_period_closed'))=0
       OR pg_catalog.strpos(v_action_definition,pg_catalog.quote_literal('native_multicurrency_journals_enabled'))=0
       OR pg_catalog.strpos(v_entity_definition,pg_catalog.quote_literal('journal'))=0
       OR pg_catalog.strpos(v_entity_definition,pg_catalog.quote_literal('budget'))=0
       OR pg_catalog.strpos(v_entity_definition,pg_catalog.quote_literal('fiscal_year_close'))=0 THEN
        RAISE EXCEPTION 'Expense Requests V1 found an unexpected Accounting audit vocabulary. Inspect and reconcile it before extending.';
    END IF;

    IF pg_catalog.strpos(v_action_definition,pg_catalog.quote_literal('expense_request_created'))>0
       OR pg_catalog.strpos(v_entity_definition,pg_catalog.quote_literal('expense_request'))>0 THEN
        RAISE EXCEPTION 'Expense Request audit values already exist; inspect schema history before replaying this migration.';
    END IF;
END;
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. Church-scoped source document and immutable decision history
-- ---------------------------------------------------------------------------
CREATE TABLE public.accounting_expense_requests (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    request_reference text NOT NULL,
    expense_date date NOT NULL,
    payee_name text NOT NULL,
    description text NOT NULL,
    amount numeric(20,4) NOT NULL,
    currency_code text NOT NULL,
    functional_currency text NOT NULL,
    functional_amount numeric(20,4) NOT NULL,
    exchange_rate_id uuid,
    exchange_rate numeric(28,12) NOT NULL DEFAULT 1,
    exchange_rate_effective_date date,
    expense_account_id uuid NOT NULL,
    fund_id uuid NOT NULL,
    department_id uuid,
    status text NOT NULL DEFAULT 'draft',
    created_by uuid NOT NULL,
    updated_by uuid NOT NULL,
    submitted_by uuid,
    submitted_at timestamptz,
    approved_by uuid,
    approved_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT accounting_expense_requests_church_fk
        FOREIGN KEY (church_id) REFERENCES public.churches(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_church_id_id_uq
        UNIQUE (church_id,id),
    CONSTRAINT accounting_expense_requests_reference_uq
        UNIQUE (church_id,request_reference),
    CONSTRAINT accounting_expense_requests_currency_fk
        FOREIGN KEY (church_id,currency_code)
        REFERENCES public.accounting_church_currencies(church_id,currency_code) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_functional_currency_fk
        FOREIGN KEY (church_id,functional_currency)
        REFERENCES public.accounting_church_currencies(church_id,currency_code) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_account_currency_fk
        FOREIGN KEY (church_id,expense_account_id,functional_currency)
        REFERENCES public.accounting_accounts(church_id,id,currency_code) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_fund_fk
        FOREIGN KEY (church_id,fund_id)
        REFERENCES public.accounting_funds(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_department_fk
        FOREIGN KEY (church_id,department_id)
        REFERENCES public.accounting_departments(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_exchange_rate_fk
        FOREIGN KEY (church_id,exchange_rate_id)
        REFERENCES public.accounting_exchange_rates(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_created_by_fk
        FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_updated_by_fk
        FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_submitted_by_fk
        FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_approved_by_fk
        FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_requests_reference_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(request_reference)) BETWEEN 8 AND 64),
    CONSTRAINT accounting_expense_requests_payee_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(payee_name)) BETWEEN 2 AND 160),
    CONSTRAINT accounting_expense_requests_description_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(description)) BETWEEN 10 AND 1000),
    CONSTRAINT accounting_expense_requests_amount_chk
        CHECK (
            amount > 0
            AND amount::text NOT IN ('NaN','Infinity','-Infinity')
            AND functional_amount > 0
            AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity')
        ),
    CONSTRAINT accounting_expense_requests_rate_chk
        CHECK (
            exchange_rate > 0
            AND exchange_rate::text NOT IN ('NaN','Infinity','-Infinity')
            AND (
                (currency_code=functional_currency
                 AND exchange_rate_id IS NULL
                 AND exchange_rate=1
                 AND exchange_rate_effective_date IS NULL)
                OR
                (currency_code<>functional_currency
                 AND exchange_rate_id IS NOT NULL
                 AND exchange_rate_effective_date IS NOT NULL)
            )
        ),
    CONSTRAINT accounting_expense_requests_status_chk
        CHECK (status IN ('draft','submitted','returned','rejected','approved')),
    CONSTRAINT accounting_expense_requests_submission_chk
        CHECK (
            (status='draft' AND submitted_by IS NULL AND submitted_at IS NULL
                            AND approved_by IS NULL AND approved_at IS NULL)
            OR
            (status IN ('submitted','returned','rejected')
                AND submitted_by IS NOT NULL AND submitted_at IS NOT NULL
                AND approved_by IS NULL AND approved_at IS NULL)
            OR
            (status='approved'
                AND submitted_by IS NOT NULL AND submitted_at IS NOT NULL
                AND approved_by IS NOT NULL AND approved_at IS NOT NULL
                AND approved_by IS DISTINCT FROM created_by
                AND approved_by IS DISTINCT FROM submitted_by)
        )
);

CREATE INDEX accounting_expense_requests_church_status_date_idx
    ON public.accounting_expense_requests(church_id,status,expense_date DESC,created_at DESC);
CREATE INDEX accounting_expense_requests_creator_idx
    ON public.accounting_expense_requests(church_id,created_by,created_at DESC);
CREATE INDEX accounting_expense_requests_submitter_idx
    ON public.accounting_expense_requests(church_id,submitted_by,submitted_at DESC)
    WHERE submitted_by IS NOT NULL;

CREATE TABLE public.accounting_expense_request_decisions (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    expense_request_id uuid NOT NULL,
    actor_user_id uuid NOT NULL,
    action text NOT NULL,
    from_status text,
    to_status text NOT NULL,
    reason text,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT accounting_expense_request_decisions_request_fk
        FOREIGN KEY (church_id,expense_request_id)
        REFERENCES public.accounting_expense_requests(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_expense_request_decisions_action_chk
        CHECK (action IN ('created','updated','submitted','approved','returned','rejected')),
    CONSTRAINT accounting_expense_request_decisions_from_status_chk
        CHECK (from_status IS NULL OR from_status IN ('draft','submitted','returned')),
    CONSTRAINT accounting_expense_request_decisions_to_status_chk
        CHECK (to_status IN ('draft','submitted','returned','rejected','approved')),
    CONSTRAINT accounting_expense_request_decisions_reason_chk
        CHECK (
            (action IN ('returned','rejected')
                AND pg_catalog.length(pg_catalog.btrim(COALESCE(reason,''))) BETWEEN 10 AND 500)
            OR
            (action NOT IN ('returned','rejected') AND (reason IS NULL OR pg_catalog.length(reason)<=500))
        ),
    CONSTRAINT accounting_expense_request_decisions_metadata_chk
        CHECK (pg_catalog.jsonb_typeof(metadata)='object')
);

CREATE INDEX accounting_expense_request_decisions_history_idx
    ON public.accounting_expense_request_decisions(church_id,expense_request_id,created_at,id);

ALTER TABLE public.accounting_expense_requests OWNER TO postgres;
ALTER TABLE public.accounting_expense_request_decisions OWNER TO postgres;

-- Request rows are editable only through the secure RPC contract. Decision
-- history is append-only, including protection against TRUNCATE.
CREATE TRIGGER accounting_expense_requests_updated_at_trg
    BEFORE UPDATE ON public.accounting_expense_requests
    FOR EACH ROW EXECUTE FUNCTION public.accounting_set_updated_at();

CREATE TRIGGER accounting_expense_request_decisions_append_only_trg
    BEFORE UPDATE OR DELETE ON public.accounting_expense_request_decisions
    FOR EACH ROW EXECUTE FUNCTION public.accounting_prevent_audit_mutation();

CREATE TRIGGER accounting_expense_request_decisions_no_truncate_trg
    BEFORE TRUNCATE ON public.accounting_expense_request_decisions
    FOR EACH STATEMENT EXECUTE FUNCTION public.accounting_prevent_audit_mutation();

CREATE FUNCTION public.accounting_guard_expense_request_transition()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
BEGIN
    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.request_reference IS DISTINCT FROM OLD.request_reference
       OR NEW.created_by IS DISTINCT FROM OLD.created_by
       OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Expense request identity and original creator are immutable.'
            USING ERRCODE='55000';
    END IF;

    IF OLD.status IN ('approved','rejected') THEN
        RAISE EXCEPTION 'Approved or rejected expense requests are immutable.'
            USING ERRCODE='55000';
    END IF;

    IF OLD.status='draft' AND NEW.status NOT IN ('draft','submitted') THEN
        RAISE EXCEPTION 'A draft expense request may only remain a draft or be submitted.'
            USING ERRCODE='55000';
    ELSIF OLD.status='returned' AND NEW.status NOT IN ('returned','submitted') THEN
        RAISE EXCEPTION 'A returned expense request may only remain returned or be resubmitted.'
            USING ERRCODE='55000';
    ELSIF OLD.status='submitted' AND NEW.status NOT IN ('submitted','approved','returned','rejected') THEN
        RAISE EXCEPTION 'A submitted expense request must be independently approved, returned or rejected.'
            USING ERRCODE='55000';
    END IF;

    IF NEW.status IS DISTINCT FROM OLD.status AND v_actor IS NULL THEN
        RAISE EXCEPTION 'An authenticated actor is required for expense request state transitions.'
            USING ERRCODE='42501';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE FUNCTION public.accounting_guard_expense_request_review_separation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
BEGIN
    IF OLD.status='submitted' AND NEW.status IN ('approved','returned','rejected') THEN
        IF v_actor IS NULL
           OR OLD.created_by IS NULL
           OR OLD.submitted_by IS NULL
           OR v_actor=OLD.created_by
           OR v_actor=OLD.submitted_by THEN
            RAISE EXCEPTION 'The original expense requester and submitter cannot review their own expense request.'
                USING ERRCODE='42501';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.accounting_guard_expense_request_transition() OWNER TO postgres;
ALTER FUNCTION public.accounting_guard_expense_request_review_separation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_expense_request_transition()
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_guard_expense_request_review_separation()
    FROM PUBLIC,anon,authenticated,service_role;

CREATE TRIGGER accounting_expense_requests_transition_guard_trg
    BEFORE UPDATE ON public.accounting_expense_requests
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_expense_request_transition();

CREATE TRIGGER accounting_expense_requests_independent_review_guard_trg
    BEFORE UPDATE OF status ON public.accounting_expense_requests
    FOR EACH ROW
    WHEN (OLD.status='submitted' AND NEW.status IN ('approved','returned','rejected'))
    EXECUTE FUNCTION public.accounting_guard_expense_request_review_separation();

-- ---------------------------------------------------------------------------
-- 2. Server-side validation and functional-currency snapshot
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.accounting_expense_request_resolve_snapshot(
    p_church_id uuid,
    p_expense_date date,
    p_amount numeric,
    p_currency_code text,
    p_expense_account_id uuid,
    p_fund_id uuid,
    p_department_id uuid
)
RETURNS TABLE (
    functional_currency text,
    exchange_rate_id uuid,
    exchange_rate numeric,
    exchange_rate_effective_date date,
    functional_amount numeric
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_currency text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_currency_code,'')));
    v_functional_currency text;
    v_amount_minor smallint;
    v_functional_minor smallint;
    v_enabled boolean;
    v_account_type text;
    v_account_currency text;
    v_account_active boolean;
    v_direct_posting boolean;
    v_fund_active boolean;
    v_department_active boolean;
    v_rate_id uuid;
    v_rate numeric(28,12);
    v_rate_date date;
    v_functional_amount numeric(20,4);
BEGIN
    IF p_church_id IS NULL OR p_expense_date IS NULL
       OR p_amount IS NULL OR p_currency_code IS NULL
       OR p_expense_account_id IS NULL OR p_fund_id IS NULL THEN
        RAISE EXCEPTION 'Church, date, amount, currency, expense account and fund are required.'
            USING ERRCODE='22023';
    END IF;

    IF p_amount<=0 OR p_amount::text IN ('NaN','Infinity','-Infinity') THEN
        RAISE EXCEPTION 'Expense amount must be a finite positive number.'
            USING ERRCODE='22023';
    END IF;

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id=p_church_id
       AND s.setup_completed_at IS NOT NULL
     FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church Accounting must be initialized before an expense request can be created.'
            USING ERRCODE='55000';
    END IF;

    v_amount_minor := public.accounting_currency_minor_unit(v_currency);
    v_functional_minor := public.accounting_currency_minor_unit(v_functional_currency);
    IF p_amount<>pg_catalog.round(p_amount,v_amount_minor) THEN
        RAISE EXCEPTION 'Expense amount exceeds the ISO minor-unit precision for %.',v_currency
            USING ERRCODE='22023';
    END IF;

    SELECT cc.is_enabled
      INTO v_enabled
      FROM public.accounting_church_currencies cc
     WHERE cc.church_id=p_church_id
       AND cc.currency_code=v_currency
     FOR SHARE;
    IF NOT FOUND OR v_enabled IS NOT TRUE THEN
        RAISE EXCEPTION 'Currency % is not enabled for this church.',v_currency
            USING ERRCODE='23514';
    END IF;

    SELECT a.account_type,a.currency_code,a.is_active,a.allow_direct_posting
      INTO v_account_type,v_account_currency,v_account_active,v_direct_posting
      FROM public.accounting_accounts a
     WHERE a.church_id=p_church_id
       AND a.id=p_expense_account_id
     FOR SHARE;
    IF NOT FOUND
       OR v_account_type IS DISTINCT FROM 'expense'
       OR v_account_currency IS DISTINCT FROM v_functional_currency
       OR v_account_active IS NOT TRUE
       OR v_direct_posting IS NOT TRUE THEN
        RAISE EXCEPTION 'Expense requests require an active, direct-posting expense account in the same church and functional currency.'
            USING ERRCODE='23514';
    END IF;

    SELECT f.is_active
      INTO v_fund_active
      FROM public.accounting_funds f
     WHERE f.church_id=p_church_id AND f.id=p_fund_id
     FOR SHARE;
    IF NOT FOUND OR v_fund_active IS NOT TRUE THEN
        RAISE EXCEPTION 'Expense requests require an active fund belonging to the same church.'
            USING ERRCODE='23514';
    END IF;

    IF p_department_id IS NOT NULL THEN
        SELECT d.is_active
          INTO v_department_active
          FROM public.accounting_departments d
         WHERE d.church_id=p_church_id AND d.id=p_department_id
         FOR SHARE;
        IF NOT FOUND OR v_department_active IS NOT TRUE THEN
            RAISE EXCEPTION 'Expense request department must be active and belong to the same church.'
                USING ERRCODE='23514';
        END IF;
    END IF;

    IF v_currency=v_functional_currency THEN
        v_rate_id:=NULL;
        v_rate:=1;
        v_rate_date:=NULL;
        v_functional_amount:=pg_catalog.round(p_amount,v_functional_minor);
    ELSE
        SELECT r.rate_id,r.rate_value,r.effective_date
          INTO v_rate_id,v_rate,v_rate_date
          FROM public.accounting_select_approved_exchange_rate(
              p_church_id,v_currency,v_functional_currency,p_expense_date,'spot'
          ) r;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'No approved spot exchange rate from % to % exists on or before the expense date %.',
                v_currency,v_functional_currency,p_expense_date
                USING ERRCODE='23514';
        END IF;
        v_functional_amount:=pg_catalog.round(p_amount*v_rate,v_functional_minor);
    END IF;

    IF v_functional_amount<=0
       OR v_functional_amount::text IN ('NaN','Infinity','-Infinity') THEN
        RAISE EXCEPTION 'Calculated functional-currency expense amount is invalid.'
            USING ERRCODE='22023';
    END IF;

    RETURN QUERY SELECT
        v_functional_currency,v_rate_id,v_rate,v_rate_date,v_functional_amount;
END;
$function$;

-- ---------------------------------------------------------------------------
-- 3. Create and update draft/returned requests
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.accounting_create_expense_request(
    p_church_id uuid,
    p_expense_date date,
    p_payee_name text,
    p_description text,
    p_amount numeric,
    p_currency_code text,
    p_expense_account_id uuid,
    p_fund_id uuid,
    p_department_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_snapshot record;
    v_id uuid;
    v_reference text;
    v_currency text:=pg_catalog.upper(pg_catalog.btrim(COALESCE(p_currency_code,'')));
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_payee_name,''))) NOT BETWEEN 2 AND 160
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_description,''))) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'Payee must be 2–160 characters and description 10–1000 characters.'
            USING ERRCODE='22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.expenses.create');

    SELECT * INTO v_snapshot
      FROM public.accounting_expense_request_resolve_snapshot(
          p_church_id,p_expense_date,p_amount,v_currency,
          p_expense_account_id,p_fund_id,p_department_id
      );

    v_id:=pg_catalog.gen_random_uuid();
    v_reference:='EXP-'||pg_catalog.to_char(p_expense_date,'YYYYMMDD')||'-'||
        pg_catalog.upper(pg_catalog.substr(pg_catalog.replace(v_id::text,'-',''),1,8));

    INSERT INTO public.accounting_expense_requests(
        id,church_id,request_reference,expense_date,payee_name,description,
        amount,currency_code,functional_currency,functional_amount,
        exchange_rate_id,exchange_rate,exchange_rate_effective_date,
        expense_account_id,fund_id,department_id,status,created_by,updated_by
    ) VALUES (
        v_id,p_church_id,v_reference,p_expense_date,pg_catalog.btrim(p_payee_name),
        pg_catalog.btrim(p_description),p_amount,v_currency,
        v_snapshot.functional_currency,v_snapshot.functional_amount,
        v_snapshot.exchange_rate_id,v_snapshot.exchange_rate,
        v_snapshot.exchange_rate_effective_date,p_expense_account_id,p_fund_id,
        p_department_id,'draft',v_actor,v_actor
    );

    INSERT INTO public.accounting_expense_request_decisions(
        church_id,expense_request_id,actor_user_id,action,from_status,to_status,metadata
    ) VALUES (
        p_church_id,v_id,v_actor,'created',NULL,'draft',
        pg_catalog.jsonb_build_object(
            'amount',p_amount,'currency_code',v_currency,
            'functional_amount',v_snapshot.functional_amount,
            'functional_currency',v_snapshot.functional_currency
        )
    );

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        p_church_id,v_actor,'expense_request_created','expense_request',v_id,
        'Expense request draft created.',
        pg_catalog.jsonb_build_object(
            'request_reference',v_reference,'amount',p_amount,'currency_code',v_currency,
            'functional_amount',v_snapshot.functional_amount,
            'functional_currency',v_snapshot.functional_currency
        )
    );
    RETURN v_id;
END;
$function$;

CREATE FUNCTION public.accounting_update_expense_request(
    p_expense_request_id uuid,
    p_expense_date date,
    p_payee_name text,
    p_description text,
    p_amount numeric,
    p_currency_code text,
    p_expense_account_id uuid,
    p_fund_id uuid,
    p_department_id uuid DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_church_id uuid;
    v_status text;
    v_created_by uuid;
    v_snapshot record;
    v_currency text:=pg_catalog.upper(pg_catalog.btrim(COALESCE(p_currency_code,'')));
BEGIN
    IF v_actor IS NULL OR p_expense_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and expense request are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_payee_name,''))) NOT BETWEEN 2 AND 160
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_description,''))) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'Payee must be 2–160 characters and description 10–1000 characters.'
            USING ERRCODE='22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_expense_requests r
     WHERE r.id=p_expense_request_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Expense request was not found.' USING ERRCODE='P0002';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.expenses.create');

    SELECT r.status,r.created_by
      INTO v_status,v_created_by
      FROM public.accounting_expense_requests r
     WHERE r.church_id=v_church_id AND r.id=p_expense_request_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Expense request was not found.' USING ERRCODE='P0002';
    END IF;
    IF v_created_by IS DISTINCT FROM v_actor THEN
        RAISE EXCEPTION 'Only the original expense request creator may edit this draft or returned request.'
            USING ERRCODE='42501';
    END IF;
    IF v_status NOT IN ('draft','returned') THEN
        RAISE EXCEPTION 'Only draft or returned expense requests may be edited.' USING ERRCODE='55000';
    END IF;

    SELECT * INTO v_snapshot
      FROM public.accounting_expense_request_resolve_snapshot(
          v_church_id,p_expense_date,p_amount,v_currency,
          p_expense_account_id,p_fund_id,p_department_id
      );

    UPDATE public.accounting_expense_requests
       SET expense_date=p_expense_date,
           payee_name=pg_catalog.btrim(p_payee_name),
           description=pg_catalog.btrim(p_description),
           amount=p_amount,
           currency_code=v_currency,
           functional_currency=v_snapshot.functional_currency,
           functional_amount=v_snapshot.functional_amount,
           exchange_rate_id=v_snapshot.exchange_rate_id,
           exchange_rate=v_snapshot.exchange_rate,
           exchange_rate_effective_date=v_snapshot.exchange_rate_effective_date,
           expense_account_id=p_expense_account_id,
           fund_id=p_fund_id,
           department_id=p_department_id,
           updated_by=v_actor
     WHERE church_id=v_church_id AND id=p_expense_request_id;

    INSERT INTO public.accounting_expense_request_decisions(
        church_id,expense_request_id,actor_user_id,action,from_status,to_status,metadata
    ) VALUES (
        v_church_id,p_expense_request_id,v_actor,'updated',v_status,v_status,
        pg_catalog.jsonb_build_object(
            'amount',p_amount,'currency_code',v_currency,
            'functional_amount',v_snapshot.functional_amount,
            'functional_currency',v_snapshot.functional_currency
        )
    );

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        v_church_id,v_actor,'expense_request_updated','expense_request',p_expense_request_id,
        'Expense request draft details updated.',
        pg_catalog.jsonb_build_object('amount',p_amount,'currency_code',v_currency)
    );
END;
$function$;

-- ---------------------------------------------------------------------------
-- 4. Submit and independently review
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.accounting_submit_expense_request(p_expense_request_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_church_id uuid;
    v_status text;
    v_snapshot record;
    v_row record;
BEGIN
    IF v_actor IS NULL OR p_expense_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and expense request are required.' USING ERRCODE='42501';
    END IF;
    SELECT r.church_id INTO v_church_id
      FROM public.accounting_expense_requests r
     WHERE r.id=p_expense_request_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Expense request was not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.expenses.submit');

    SELECT r.* INTO v_row
      FROM public.accounting_expense_requests r
     WHERE r.church_id=v_church_id AND r.id=p_expense_request_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Expense request was not found.' USING ERRCODE='P0002';
    END IF;
    v_status:=v_row.status;
    IF v_status NOT IN ('draft','returned') THEN
        RAISE EXCEPTION 'Only draft or returned expense requests may be submitted.' USING ERRCODE='55000';
    END IF;

    SELECT * INTO v_snapshot
      FROM public.accounting_expense_request_resolve_snapshot(
          v_church_id,v_row.expense_date,v_row.amount,v_row.currency_code,
          v_row.expense_account_id,v_row.fund_id,v_row.department_id
      );

    UPDATE public.accounting_expense_requests
       SET status='submitted',
           submitted_by=v_actor,
           submitted_at=pg_catalog.clock_timestamp(),
           approved_by=NULL,
           approved_at=NULL,
           functional_currency=v_snapshot.functional_currency,
           functional_amount=v_snapshot.functional_amount,
           exchange_rate_id=v_snapshot.exchange_rate_id,
           exchange_rate=v_snapshot.exchange_rate,
           exchange_rate_effective_date=v_snapshot.exchange_rate_effective_date,
           updated_by=v_actor
     WHERE church_id=v_church_id AND id=p_expense_request_id;

    INSERT INTO public.accounting_expense_request_decisions(
        church_id,expense_request_id,actor_user_id,action,from_status,to_status,metadata
    ) VALUES (
        v_church_id,p_expense_request_id,v_actor,'submitted',v_status,'submitted',
        pg_catalog.jsonb_build_object(
            'functional_amount',v_snapshot.functional_amount,
            'functional_currency',v_snapshot.functional_currency,
            'exchange_rate_id',v_snapshot.exchange_rate_id
        )
    );

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        v_church_id,v_actor,'expense_request_submitted','expense_request',p_expense_request_id,
        'Expense request submitted for independent review.',
        pg_catalog.jsonb_build_object('from_status',v_status)
    );
END;
$function$;

CREATE FUNCTION public.accounting_expense_request_review_decision(
    p_expense_request_id uuid,
    p_to_status text,
    p_reason text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_church_id uuid;
    v_status text;
    v_created_by uuid;
    v_submitted_by uuid;
    v_action text;
    v_audit_action text;
BEGIN
    IF v_actor IS NULL OR p_expense_request_id IS NULL OR p_to_status IS NULL
       OR p_to_status NOT IN ('returned','rejected') THEN
        RAISE EXCEPTION 'Authentication, expense request, and a valid review decision are required.'
            USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A review reason of 10 to 500 characters is required.'
            USING ERRCODE='22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_expense_requests r
     WHERE r.id=p_expense_request_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Expense request was not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.expenses.approve');

    SELECT r.status,r.created_by,r.submitted_by
      INTO v_status,v_created_by,v_submitted_by
      FROM public.accounting_expense_requests r
     WHERE r.church_id=v_church_id AND r.id=p_expense_request_id
     FOR UPDATE;
    IF NOT FOUND OR v_status<>'submitted' THEN
        RAISE EXCEPTION 'Only submitted expense requests can be returned or rejected.' USING ERRCODE='55000';
    END IF;
    IF v_actor=v_created_by OR v_actor=v_submitted_by THEN
        RAISE EXCEPTION 'The original creator and submitter cannot review their own expense request.'
            USING ERRCODE='42501';
    END IF;

    UPDATE public.accounting_expense_requests
       SET status=p_to_status,updated_by=v_actor
     WHERE church_id=v_church_id AND id=p_expense_request_id;

    v_action:=p_to_status;
    v_audit_action:=CASE p_to_status WHEN 'returned' THEN 'expense_request_returned' ELSE 'expense_request_rejected' END;

    INSERT INTO public.accounting_expense_request_decisions(
        church_id,expense_request_id,actor_user_id,action,from_status,to_status,reason
    ) VALUES (
        v_church_id,p_expense_request_id,v_actor,v_action,'submitted',p_to_status,
        pg_catalog.btrim(p_reason)
    );

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        v_church_id,v_actor,v_audit_action,'expense_request',p_expense_request_id,
        CASE p_to_status WHEN 'returned' THEN 'Expense request returned for correction.' ELSE 'Expense request rejected.' END,
        pg_catalog.jsonb_build_object('reason',pg_catalog.btrim(p_reason))
    );
END;
$function$;

CREATE FUNCTION public.accounting_return_expense_request(p_expense_request_id uuid,p_reason text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    PERFORM public.accounting_expense_request_review_decision(p_expense_request_id,'returned',p_reason);
END;
$function$;

CREATE FUNCTION public.accounting_reject_expense_request(p_expense_request_id uuid,p_reason text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    PERFORM public.accounting_expense_request_review_decision(p_expense_request_id,'rejected',p_reason);
END;
$function$;

CREATE FUNCTION public.accounting_approve_expense_request(p_expense_request_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_church_id uuid;
    v_row record;
    v_snapshot record;
BEGIN
    IF v_actor IS NULL OR p_expense_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and expense request are required.' USING ERRCODE='42501';
    END IF;
    SELECT r.church_id INTO v_church_id
      FROM public.accounting_expense_requests r
     WHERE r.id=p_expense_request_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Expense request was not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.expenses.approve');

    SELECT r.* INTO v_row
      FROM public.accounting_expense_requests r
     WHERE r.church_id=v_church_id AND r.id=p_expense_request_id
     FOR UPDATE;
    IF NOT FOUND OR v_row.status<>'submitted' THEN
        RAISE EXCEPTION 'Only submitted expense requests can be approved.' USING ERRCODE='55000';
    END IF;
    IF v_actor=v_row.created_by OR v_actor=v_row.submitted_by THEN
        RAISE EXCEPTION 'The original creator and submitter cannot approve their own expense request.'
            USING ERRCODE='42501';
    END IF;

    SELECT * INTO v_snapshot
      FROM public.accounting_expense_request_resolve_snapshot(
          v_church_id,v_row.expense_date,v_row.amount,v_row.currency_code,
          v_row.expense_account_id,v_row.fund_id,v_row.department_id
      );
    IF v_row.functional_currency IS DISTINCT FROM v_snapshot.functional_currency
       OR v_row.functional_amount IS DISTINCT FROM v_snapshot.functional_amount
       OR v_row.exchange_rate_id IS DISTINCT FROM v_snapshot.exchange_rate_id
       OR v_row.exchange_rate IS DISTINCT FROM v_snapshot.exchange_rate
       OR v_row.exchange_rate_effective_date IS DISTINCT FROM v_snapshot.exchange_rate_effective_date THEN
        RAISE EXCEPTION 'The submitted expense request FX snapshot is no longer the latest approved spot rate. Return it for correction and resubmission.'
            USING ERRCODE='40001';
    END IF;

    UPDATE public.accounting_expense_requests
       SET status='approved',
           approved_by=v_actor,
           approved_at=pg_catalog.clock_timestamp(),
           updated_by=v_actor
     WHERE church_id=v_church_id AND id=p_expense_request_id;

    INSERT INTO public.accounting_expense_request_decisions(
        church_id,expense_request_id,actor_user_id,action,from_status,to_status
    ) VALUES (
        v_church_id,p_expense_request_id,v_actor,'approved','submitted','approved'
    );

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        v_church_id,v_actor,'expense_request_approved','expense_request',p_expense_request_id,
        'Expense request independently approved; no payment or journal was created.',
        pg_catalog.jsonb_build_object(
            'functional_amount',v_snapshot.functional_amount,
            'functional_currency',v_snapshot.functional_currency,
            'exchange_rate_id',v_snapshot.exchange_rate_id
        )
    );
END;
$function$;

-- ---------------------------------------------------------------------------
-- 5. Function ownership, table access and audit vocabulary
-- ---------------------------------------------------------------------------
ALTER FUNCTION public.accounting_expense_request_resolve_snapshot(uuid,date,numeric,text,uuid,uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.accounting_create_expense_request(uuid,date,text,text,numeric,text,uuid,uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.accounting_update_expense_request(uuid,date,text,text,numeric,text,uuid,uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.accounting_submit_expense_request(uuid) OWNER TO postgres;
ALTER FUNCTION public.accounting_expense_request_review_decision(uuid,text,text) OWNER TO postgres;
ALTER FUNCTION public.accounting_return_expense_request(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.accounting_reject_expense_request(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.accounting_approve_expense_request(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.accounting_expense_request_resolve_snapshot(uuid,date,numeric,text,uuid,uuid,uuid)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_expense_request_review_decision(uuid,text,text)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_create_expense_request(uuid,date,text,text,numeric,text,uuid,uuid,uuid)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_update_expense_request(uuid,date,text,text,numeric,text,uuid,uuid,uuid)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_submit_expense_request(uuid)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_return_expense_request(uuid,text)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_reject_expense_request(uuid,text)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_approve_expense_request(uuid)
    FROM PUBLIC,anon,authenticated,service_role;

GRANT EXECUTE ON FUNCTION public.accounting_create_expense_request(uuid,date,text,text,numeric,text,uuid,uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_update_expense_request(uuid,date,text,text,numeric,text,uuid,uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_submit_expense_request(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_return_expense_request(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_reject_expense_request(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_approve_expense_request(uuid) TO authenticated;

ALTER TABLE public.accounting_expense_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_expense_requests FORCE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_expense_request_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_expense_request_decisions FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.accounting_expense_requests,public.accounting_expense_request_decisions
    FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.accounting_expense_requests,public.accounting_expense_request_decisions
    TO authenticated;

CREATE POLICY accounting_expense_requests_financial_read
    ON public.accounting_expense_requests
    FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(church_id,'accounting.expenses.read'));

CREATE POLICY accounting_expense_request_decisions_financial_read
    ON public.accounting_expense_request_decisions
    FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(church_id,'accounting.expenses.read'));

-- Keep all pre-existing Accounting audit values and append only the Expense V1
-- actions/entities. The explicit allowlists are checked before replacement.
ALTER TABLE public.accounting_audit_log
    DROP CONSTRAINT accounting_audit_log_action_chk,
    DROP CONSTRAINT accounting_audit_log_entity_chk;

ALTER TABLE public.accounting_audit_log
    ADD CONSTRAINT accounting_audit_log_action_chk
        CHECK (action=ANY(ARRAY[
            'initialized',
            'settings_updated',
            'department_created',
            'fund_created',
            'account_created',
            'fiscal_year_created',
            'journal_created',
            'journal_updated',
            'journal_submitted',
            'journal_approved',
            'journal_posted',
            'journal_reversal_requested',
            'journal_reversal_posted',
            'journal_voided',
            'giving_mapping_updated',
            'journal_approval_threshold_updated',
            'payment_event_recorded',
            'payment_event_review_required',
            'payment_event_no_journal_to_reverse',
            'journal_returned_to_draft',
            'budget_created',
            'budget_revision_created',
            'budget_line_created',
            'budget_line_updated',
            'budget_line_deleted',
            'budget_allocation_updated',
            'budget_submitted',
            'budget_returned',
            'budget_rejected',
            'budget_approved',
            'budget_superseded',
            'budget_cancelled',
            'currency_enabled',
            'currency_disabled',
            'reporting_currency_updated',
            'exchange_rate_created',
            'exchange_rate_updated',
            'exchange_rate_approved',
            'exchange_rate_corrected',
            'monetary_account_configured',
            'fx_account_mapping_updated',
            'reconciliation_account_created',
            'reconciliation_account_updated',
            'reconciliation_account_deactivated',
            'reconciliation_statement_imported',
            'reconciliation_statement_voided',
            'reconciliation_created',
            'reconciliation_match_created',
            'reconciliation_match_removed',
            'reconciliation_submitted',
            'reconciliation_approved',
            'reconciliation_returned',
            'reconciliation_completed',
            'reconciliation_cancelled',
            'fx_valuation_prepared',
            'fx_valuation_calculated',
            'fx_valuation_submitted',
            'fx_valuation_approved',
            'fx_valuation_journal_created',
            'fx_valuation_posted',
            'fx_valuation_no_adjustment',
            'fx_valuation_cancelled',
            'fx_valuation_reversed',
            'fx_valuation_superseded',
            'accounting_period_closed',
            'accounting_period_reopened',
            'fund_net_asset_mapping_updated',
            'fiscal_year_close_prepared',
            'fiscal_year_closed',
            'native_multicurrency_journals_enabled',
            'native_multicurrency_journals_disabled',
            'expense_request_created',
            'expense_request_updated',
            'expense_request_submitted',
            'expense_request_approved',
            'expense_request_returned',
            'expense_request_rejected'
        ]::text[])),
    ADD CONSTRAINT accounting_audit_log_entity_chk
        CHECK (entity_type=ANY(ARRAY[
            'church_setup',
            'accounting_settings',
            'department',
            'fund',
            'accounting_period',
            'account',
            'journal',
            'giving_category_mapping',
            'source_event',
            'budget',
            'budget_line',
            'budget_allocation',
            'church_currency',
            'exchange_rate',
            'fx_account_config',
            'reconciliation_account',
            'reconciliation_statement',
            'reconciliation_statement_line',
            'reconciliation',
            'reconciliation_match',
            'fx_valuation_run',
            'fx_valuation_item',
            'fund_net_asset_mapping',
            'fiscal_year_close',
            'expense_request',
            'expense_request_decision'
        ]::text[]));

COMMENT ON TABLE public.accounting_expense_requests IS
    'Church-scoped expense reimbursement/authorization source documents. Approval is not settlement and creates no ledger journal. Client writes are RPC-only.';
COMMENT ON TABLE public.accounting_expense_request_decisions IS
    'Append-only expense-request lifecycle history. Actor UUIDs are historical references; decision rows cannot be updated, deleted or truncated.';
COMMENT ON FUNCTION public.accounting_expense_request_resolve_snapshot(uuid,date,numeric,text,uuid,uuid,uuid) IS
    'Validates same-church active expense account/fund/department, enabled native currency and ISO minor-unit precision; snapshots the latest approved spot rate and functional-currency amount.';
COMMENT ON FUNCTION public.accounting_approve_expense_request(uuid) IS
    'Independently approves a submitted expense request only when neither creator nor submitter is the reviewer and the submitted FX snapshot remains current. Does not create payment or journal activity.';

COMMIT;
