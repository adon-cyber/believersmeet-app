-- BelieversMeet Accounting — Supplier Registry and Supplier Bills V1.
-- Supplier invoice capture and independent approval only.
-- No payment, reimbursement, settlement, journal posting, or public file storage
-- is introduced by this migration. Those are separate policy and release gates.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $preflight$
DECLARE
    v_action_definition text;
    v_entity_definition text;
    v_role_count integer;
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Supplier Bills V1 migration must run as postgres.';
    END IF;

    IF pg_catalog.to_regclass('public.accounting_suppliers') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_supplier_bills') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_supplier_bill_lines') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_supplier_bill_decisions') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_create_supplier(uuid,text,text,text,text,text,text,text)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_create_supplier_bill(uuid,uuid,text,date,date,text,text,jsonb)') IS NOT NULL THEN
        RAISE EXCEPTION 'Supplier Bills V1 objects already exist; inspect migration provenance before replaying.';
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
       OR pg_catalog.strpos(v_action_definition,pg_catalog.quote_literal('expense_request_created'))=0
       OR pg_catalog.strpos(v_entity_definition,pg_catalog.quote_literal('expense_request'))=0 THEN
        RAISE EXCEPTION 'Supplier Bills V1 requires the complete current Accounting/Expense audit vocabulary.';
    END IF;

    IF pg_catalog.strpos(v_action_definition,pg_catalog.quote_literal('supplier_bill_created'))>0
       OR pg_catalog.strpos(v_entity_definition,pg_catalog.quote_literal('supplier_bill'))>0 THEN
        RAISE EXCEPTION 'Supplier Bills audit values already exist; inspect schema history before continuing.';
    END IF;

    IF pg_catalog.to_regprocedure('public.assert_church_accounting_permission(uuid,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_currency_minor_unit(text)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_select_approved_exchange_rate(uuid,text,text,date,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_set_updated_at()') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_prevent_audit_mutation()') IS NULL THEN
        RAISE EXCEPTION 'Supplier Bills V1 requires the existing Finance, currency, approved-FX and audit helpers.';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.church_financial_roles
         WHERE role_code IN ('finance_administrator','accountant','financial_approver','treasurer','financial_viewer','budget_manager')
           AND is_active IS TRUE) <> 6 THEN
        RAISE EXCEPTION 'Supplier Bills V1 requires all six active Finance roles.';
    END IF;

    -- Preserve the exact existing permission matrix. Do not silently add,
    -- remove, or broaden supplier-bill capabilities in this feature migration.
    IF EXISTS (
        SELECT 1
        FROM (VALUES
            ('finance_administrator','accounting.bills.read'),
            ('finance_administrator','accounting.bills.manage'),
            ('finance_administrator','accounting.bills.approve'),
            ('accountant','accounting.bills.read'),
            ('accountant','accounting.bills.manage'),
            ('financial_approver','accounting.bills.read'),
            ('financial_approver','accounting.bills.approve'),
            ('financial_viewer','accounting.bills.read'),
            ('treasurer','accounting.bills.read'),
            ('treasurer','accounting.bills.approve')
        ) AS expected(role_code,permission_key)
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.church_financial_roles r
            JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
            WHERE r.role_code=expected.role_code
              AND r.is_active IS TRUE
              AND rp.permission_key=expected.permission_key
        )
    ) OR EXISTS (
        SELECT 1
        FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
        WHERE rp.permission_key LIKE 'accounting.bills.%'
          AND NOT EXISTS (
              SELECT 1
              FROM (VALUES
                  ('finance_administrator','accounting.bills.read'),
                  ('finance_administrator','accounting.bills.manage'),
                  ('finance_administrator','accounting.bills.approve'),
                  ('accountant','accounting.bills.read'),
                  ('accountant','accounting.bills.manage'),
                  ('financial_approver','accounting.bills.read'),
                  ('financial_approver','accounting.bills.approve'),
                  ('financial_viewer','accounting.bills.read'),
                  ('treasurer','accounting.bills.read'),
                  ('treasurer','accounting.bills.approve')
              ) AS expected(role_code,permission_key)
              WHERE expected.role_code=r.role_code
                AND expected.permission_key=rp.permission_key
          )
    ) THEN
        RAISE EXCEPTION 'Supplier Bills V1 permission matrix differs from the audited six-role Staging matrix.';
    END IF;

    -- The manage permission description must no longer promise payments.
    IF EXISTS (
        SELECT 1
        FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
        WHERE r.role_code IN ('finance_administrator','accountant')
          AND rp.permission_key='accounting.bills.manage'
          AND rp.permission_description IS DISTINCT FROM 'Create and manage supplier bills and bill payments.'
          AND rp.permission_description IS DISTINCT FROM 'Create and manage supplier records and supplier bills. Payment and settlement are a separate release.'
    ) THEN
        RAISE EXCEPTION 'Supplier Bills manage permission description has an unexpected value; inspect the role catalogue.';
    END IF;

    -- Allow either the earlier Staging descriptions or the canonical source
    -- descriptions introduced by the Finance role recovery migration.
    IF EXISTS (
        SELECT 1 FROM public.church_financial_roles
        WHERE role_code='finance_administrator'
          AND description NOT IN (
            'Leads the church Accounting function and manages financial configuration and oversight, including the chart of accounts, funds, departments, accounting settings and periods. Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin of the same approved church.',
            'Leads the church Accounting function and manages financial configuration and oversight, including the chart of accounts, funds, departments, accounting settings, native account currencies and FX accounts, church-enabled currencies, exchange-rate drafts, FX valuation preparation and submission, fiscal-year configuration and close preparation/finalization, reconciliation management, and reopening eligible closed accounting periods with an audited reason. Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin of the same approved church.',
            'Leads the church Accounting function and manages financial configuration and oversight, including the chart of accounts, funds, departments, accounting settings, native account currencies and FX accounts, church-enabled currencies, exchange-rate drafts, FX valuation preparation and submission, fiscal-year configuration and close preparation/finalization, reconciliation management, and reopening eligible closed accounting periods with an audited reason. Oversees supplier records and bills, including independent bill review where authorized. This V1 supplier-bill release does not authorize, prepare or release supplier payments and does not post journals from bill approval. Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin of the same approved church.'
          )
    ) THEN
        RAISE EXCEPTION 'Finance Administrator role description differs from the reviewed release boundaries.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.church_financial_roles
        WHERE role_code='accountant'
          AND description NOT IN (
            'Maintains accounting records, prepares journals, and performs authorized posting. Supplier-bill and expense workspaces are not part of the current Accounting release.',
            'Maintains accounting records, prepares and posts authorized journals, manages the chart of accounts, prepares and submits FX valuation runs, generates approved FX valuation journals, and prepares fiscal-year close runs and draft closing journals. Supplier-bill and expense workspaces are not part of the current Accounting release.',
            'Maintains accounting records, prepares journals, and performs authorized posting. Creates supplier records and prepares supplier bills for independent review. Does not authorize its own bills or prepare/release payments.'
          )
    ) OR EXISTS (
        SELECT 1 FROM public.church_financial_roles
        WHERE role_code='treasurer'
          AND description NOT IN (
            'Oversees treasury activity, cash and bank reconciliation, and approves submitted budgets within delegated controls. Expense and supplier-bill approval workspaces are not part of the current Accounting release.',
            'Oversees treasury activity and bank/cash reconciliation, prepares and submits FX valuation runs, generates approved FX valuation journals, and approves submitted budgets within delegated controls. Expense and supplier-bill approval workspaces are not part of the current Accounting release.',
            'Oversees treasury activity and independently reviews eligible submitted supplier bills within delegated controls. Cannot create bills or prepare/release payments; supplier settlement is a separate release.'
          )
    ) THEN
        RAISE EXCEPTION 'Accountant or Treasurer role description differs from the reviewed release boundaries.';
    END IF;
END;
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. Church-scoped supplier directory
-- ---------------------------------------------------------------------------
CREATE TABLE public.accounting_suppliers (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    supplier_code text NOT NULL,
    supplier_name text NOT NULL,
    legal_name text,
    tax_identifier text,
    contact_name text,
    email text,
    phone text,
    address text,
    is_active boolean NOT NULL DEFAULT TRUE,
    created_by uuid NOT NULL,
    updated_by uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT accounting_suppliers_church_fk
        FOREIGN KEY (church_id) REFERENCES public.churches(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_suppliers_church_id_id_uq
        UNIQUE (church_id,id),
    CONSTRAINT accounting_suppliers_code_uq
        UNIQUE (church_id,supplier_code),
    CONSTRAINT accounting_suppliers_code_chk
        CHECK (supplier_code=pg_catalog.upper(pg_catalog.btrim(supplier_code))
               AND pg_catalog.length(pg_catalog.btrim(supplier_code)) BETWEEN 3 AND 40),
    CONSTRAINT accounting_suppliers_name_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(supplier_name)) BETWEEN 2 AND 160),
    CONSTRAINT accounting_suppliers_legal_name_chk
        CHECK (legal_name IS NULL OR pg_catalog.length(pg_catalog.btrim(legal_name))<=180),
    CONSTRAINT accounting_suppliers_tax_identifier_chk
        CHECK (tax_identifier IS NULL OR pg_catalog.length(pg_catalog.btrim(tax_identifier))<=80),
    CONSTRAINT accounting_suppliers_contact_name_chk
        CHECK (contact_name IS NULL OR pg_catalog.length(pg_catalog.btrim(contact_name))<=160),
    CONSTRAINT accounting_suppliers_email_chk
        CHECK (email IS NULL OR pg_catalog.length(pg_catalog.btrim(email))<=254),
    CONSTRAINT accounting_suppliers_phone_chk
        CHECK (phone IS NULL OR pg_catalog.length(pg_catalog.btrim(phone))<=40),
    CONSTRAINT accounting_suppliers_address_chk
        CHECK (address IS NULL OR pg_catalog.length(pg_catalog.btrim(address))<=500)
);

ALTER TABLE public.accounting_suppliers OWNER TO postgres;

CREATE INDEX accounting_suppliers_church_active_name_idx
    ON public.accounting_suppliers(church_id,is_active,supplier_name);

CREATE TRIGGER accounting_suppliers_updated_at_trg
    BEFORE UPDATE ON public.accounting_suppliers
    FOR EACH ROW EXECUTE FUNCTION public.accounting_set_updated_at();

-- ---------------------------------------------------------------------------
-- 2. Supplier bill headers, allocations and immutable decision history
-- ---------------------------------------------------------------------------
CREATE TABLE public.accounting_supplier_bills (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    bill_reference text NOT NULL,
    supplier_id uuid NOT NULL,
    supplier_invoice_number text NOT NULL,
    supplier_invoice_number_normalized text
        GENERATED ALWAYS AS (pg_catalog.lower(pg_catalog.btrim(supplier_invoice_number))) STORED,
    invoice_date date NOT NULL,
    due_date date,
    description text NOT NULL,
    currency_code text NOT NULL,
    functional_currency text NOT NULL,
    total_amount numeric(20,4) NOT NULL,
    functional_amount numeric(20,4) NOT NULL,
    exchange_rate_id uuid,
    exchange_rate numeric(28,12) NOT NULL DEFAULT 1,
    exchange_rate_effective_date date NOT NULL,
    status text NOT NULL DEFAULT 'draft',
    created_by uuid NOT NULL,
    updated_by uuid NOT NULL,
    submitted_by uuid,
    submitted_at timestamptz,
    approved_by uuid,
    approved_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT accounting_supplier_bills_church_fk
        FOREIGN KEY (church_id) REFERENCES public.churches(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bills_church_id_id_uq
        UNIQUE (church_id,id),
    CONSTRAINT accounting_supplier_bills_reference_uq
        UNIQUE (church_id,bill_reference),
    CONSTRAINT accounting_supplier_bills_supplier_fk
        FOREIGN KEY (church_id,supplier_id)
        REFERENCES public.accounting_suppliers(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bills_currency_fk
        FOREIGN KEY (church_id,currency_code)
        REFERENCES public.accounting_church_currencies(church_id,currency_code) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bills_functional_currency_fk
        FOREIGN KEY (church_id,functional_currency)
        REFERENCES public.accounting_church_currencies(church_id,currency_code) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bills_exchange_rate_fk
        FOREIGN KEY (church_id,exchange_rate_id)
        REFERENCES public.accounting_exchange_rates(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bills_invoice_number_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(supplier_invoice_number)) BETWEEN 1 AND 120
               AND supplier_invoice_number_normalized=pg_catalog.lower(pg_catalog.btrim(supplier_invoice_number))),
    CONSTRAINT accounting_supplier_bills_invoice_date_chk
        CHECK (due_date IS NULL OR due_date>=invoice_date),
    CONSTRAINT accounting_supplier_bills_description_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(description)) BETWEEN 3 AND 1000),
    CONSTRAINT accounting_supplier_bills_amount_chk
        CHECK (total_amount>0 AND functional_amount>0
               AND total_amount::text NOT IN ('NaN','Infinity','-Infinity')
               AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity')),
    CONSTRAINT accounting_supplier_bills_rate_chk
        CHECK (exchange_rate>0 AND exchange_rate::text NOT IN ('NaN','Infinity','-Infinity')),
    CONSTRAINT accounting_supplier_bills_status_chk
        CHECK (status IN ('draft','submitted','returned','approved','rejected'))
);

-- Invoice numbers are unique case-insensitively within a church and supplier.
-- Rejected/approved bills retain their invoice identity; a duplicate must not
-- be re-entered as a second payable document.
CREATE UNIQUE INDEX accounting_supplier_bills_supplier_invoice_uq
    ON public.accounting_supplier_bills(church_id,supplier_id,supplier_invoice_number_normalized);

CREATE INDEX accounting_supplier_bills_church_status_date_idx
    ON public.accounting_supplier_bills(church_id,status,invoice_date DESC,created_at DESC);
CREATE INDEX accounting_supplier_bills_creator_idx
    ON public.accounting_supplier_bills(church_id,created_by,created_at DESC);
CREATE INDEX accounting_supplier_bills_submitter_idx
    ON public.accounting_supplier_bills(church_id,submitted_by,submitted_at DESC)
    WHERE submitted_by IS NOT NULL;

CREATE TABLE public.accounting_supplier_bill_lines (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    supplier_bill_id uuid NOT NULL,
    line_number integer NOT NULL,
    description text NOT NULL,
    expense_account_id uuid NOT NULL,
    functional_currency text NOT NULL,
    fund_id uuid NOT NULL,
    department_id uuid,
    native_amount numeric(20,4) NOT NULL,
    functional_amount numeric(20,4) NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT accounting_supplier_bill_lines_church_id_id_uq
        UNIQUE (church_id,id),
    CONSTRAINT accounting_supplier_bill_lines_number_uq
        UNIQUE (church_id,supplier_bill_id,line_number),
    CONSTRAINT accounting_supplier_bill_lines_bill_fk
        FOREIGN KEY (church_id,supplier_bill_id)
        REFERENCES public.accounting_supplier_bills(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bill_lines_account_fk
        FOREIGN KEY (church_id,expense_account_id,functional_currency)
        REFERENCES public.accounting_accounts(church_id,id,currency_code) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bill_lines_fund_fk
        FOREIGN KEY (church_id,fund_id)
        REFERENCES public.accounting_funds(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bill_lines_department_fk
        FOREIGN KEY (church_id,department_id)
        REFERENCES public.accounting_departments(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bill_lines_number_chk
        CHECK (line_number BETWEEN 1 AND 100),
    CONSTRAINT accounting_supplier_bill_lines_description_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(description)) BETWEEN 3 AND 500),
    CONSTRAINT accounting_supplier_bill_lines_amount_chk
        CHECK (native_amount>0 AND functional_amount>0
               AND native_amount::text NOT IN ('NaN','Infinity','-Infinity')
               AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity'))
);

CREATE INDEX accounting_supplier_bill_lines_bill_idx
    ON public.accounting_supplier_bill_lines(church_id,supplier_bill_id,line_number);

CREATE TABLE public.accounting_supplier_bill_decisions (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL,
    supplier_bill_id uuid NOT NULL,
    actor_user_id uuid NOT NULL,
    action text NOT NULL,
    from_status text,
    to_status text NOT NULL,
    reason text,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT accounting_supplier_bill_decisions_bill_fk
        FOREIGN KEY (church_id,supplier_bill_id)
        REFERENCES public.accounting_supplier_bills(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT accounting_supplier_bill_decisions_action_chk
        CHECK (action IN ('created','updated','submitted','approved','returned','rejected')),
    CONSTRAINT accounting_supplier_bill_decisions_from_status_chk
        CHECK (from_status IS NULL OR from_status IN ('draft','submitted','returned')),
    CONSTRAINT accounting_supplier_bill_decisions_to_status_chk
        CHECK (to_status IN ('draft','submitted','returned','approved','rejected')),
    CONSTRAINT accounting_supplier_bill_decisions_reason_chk
        CHECK (
            (action IN ('returned','rejected')
                AND pg_catalog.length(pg_catalog.btrim(COALESCE(reason,''))) BETWEEN 10 AND 500)
            OR (action NOT IN ('returned','rejected')
                AND (reason IS NULL OR pg_catalog.length(reason)<=500))
        ),
    CONSTRAINT accounting_supplier_bill_decisions_metadata_chk
        CHECK (pg_catalog.jsonb_typeof(metadata)='object')
);

CREATE INDEX accounting_supplier_bill_decisions_history_idx
    ON public.accounting_supplier_bill_decisions(church_id,supplier_bill_id,created_at,id);

ALTER TABLE public.accounting_supplier_bills OWNER TO postgres;
ALTER TABLE public.accounting_supplier_bill_lines OWNER TO postgres;
ALTER TABLE public.accounting_supplier_bill_decisions OWNER TO postgres;

CREATE TRIGGER accounting_supplier_bills_updated_at_trg
    BEFORE UPDATE ON public.accounting_supplier_bills
    FOR EACH ROW EXECUTE FUNCTION public.accounting_set_updated_at();

CREATE TRIGGER accounting_supplier_bill_decisions_append_only_trg
    BEFORE UPDATE OR DELETE ON public.accounting_supplier_bill_decisions
    FOR EACH ROW EXECUTE FUNCTION public.accounting_prevent_audit_mutation();

CREATE TRIGGER accounting_supplier_bill_decisions_no_truncate_trg
    BEFORE TRUNCATE ON public.accounting_supplier_bill_decisions
    FOR EACH STATEMENT EXECUTE FUNCTION public.accounting_prevent_audit_mutation();

-- State transitions are owned by the RPC lifecycle. Material fields cannot
-- change while submitted, approved or rejected. Approval is independently
-- enforced here as well as in the callable review function.
CREATE FUNCTION public.accounting_guard_supplier_bill_transition()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
BEGIN
    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.bill_reference IS DISTINCT FROM OLD.bill_reference
       OR NEW.created_by IS DISTINCT FROM OLD.created_by
       OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Supplier bill identity and original creator are immutable.'
            USING ERRCODE='55000';
    END IF;

    IF OLD.status IN ('approved','rejected') THEN
        RAISE EXCEPTION 'Approved or rejected supplier bills are immutable.'
            USING ERRCODE='55000';
    END IF;

    IF OLD.status='draft' AND NEW.status NOT IN ('draft','submitted') THEN
        RAISE EXCEPTION 'A draft supplier bill may only remain a draft or be submitted.'
            USING ERRCODE='55000';
    ELSIF OLD.status='returned' AND NEW.status NOT IN ('returned','draft') THEN
        RAISE EXCEPTION 'A returned supplier bill may only remain returned or be edited back to draft.'
            USING ERRCODE='55000';
    ELSIF OLD.status='submitted' AND NEW.status NOT IN ('submitted','approved','returned','rejected') THEN
        RAISE EXCEPTION 'A submitted supplier bill must be independently approved, returned or rejected.'
            USING ERRCODE='55000';
    END IF;

    IF OLD.status='submitted' AND NEW.status='submitted'
       AND (
           NEW.supplier_id IS DISTINCT FROM OLD.supplier_id
           OR NEW.supplier_invoice_number IS DISTINCT FROM OLD.supplier_invoice_number
           OR NEW.invoice_date IS DISTINCT FROM OLD.invoice_date
           OR NEW.due_date IS DISTINCT FROM OLD.due_date
           OR NEW.description IS DISTINCT FROM OLD.description
           OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
           OR NEW.functional_currency IS DISTINCT FROM OLD.functional_currency
           OR NEW.total_amount IS DISTINCT FROM OLD.total_amount
           OR NEW.functional_amount IS DISTINCT FROM OLD.functional_amount
           OR NEW.exchange_rate_id IS DISTINCT FROM OLD.exchange_rate_id
           OR NEW.exchange_rate IS DISTINCT FROM OLD.exchange_rate
           OR NEW.exchange_rate_effective_date IS DISTINCT FROM OLD.exchange_rate_effective_date
       ) THEN
        RAISE EXCEPTION 'Submitted supplier bill details are frozen until a reviewer returns the bill.'
            USING ERRCODE='55000';
    END IF;

    IF NEW.updated_by IS DISTINCT FROM v_actor OR v_actor IS NULL THEN
        RAISE EXCEPTION 'An authenticated actor must own supplier bill changes.'
            USING ERRCODE='42501';
    END IF;

    IF NEW.status='submitted' AND OLD.status IS DISTINCT FROM 'submitted'
       AND (NEW.submitted_by IS DISTINCT FROM v_actor OR NEW.submitted_at IS NULL) THEN
        RAISE EXCEPTION 'Supplier bill submission identity and timestamp are required.'
            USING ERRCODE='42501';
    END IF;

    IF NEW.status='approved' AND OLD.status='submitted' THEN
        IF v_actor=OLD.created_by OR v_actor=OLD.submitted_by THEN
            RAISE EXCEPTION 'The original creator and submitter cannot approve their own supplier bill.'
                USING ERRCODE='42501';
        END IF;
        IF NEW.approved_by IS DISTINCT FROM v_actor OR NEW.approved_at IS NULL THEN
            RAISE EXCEPTION 'Independent supplier bill approval identity and timestamp are required.'
                USING ERRCODE='42501';
        END IF;
    END IF;

    IF NEW.status IN ('returned','rejected') AND OLD.status='submitted'
       AND (v_actor=OLD.created_by OR v_actor=OLD.submitted_by) THEN
        RAISE EXCEPTION 'The original creator and submitter cannot review their own supplier bill.'
            USING ERRCODE='42501';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE TRIGGER accounting_supplier_bills_transition_guard_trg
    BEFORE UPDATE ON public.accounting_supplier_bills
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_supplier_bill_transition();

CREATE FUNCTION public.accounting_guard_supplier_bill_line_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_bill_id uuid;
    v_status text;
BEGIN
    IF TG_OP='DELETE' THEN
        v_church_id:=OLD.church_id;
        v_bill_id:=OLD.supplier_bill_id;
    ELSE
        v_church_id:=NEW.church_id;
        v_bill_id:=NEW.supplier_bill_id;
    END IF;

    SELECT b.status INTO v_status
      FROM public.accounting_supplier_bills b
     WHERE b.church_id=v_church_id AND b.id=v_bill_id
     FOR UPDATE;

    IF NOT FOUND OR v_status NOT IN ('draft','returned') THEN
        RAISE EXCEPTION 'Supplier bill lines can only change while the parent bill is draft or returned.'
            USING ERRCODE='55000';
    END IF;

    IF TG_OP='DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER accounting_supplier_bill_lines_mutation_guard_trg
    BEFORE INSERT OR UPDATE OR DELETE ON public.accounting_supplier_bill_lines
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_supplier_bill_line_mutation();

-- ---------------------------------------------------------------------------
-- 3. Resolve all native-currency, FX, account and allocation inputs on server
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.accounting_supplier_bill_resolve_snapshot(
    p_church_id uuid,
    p_supplier_id uuid,
    p_invoice_date date,
    p_currency_code text,
    p_lines jsonb
)
RETURNS TABLE (
    functional_currency text,
    exchange_rate_id uuid,
    exchange_rate numeric,
    exchange_rate_effective_date date,
    total_amount numeric,
    functional_amount numeric
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_functional_currency text;
    v_currency text:=pg_catalog.upper(pg_catalog.btrim(COALESCE(p_currency_code,'')));
    v_native_minor smallint;
    v_functional_minor smallint;
    v_supplier_active boolean;
    v_enabled boolean;
    v_rate_id uuid;
    v_rate numeric(28,12):=1;
    v_rate_date date;
    v_line jsonb;
    v_description text;
    v_account_id uuid;
    v_fund_id uuid;
    v_department_id uuid;
    v_account_type text;
    v_account_currency text;
    v_account_active boolean;
    v_direct_posting boolean;
    v_fund_active boolean;
    v_department_active boolean;
    v_amount numeric;
    v_total numeric:=0;
    v_functional_total numeric:=0;
    v_line_count integer;
BEGIN
    IF p_church_id IS NULL OR p_supplier_id IS NULL OR p_invoice_date IS NULL
       OR v_currency !~ '^[A-Z]{3}$' OR p_lines IS NULL
       OR pg_catalog.jsonb_typeof(p_lines)<>'array' THEN
        RAISE EXCEPTION 'Church, supplier, invoice date, currency and bill lines are required.'
            USING ERRCODE='22023';
    END IF;

    v_line_count:=pg_catalog.jsonb_array_length(p_lines);
    IF v_line_count<1 OR v_line_count>100 THEN
        RAISE EXCEPTION 'A supplier bill must contain between 1 and 100 allocation lines.'
            USING ERRCODE='22023';
    END IF;

    SELECT s.is_active
      INTO v_supplier_active
      FROM public.accounting_suppliers s
     WHERE s.church_id=p_church_id AND s.id=p_supplier_id
     FOR SHARE;
    IF NOT FOUND OR v_supplier_active IS NOT TRUE THEN
        RAISE EXCEPTION 'Select an active supplier belonging to this church.'
            USING ERRCODE='23514';
    END IF;

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id=p_church_id
       AND s.setup_completed_at IS NOT NULL
     FOR SHARE;
    IF NOT FOUND OR v_functional_currency IS NULL THEN
        RAISE EXCEPTION 'Church Accounting must be initialized before a supplier bill can be recorded.'
            USING ERRCODE='55000';
    END IF;

    v_native_minor:=public.accounting_currency_minor_unit(v_currency);
    v_functional_minor:=public.accounting_currency_minor_unit(v_functional_currency);

    SELECT c.is_enabled
      INTO v_enabled
      FROM public.accounting_church_currencies c
     WHERE c.church_id=p_church_id AND c.currency_code=v_currency
     FOR SHARE;
    IF NOT FOUND OR v_enabled IS NOT TRUE THEN
        RAISE EXCEPTION 'Currency % is not enabled for this church.',v_currency
            USING ERRCODE='23514';
    END IF;

    IF v_currency=v_functional_currency THEN
        v_rate:=1;
        v_rate_id:=NULL;
        v_rate_date:=p_invoice_date;
    ELSE
        SELECT r.rate_id,r.rate_value,r.effective_date
          INTO v_rate_id,v_rate,v_rate_date
          FROM public.accounting_select_approved_exchange_rate(
              p_church_id,v_currency,v_functional_currency,p_invoice_date,'spot'
          ) r;
        IF NOT FOUND OR v_rate IS NULL OR v_rate<=0 THEN
            RAISE EXCEPTION 'No approved spot exchange rate is available for % to % on or before %.',
                v_currency,v_functional_currency,p_invoice_date
                USING ERRCODE='23514';
        END IF;
    END IF;

    FOR v_line IN
        SELECT x.value
          FROM pg_catalog.jsonb_array_elements(p_lines) AS x(value)
    LOOP
        IF pg_catalog.jsonb_typeof(v_line)<>'object' THEN
            RAISE EXCEPTION 'Every supplier bill line must be an object.'
                USING ERRCODE='22023';
        END IF;

        v_description:=pg_catalog.btrim(COALESCE(v_line->>'description',''));
        IF pg_catalog.length(v_description) NOT BETWEEN 3 AND 500 THEN
            RAISE EXCEPTION 'Each supplier bill line needs a description of 3 to 500 characters.'
                USING ERRCODE='22023';
        END IF;

        v_amount:=(v_line->>'amount')::numeric;
        v_account_id:=(v_line->>'expense_account_id')::uuid;
        v_fund_id:=(v_line->>'fund_id')::uuid;
        v_department_id:=NULLIF(v_line->>'department_id','')::uuid;

        IF v_amount IS NULL OR v_account_id IS NULL OR v_fund_id IS NULL
           OR v_amount<=0 OR v_amount::text IN ('NaN','Infinity','-Infinity')
           OR v_amount<>pg_catalog.round(v_amount,v_native_minor) THEN
            RAISE EXCEPTION 'Each bill line needs a positive amount at the ISO precision for % and an expense account and fund.',v_currency
                USING ERRCODE='22023';
        END IF;

        SELECT a.account_type,a.currency_code,a.is_active,a.allow_direct_posting
          INTO v_account_type,v_account_currency,v_account_active,v_direct_posting
          FROM public.accounting_accounts a
         WHERE a.church_id=p_church_id AND a.id=v_account_id
         FOR SHARE;
        IF NOT FOUND OR v_account_type IS DISTINCT FROM 'expense'
           OR v_account_currency IS DISTINCT FROM v_functional_currency
           OR v_account_active IS NOT TRUE OR v_direct_posting IS NOT TRUE THEN
            RAISE EXCEPTION 'Bill lines must use an active direct-posting expense account in the church functional currency.'
                USING ERRCODE='23514';
        END IF;

        SELECT f.is_active INTO v_fund_active
          FROM public.accounting_funds f
         WHERE f.church_id=p_church_id AND f.id=v_fund_id
         FOR SHARE;
        IF NOT FOUND OR v_fund_active IS NOT TRUE THEN
            RAISE EXCEPTION 'Bill lines must use an active fund belonging to this church.'
                USING ERRCODE='23514';
        END IF;

        IF v_department_id IS NOT NULL THEN
            SELECT d.is_active INTO v_department_active
              FROM public.accounting_departments d
             WHERE d.church_id=p_church_id AND d.id=v_department_id
             FOR SHARE;
            IF NOT FOUND OR v_department_active IS NOT TRUE THEN
                RAISE EXCEPTION 'A bill line department must be active and belong to this church.'
                    USING ERRCODE='23514';
            END IF;
        END IF;

        v_total:=v_total+v_amount;
        v_functional_total:=v_functional_total+
            pg_catalog.round(v_amount*v_rate,v_functional_minor);
    END LOOP;

    IF v_total<=0 OR v_functional_total<=0 THEN
        RAISE EXCEPTION 'Supplier bill totals must be positive.'
            USING ERRCODE='22023';
    END IF;

    RETURN QUERY SELECT v_functional_currency,v_rate_id,v_rate,v_rate_date,v_total,v_functional_total;
END;
$function$;

CREATE FUNCTION public.accounting_supplier_bill_insert_lines(
    p_church_id uuid,
    p_bill_id uuid,
    p_lines jsonb,
    p_functional_currency text,
    p_exchange_rate numeric
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_line jsonb;
    v_index integer:=0;
    v_native_minor smallint;
    v_functional_minor smallint;
    v_amount numeric;
BEGIN
    v_native_minor:=public.accounting_currency_minor_unit(
        (SELECT b.currency_code FROM public.accounting_supplier_bills b
          WHERE b.church_id=p_church_id AND b.id=p_bill_id)
    );
    v_functional_minor:=public.accounting_currency_minor_unit(p_functional_currency);

    FOR v_line IN SELECT x.value FROM pg_catalog.jsonb_array_elements(p_lines) x(value)
    LOOP
        v_index:=v_index+1;
        v_amount:=(v_line->>'amount')::numeric;
        INSERT INTO public.accounting_supplier_bill_lines(
            church_id,supplier_bill_id,line_number,description,
            expense_account_id,functional_currency,fund_id,department_id,
            native_amount,functional_amount
        ) VALUES (
            p_church_id,p_bill_id,v_index,pg_catalog.btrim(v_line->>'description'),
            (v_line->>'expense_account_id')::uuid,p_functional_currency,
            (v_line->>'fund_id')::uuid,NULLIF(v_line->>'department_id','')::uuid,
            v_amount,pg_catalog.round(v_amount*p_exchange_rate,v_functional_minor)
        );
    END LOOP;

    IF v_index=0 OR v_index>100 THEN
        RAISE EXCEPTION 'Supplier bill line count is outside the permitted range.'
            USING ERRCODE='22023';
    END IF;
END;
$function$;

-- ---------------------------------------------------------------------------
-- 4. Supplier and bill lifecycle RPCs
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.accounting_create_supplier(
    p_church_id uuid,
    p_supplier_name text,
    p_legal_name text DEFAULT NULL,
    p_tax_identifier text DEFAULT NULL,
    p_contact_name text DEFAULT NULL,
    p_email text DEFAULT NULL,
    p_phone text DEFAULT NULL,
    p_address text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_id uuid:=pg_catalog.gen_random_uuid();
    v_code text;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.'
            USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_supplier_name,''))) NOT BETWEEN 2 AND 160
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_legal_name,'')))>180
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_tax_identifier,'')))>80
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_contact_name,'')))>160
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_email,'')))>254
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_phone,'')))>40
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_address,'')))>500 THEN
        RAISE EXCEPTION 'Supplier details exceed the permitted field lengths or the supplier name is missing.'
            USING ERRCODE='22023';
    END IF;

    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.bills.manage');

    v_code:='SUP-'||pg_catalog.upper(pg_catalog.substr(pg_catalog.replace(v_id::text,'-',''),1,10));

    INSERT INTO public.accounting_suppliers(
        id,church_id,supplier_code,supplier_name,legal_name,tax_identifier,
        contact_name,email,phone,address,is_active,created_by,updated_by
    ) VALUES (
        v_id,p_church_id,v_code,pg_catalog.btrim(p_supplier_name),
        NULLIF(pg_catalog.btrim(COALESCE(p_legal_name,'')),''),
        NULLIF(pg_catalog.btrim(COALESCE(p_tax_identifier,'')),''),
        NULLIF(pg_catalog.btrim(COALESCE(p_contact_name,'')),''),
        NULLIF(pg_catalog.btrim(COALESCE(p_email,'')),''),
        NULLIF(pg_catalog.btrim(COALESCE(p_phone,'')),''),
        NULLIF(pg_catalog.btrim(COALESCE(p_address,'')),''),
        TRUE,v_actor,v_actor
    );

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        p_church_id,v_actor,'supplier_created','supplier',v_id,
        'Supplier record created.',
        pg_catalog.jsonb_build_object('supplier_code',v_code,'supplier_name',pg_catalog.btrim(p_supplier_name))
    );

    RETURN v_id;
END;
$function$;

CREATE FUNCTION public.accounting_update_supplier(
    p_supplier_id uuid,
    p_supplier_name text,
    p_legal_name text,
    p_tax_identifier text,
    p_contact_name text,
    p_email text,
    p_phone text,
    p_address text,
    p_is_active boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_church_id uuid;
    v_old record;
BEGIN
    IF v_actor IS NULL OR p_supplier_id IS NULL OR p_is_active IS NULL THEN
        RAISE EXCEPTION 'Authentication, supplier and active state are required.'
            USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_supplier_name,''))) NOT BETWEEN 2 AND 160
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_legal_name,'')))>180
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_tax_identifier,'')))>80
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_contact_name,'')))>160
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_email,'')))>254
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_phone,'')))>40
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_address,'')))>500 THEN
        RAISE EXCEPTION 'Supplier details exceed the permitted field lengths or the supplier name is missing.'
            USING ERRCODE='22023';
    END IF;

    SELECT s.church_id INTO v_church_id
      FROM public.accounting_suppliers s
     WHERE s.id=p_supplier_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier was not found.'
            USING ERRCODE='P0002';
    END IF;
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.bills.manage');

    SELECT s.* INTO v_old
      FROM public.accounting_suppliers s
     WHERE s.church_id=v_church_id AND s.id=p_supplier_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier was not found.'
            USING ERRCODE='P0002';
    END IF;

    UPDATE public.accounting_suppliers
       SET supplier_name=pg_catalog.btrim(p_supplier_name),
           legal_name=NULLIF(pg_catalog.btrim(COALESCE(p_legal_name,'')),''),
           tax_identifier=NULLIF(pg_catalog.btrim(COALESCE(p_tax_identifier,'')),''),
           contact_name=NULLIF(pg_catalog.btrim(COALESCE(p_contact_name,'')),''),
           email=NULLIF(pg_catalog.btrim(COALESCE(p_email,'')),''),
           phone=NULLIF(pg_catalog.btrim(COALESCE(p_phone,'')),''),
           address=NULLIF(pg_catalog.btrim(COALESCE(p_address,'')),''),
           is_active=p_is_active,
           updated_by=v_actor
     WHERE church_id=v_church_id AND id=p_supplier_id;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        v_church_id,v_actor,'supplier_updated','supplier',p_supplier_id,
        'Supplier record updated.',
        pg_catalog.jsonb_build_object(
            'is_active',p_is_active,
            'previous_is_active',v_old.is_active
        )
    );
END;
$function$;

CREATE FUNCTION public.accounting_create_supplier_bill(
    p_church_id uuid,
    p_supplier_id uuid,
    p_supplier_invoice_number text,
    p_invoice_date date,
    p_due_date date,
    p_currency_code text,
    p_description text,
    p_lines jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_id uuid:=pg_catalog.gen_random_uuid();
    v_reference text;
    v_invoice_number text:=pg_catalog.btrim(COALESCE(p_supplier_invoice_number,''));
    v_snapshot record;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.'
            USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(v_invoice_number) NOT BETWEEN 1 AND 120
       OR p_invoice_date IS NULL
       OR (p_due_date IS NOT NULL AND p_due_date<p_invoice_date)
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_description,''))) NOT BETWEEN 3 AND 1000 THEN
        RAISE EXCEPTION 'Supplier invoice number, invoice date and description are required; due date cannot precede invoice date.'
            USING ERRCODE='22023';
    END IF;

    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.bills.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            p_church_id::text||':'||p_supplier_id::text||':'||pg_catalog.lower(v_invoice_number),0
        )
    );

    IF EXISTS (
        SELECT 1 FROM public.accounting_supplier_bills b
        WHERE b.church_id=p_church_id AND b.supplier_id=p_supplier_id
          AND b.supplier_invoice_number_normalized=pg_catalog.lower(v_invoice_number)
    ) THEN
        RAISE EXCEPTION 'This supplier invoice number has already been recorded for this supplier.'
            USING ERRCODE='23505';
    END IF;

    SELECT * INTO v_snapshot
      FROM public.accounting_supplier_bill_resolve_snapshot(
          p_church_id,p_supplier_id,p_invoice_date,p_currency_code,p_lines
      );

    v_reference:='BILL-'||pg_catalog.to_char(p_invoice_date,'YYYYMMDD')||'-'||
        pg_catalog.upper(pg_catalog.substr(pg_catalog.replace(v_id::text,'-',''),1,8));

    INSERT INTO public.accounting_supplier_bills(
        id,church_id,bill_reference,supplier_id,supplier_invoice_number,
        invoice_date,due_date,description,currency_code,functional_currency,
        total_amount,functional_amount,exchange_rate_id,exchange_rate,
        exchange_rate_effective_date,status,created_by,updated_by
    ) VALUES (
        v_id,p_church_id,v_reference,p_supplier_id,v_invoice_number,
        p_invoice_date,p_due_date,pg_catalog.btrim(p_description),
        pg_catalog.upper(pg_catalog.btrim(p_currency_code)),
        v_snapshot.functional_currency,v_snapshot.total_amount,
        v_snapshot.functional_amount,v_snapshot.exchange_rate_id,
        v_snapshot.exchange_rate,v_snapshot.exchange_rate_effective_date,
        'draft',v_actor,v_actor
    );

    PERFORM public.accounting_supplier_bill_insert_lines(
        p_church_id,v_id,p_lines,v_snapshot.functional_currency,v_snapshot.exchange_rate
    );

    INSERT INTO public.accounting_supplier_bill_decisions(
        church_id,supplier_bill_id,actor_user_id,action,from_status,to_status,metadata
    ) VALUES (
        p_church_id,v_id,v_actor,'created',NULL,'draft',
        pg_catalog.jsonb_build_object(
            'bill_reference',v_reference,
            'supplier_invoice_number',v_invoice_number,
            'total_amount',v_snapshot.total_amount,
            'currency_code',pg_catalog.upper(pg_catalog.btrim(p_currency_code))
        )
    );

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        p_church_id,v_actor,'supplier_bill_created','supplier_bill',v_id,
        'Supplier bill draft created. Approval will not make it paid or post a journal.',
        pg_catalog.jsonb_build_object(
            'bill_reference',v_reference,
            'supplier_id',p_supplier_id,
            'supplier_invoice_number',v_invoice_number,
            'total_amount',v_snapshot.total_amount,
            'functional_amount',v_snapshot.functional_amount,
            'currency_code',pg_catalog.upper(pg_catalog.btrim(p_currency_code)),
            'functional_currency',v_snapshot.functional_currency
        )
    );

    RETURN v_id;
END;
$function$;

CREATE FUNCTION public.accounting_update_supplier_bill(
    p_supplier_bill_id uuid,
    p_supplier_id uuid,
    p_supplier_invoice_number text,
    p_invoice_date date,
    p_due_date date,
    p_currency_code text,
    p_description text,
    p_lines jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_church_id uuid;
    v_bill record;
    v_snapshot record;
    v_invoice_number text:=pg_catalog.btrim(COALESCE(p_supplier_invoice_number,''));
BEGIN
    IF v_actor IS NULL OR p_supplier_bill_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and supplier bill are required.'
            USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(v_invoice_number) NOT BETWEEN 1 AND 120
       OR p_invoice_date IS NULL
       OR (p_due_date IS NOT NULL AND p_due_date<p_invoice_date)
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_description,''))) NOT BETWEEN 3 AND 1000 THEN
        RAISE EXCEPTION 'Supplier invoice number, invoice date and description are required; due date cannot precede invoice date.'
            USING ERRCODE='22023';
    END IF;

    SELECT b.church_id INTO v_church_id
      FROM public.accounting_supplier_bills b
     WHERE b.id=p_supplier_bill_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier bill was not found.'
            USING ERRCODE='P0002';
    END IF;
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.bills.manage');

    SELECT b.* INTO v_bill
      FROM public.accounting_supplier_bills b
     WHERE b.church_id=v_church_id AND b.id=p_supplier_bill_id
     FOR UPDATE;
    IF NOT FOUND OR v_bill.status NOT IN ('draft','returned') THEN
        RAISE EXCEPTION 'Only draft or returned supplier bills can be edited.'
            USING ERRCODE='55000';
    END IF;
    IF v_bill.created_by IS DISTINCT FROM v_actor THEN
        RAISE EXCEPTION 'Only the original bill creator may edit a draft or returned supplier bill.'
            USING ERRCODE='42501';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            v_church_id::text||':'||p_supplier_id::text||':'||pg_catalog.lower(v_invoice_number),0
        )
    );
    IF EXISTS (
        SELECT 1 FROM public.accounting_supplier_bills b
        WHERE b.church_id=v_church_id AND b.supplier_id=p_supplier_id
          AND b.supplier_invoice_number_normalized=pg_catalog.lower(v_invoice_number)
          AND b.id<>p_supplier_bill_id
    ) THEN
        RAISE EXCEPTION 'This supplier invoice number has already been recorded for this supplier.'
            USING ERRCODE='23505';
    END IF;

    SELECT * INTO v_snapshot
      FROM public.accounting_supplier_bill_resolve_snapshot(
          v_church_id,p_supplier_id,p_invoice_date,p_currency_code,p_lines
      );

    UPDATE public.accounting_supplier_bills
       SET supplier_id=p_supplier_id,
           supplier_invoice_number=v_invoice_number,
           invoice_date=p_invoice_date,
           due_date=p_due_date,
           description=pg_catalog.btrim(p_description),
           currency_code=pg_catalog.upper(pg_catalog.btrim(p_currency_code)),
           functional_currency=v_snapshot.functional_currency,
           total_amount=v_snapshot.total_amount,
           functional_amount=v_snapshot.functional_amount,
           exchange_rate_id=v_snapshot.exchange_rate_id,
           exchange_rate=v_snapshot.exchange_rate,
           exchange_rate_effective_date=v_snapshot.exchange_rate_effective_date,
           status='draft',
           submitted_by=NULL,
           submitted_at=NULL,
           approved_by=NULL,
           approved_at=NULL,
           updated_by=v_actor
     WHERE church_id=v_church_id AND id=p_supplier_bill_id;

    DELETE FROM public.accounting_supplier_bill_lines
     WHERE church_id=v_church_id AND supplier_bill_id=p_supplier_bill_id;
    PERFORM public.accounting_supplier_bill_insert_lines(
        v_church_id,p_supplier_bill_id,p_lines,
        v_snapshot.functional_currency,v_snapshot.exchange_rate
    );

    INSERT INTO public.accounting_supplier_bill_decisions(
        church_id,supplier_bill_id,actor_user_id,action,from_status,to_status,metadata
    ) VALUES (
        v_church_id,p_supplier_bill_id,v_actor,'updated',v_bill.status,'draft',
        pg_catalog.jsonb_build_object(
            'previous_invoice_number',v_bill.supplier_invoice_number,
            'supplier_invoice_number',v_invoice_number,
            'total_amount',v_snapshot.total_amount,
            'currency_code',pg_catalog.upper(pg_catalog.btrim(p_currency_code))
        )
    );

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        v_church_id,v_actor,'supplier_bill_updated','supplier_bill',p_supplier_bill_id,
        'Supplier bill draft updated; prior review is cleared and independent resubmission is required.',
        pg_catalog.jsonb_build_object(
            'previous_status',v_bill.status,
            'previous_total_amount',v_bill.total_amount,
            'total_amount',v_snapshot.total_amount
        )
    );
END;
$function$;

CREATE FUNCTION public.accounting_submit_supplier_bill(p_supplier_bill_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_church_id uuid;
    v_bill record;
    v_line_count integer;
BEGIN
    IF v_actor IS NULL OR p_supplier_bill_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and supplier bill are required.'
            USING ERRCODE='42501';
    END IF;

    SELECT b.church_id INTO v_church_id
      FROM public.accounting_supplier_bills b
     WHERE b.id=p_supplier_bill_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier bill was not found.'
            USING ERRCODE='P0002';
    END IF;
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.bills.manage');

    SELECT b.* INTO v_bill
      FROM public.accounting_supplier_bills b
     WHERE b.church_id=v_church_id AND b.id=p_supplier_bill_id
     FOR UPDATE;
    IF NOT FOUND OR v_bill.status<>'draft' THEN
        RAISE EXCEPTION 'Only draft supplier bills can be submitted. Returned bills must be corrected and saved first.'
            USING ERRCODE='55000';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_line_count
      FROM public.accounting_supplier_bill_lines l
     WHERE l.church_id=v_church_id AND l.supplier_bill_id=p_supplier_bill_id;
    IF v_line_count<1 OR v_line_count>100 THEN
        RAISE EXCEPTION 'A supplier bill must contain between 1 and 100 allocation lines.'
            USING ERRCODE='23514';
    END IF;

    UPDATE public.accounting_supplier_bills
       SET status='submitted',
           submitted_by=v_actor,
           submitted_at=pg_catalog.clock_timestamp(),
           updated_by=v_actor
     WHERE church_id=v_church_id AND id=p_supplier_bill_id;

    INSERT INTO public.accounting_supplier_bill_decisions(
        church_id,supplier_bill_id,actor_user_id,action,from_status,to_status
    ) VALUES (v_church_id,p_supplier_bill_id,v_actor,'submitted','draft','submitted');

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        v_church_id,v_actor,'supplier_bill_submitted','supplier_bill',p_supplier_bill_id,
        'Supplier bill submitted for independent review. No payment or journal was created.',
        pg_catalog.jsonb_build_object(
            'bill_reference',v_bill.bill_reference,
            'supplier_invoice_number',v_bill.supplier_invoice_number,
            'total_amount',v_bill.total_amount,
            'currency_code',v_bill.currency_code
        )
    );
END;
$function$;

CREATE FUNCTION public.accounting_supplier_bill_review_decision(
    p_supplier_bill_id uuid,
    p_to_status text,
    p_reason text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_church_id uuid;
    v_bill record;
    v_lines jsonb;
    v_snapshot record;
    v_action text;
    v_audit_action text;
BEGIN
    IF v_actor IS NULL OR p_supplier_bill_id IS NULL
       OR p_to_status NOT IN ('approved','returned','rejected') THEN
        RAISE EXCEPTION 'Authentication, supplier bill and a valid review decision are required.'
            USING ERRCODE='42501';
    END IF;
    IF p_to_status IN ('returned','rejected')
       AND pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A review reason of 10 to 500 characters is required.'
            USING ERRCODE='22023';
    END IF;
    IF p_to_status='approved'
       AND p_reason IS NOT NULL AND pg_catalog.length(pg_catalog.btrim(p_reason))>500 THEN
        RAISE EXCEPTION 'Approval notes cannot exceed 500 characters.'
            USING ERRCODE='22023';
    END IF;

    SELECT b.church_id INTO v_church_id
      FROM public.accounting_supplier_bills b
     WHERE b.id=p_supplier_bill_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier bill was not found.'
            USING ERRCODE='P0002';
    END IF;

    -- Serialize the FX revalidation with the same church-level lock used by
    -- exchange-rate approval. Without this lock, a new approved rate could
    -- commit after the snapshot check but before this bill approval commits.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_church_id::text,0)
    );
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.bills.approve');

    SELECT b.* INTO v_bill
      FROM public.accounting_supplier_bills b
     WHERE b.church_id=v_church_id AND b.id=p_supplier_bill_id
     FOR UPDATE;
    IF NOT FOUND OR v_bill.status<>'submitted' THEN
        RAISE EXCEPTION 'Only submitted supplier bills can be approved, returned or rejected.'
            USING ERRCODE='55000';
    END IF;
    IF v_actor=v_bill.created_by OR v_actor=v_bill.submitted_by THEN
        RAISE EXCEPTION 'The original creator and submitter cannot review their own supplier bill.'
            USING ERRCODE='42501';
    END IF;

    -- Re-resolve the submitted native-currency lines against the latest
    -- approved spot rate. A revised rate invalidates the submitted snapshot:
    -- the reviewer must return the bill so the creator can correct/resubmit.
    IF p_to_status='approved' THEN
        SELECT pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'description',l.description,
                'expense_account_id',l.expense_account_id,
                'fund_id',l.fund_id,
                'department_id',l.department_id,
                'amount',l.native_amount
            ) ORDER BY l.line_number
        ) INTO v_lines
          FROM public.accounting_supplier_bill_lines l
         WHERE l.church_id=v_church_id AND l.supplier_bill_id=p_supplier_bill_id;

        SELECT * INTO v_snapshot
          FROM public.accounting_supplier_bill_resolve_snapshot(
              v_church_id,v_bill.supplier_id,v_bill.invoice_date,v_bill.currency_code,v_lines
          );

        IF v_bill.functional_currency IS DISTINCT FROM v_snapshot.functional_currency
           OR v_bill.exchange_rate_id IS DISTINCT FROM v_snapshot.exchange_rate_id
           OR v_bill.exchange_rate IS DISTINCT FROM v_snapshot.exchange_rate
           OR v_bill.exchange_rate_effective_date IS DISTINCT FROM v_snapshot.exchange_rate_effective_date
           OR v_bill.total_amount IS DISTINCT FROM v_snapshot.total_amount
           OR v_bill.functional_amount IS DISTINCT FROM v_snapshot.functional_amount THEN
            RAISE EXCEPTION 'The supplier bill exchange-rate snapshot has changed. Return the bill for correction and resubmission before approving.'
                USING ERRCODE='55000';
        END IF;
    END IF;

    UPDATE public.accounting_supplier_bills
       SET status=p_to_status,
           approved_by=CASE WHEN p_to_status='approved' THEN v_actor ELSE NULL END,
           approved_at=CASE WHEN p_to_status='approved' THEN pg_catalog.clock_timestamp() ELSE NULL END,
           updated_by=v_actor
     WHERE church_id=v_church_id AND id=p_supplier_bill_id;

    v_action:=p_to_status;
    v_audit_action:=CASE p_to_status
        WHEN 'approved' THEN 'supplier_bill_approved'
        WHEN 'returned' THEN 'supplier_bill_returned'
        ELSE 'supplier_bill_rejected'
    END;

    INSERT INTO public.accounting_supplier_bill_decisions(
        church_id,supplier_bill_id,actor_user_id,action,from_status,to_status,reason
    ) VALUES (
        v_church_id,p_supplier_bill_id,v_actor,v_action,'submitted',p_to_status,
        CASE WHEN p_reason IS NULL THEN NULL ELSE pg_catalog.btrim(p_reason) END
    );

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES (
        v_church_id,v_actor,v_audit_action,'supplier_bill',p_supplier_bill_id,
        CASE p_to_status
            WHEN 'approved' THEN 'Supplier bill independently approved. It is not paid and no journal was posted.'
            WHEN 'returned' THEN 'Supplier bill returned for correction.'
            ELSE 'Supplier bill rejected.'
        END,
        pg_catalog.jsonb_build_object(
            'bill_reference',v_bill.bill_reference,
            'supplier_id',v_bill.supplier_id,
            'supplier_invoice_number',v_bill.supplier_invoice_number,
            'reason',NULLIF(pg_catalog.btrim(COALESCE(p_reason,'')),'')
        )
    );
END;
$function$;

CREATE FUNCTION public.accounting_approve_supplier_bill(p_supplier_bill_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    PERFORM public.accounting_supplier_bill_review_decision(p_supplier_bill_id,'approved',NULL);
END;
$function$;

CREATE FUNCTION public.accounting_return_supplier_bill(p_supplier_bill_id uuid,p_reason text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    PERFORM public.accounting_supplier_bill_review_decision(p_supplier_bill_id,'returned',p_reason);
END;
$function$;

CREATE FUNCTION public.accounting_reject_supplier_bill(p_supplier_bill_id uuid,p_reason text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    PERFORM public.accounting_supplier_bill_review_decision(p_supplier_bill_id,'rejected',p_reason);
END;
$function$;

-- ---------------------------------------------------------------------------
-- 5. Privileges: direct reads only; all mutations use the guarded RPC surface
-- ---------------------------------------------------------------------------
ALTER FUNCTION public.accounting_supplier_bill_resolve_snapshot(uuid,uuid,date,text,jsonb) OWNER TO postgres;
ALTER FUNCTION public.accounting_supplier_bill_insert_lines(uuid,uuid,jsonb,text,numeric) OWNER TO postgres;
ALTER FUNCTION public.accounting_guard_supplier_bill_transition() OWNER TO postgres;
ALTER FUNCTION public.accounting_guard_supplier_bill_line_mutation() OWNER TO postgres;
ALTER FUNCTION public.accounting_create_supplier(uuid,text,text,text,text,text,text,text) OWNER TO postgres;
ALTER FUNCTION public.accounting_update_supplier(uuid,text,text,text,text,text,text,text,boolean) OWNER TO postgres;
ALTER FUNCTION public.accounting_create_supplier_bill(uuid,uuid,text,date,date,text,text,jsonb) OWNER TO postgres;
ALTER FUNCTION public.accounting_update_supplier_bill(uuid,uuid,text,date,date,text,text,jsonb) OWNER TO postgres;
ALTER FUNCTION public.accounting_submit_supplier_bill(uuid) OWNER TO postgres;
ALTER FUNCTION public.accounting_supplier_bill_review_decision(uuid,text,text) OWNER TO postgres;
ALTER FUNCTION public.accounting_approve_supplier_bill(uuid) OWNER TO postgres;
ALTER FUNCTION public.accounting_return_supplier_bill(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.accounting_reject_supplier_bill(uuid,text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.accounting_supplier_bill_resolve_snapshot(uuid,uuid,date,text,jsonb)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_supplier_bill_insert_lines(uuid,uuid,jsonb,text,numeric)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_guard_supplier_bill_transition()
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_guard_supplier_bill_line_mutation()
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_supplier_bill_review_decision(uuid,text,text)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_create_supplier(uuid,text,text,text,text,text,text,text)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_update_supplier(uuid,text,text,text,text,text,text,text,boolean)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_create_supplier_bill(uuid,uuid,text,date,date,text,text,jsonb)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_update_supplier_bill(uuid,uuid,text,date,date,text,text,jsonb)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_submit_supplier_bill(uuid)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_approve_supplier_bill(uuid)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_return_supplier_bill(uuid,text)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_reject_supplier_bill(uuid,text)
    FROM PUBLIC,anon,authenticated,service_role;

GRANT EXECUTE ON FUNCTION public.accounting_create_supplier(uuid,text,text,text,text,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_update_supplier(uuid,text,text,text,text,text,text,text,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_create_supplier_bill(uuid,uuid,text,date,date,text,text,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_update_supplier_bill(uuid,uuid,text,date,date,text,text,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_submit_supplier_bill(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_approve_supplier_bill(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_return_supplier_bill(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_reject_supplier_bill(uuid,text) TO authenticated;

ALTER TABLE public.accounting_suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_suppliers FORCE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_supplier_bills ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_supplier_bills FORCE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_supplier_bill_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_supplier_bill_lines FORCE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_supplier_bill_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_supplier_bill_decisions FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.accounting_suppliers,public.accounting_supplier_bills,
    public.accounting_supplier_bill_lines,public.accounting_supplier_bill_decisions
    FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.accounting_suppliers,public.accounting_supplier_bills,
    public.accounting_supplier_bill_lines,public.accounting_supplier_bill_decisions
    TO authenticated;

CREATE POLICY accounting_suppliers_financial_read
    ON public.accounting_suppliers
    FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(church_id,'accounting.bills.read'));

CREATE POLICY accounting_supplier_bills_financial_read
    ON public.accounting_supplier_bills
    FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(church_id,'accounting.bills.read'));

CREATE POLICY accounting_supplier_bill_lines_financial_read
    ON public.accounting_supplier_bill_lines
    FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(church_id,'accounting.bills.read'));

CREATE POLICY accounting_supplier_bill_decisions_financial_read
    ON public.accounting_supplier_bill_decisions
    FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(church_id,'accounting.bills.read'));

-- Keep the entire existing Accounting/Expense audit vocabulary and append only
-- the Supplier Registry and Supplier Bill lifecycle actions/entities.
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
            'expense_request_rejected',
            'supplier_created',
            'supplier_updated',
            'supplier_bill_created',
            'supplier_bill_updated',
            'supplier_bill_submitted',
            'supplier_bill_approved',
            'supplier_bill_returned',
            'supplier_bill_rejected'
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
            'expense_request_decision',
            'supplier',
            'supplier_bill',
            'supplier_bill_line',
            'supplier_bill_decision'
        ]::text[]));

COMMENT ON TABLE public.accounting_suppliers IS
    'Church-scoped supplier directory for V1 supplier bill intake. No payout or bank-account details are stored.';
COMMENT ON TABLE public.accounting_supplier_bills IS
    'Supplier invoice capture and independent approval. An approved bill is not paid and does not create a ledger journal or settlement.';
COMMENT ON TABLE public.accounting_supplier_bill_lines IS
    'Supplier bill expense-account/fund/department allocations with native and functional-currency snapshots.';
COMMENT ON TABLE public.accounting_supplier_bill_decisions IS
    'Append-only supplier bill workflow decisions. Original creator and latest submitter cannot approve, return or reject the same bill.';

COMMENT ON FUNCTION public.accounting_supplier_bill_resolve_snapshot(uuid,uuid,date,text,jsonb) IS
    'Validates active same-church supplier, enabled native currency, ISO minor units, active expense accounts/funds/departments and the approved spot-rate snapshot.';
COMMENT ON FUNCTION public.accounting_supplier_bill_review_decision(uuid,text,text) IS
    'Independently approves, returns or rejects submitted supplier bills. Approval never marks a bill paid and never creates a journal.';

-- Restore only reviewed metadata descriptions. Bill role grants are unchanged.
UPDATE public.church_financial_role_permissions rp
   SET permission_description='Create and manage supplier records and supplier bills. Payment and settlement are a separate release.'
  FROM public.church_financial_roles r
 WHERE rp.role_id=r.id
   AND r.role_code IN ('finance_administrator','accountant')
   AND rp.permission_key='accounting.bills.manage'
   AND rp.permission_description='Create and manage supplier bills and bill payments.';

UPDATE public.church_financial_roles
   SET description='Leads the church Accounting function and manages financial configuration and oversight, including the chart of accounts, funds, departments, accounting settings, native account currencies and FX accounts, church-enabled currencies, exchange-rate drafts, FX valuation preparation and submission, fiscal-year configuration and close preparation/finalization, reconciliation management, and reopening eligible closed accounting periods with an audited reason. Oversees supplier records and bills, including independent bill review where authorized. This V1 supplier-bill release does not authorize, prepare or release supplier payments and does not post journals from bill approval. Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin of the same approved church.'
 WHERE role_code='finance_administrator';

UPDATE public.church_financial_roles
   SET description='Maintains accounting records, prepares and posts authorized journals, manages the chart of accounts, prepares and submits FX valuation runs, generates approved FX valuation journals, and prepares fiscal-year close runs and draft closing journals. Creates supplier records and prepares supplier bills for independent review. Does not authorize its own bills or prepare/release payments; supplier settlement is a separate release.'
 WHERE role_code='accountant';

UPDATE public.church_financial_roles
   SET description='Oversees treasury activity and bank/cash reconciliation, prepares and submits FX valuation runs, generates approved FX valuation journals, approves submitted budgets within delegated controls, and independently reviews eligible submitted supplier bills. Cannot create bills or prepare/release payments; supplier settlement is a separate release.'
 WHERE role_code='treasurer';

COMMIT;
