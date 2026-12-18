-- BelieversMeet platform-owned finance ledger foundation.
-- Initial functional currency: UGX. Additional ISO 4217 currencies are provisioned
-- from the existing shared catalogue and remain disabled until explicitly enabled.
--
-- IMPORTANT:
--   * This ledger is not church accounting. Do not add church_id ownership to
--     platform journal, account, period, FX, or settlement records.
--   * This migration creates the foundation only. It does not capture payments,
--     create live journals, reconcile settlements, or recognize subscription revenue.
--   * Apply first to a disposable PostgreSQL 17 database. Shared Staging requires
--     separate exact-schema review and explicit rollout approval.
--
-- Monetary convention:
--   platform_finance_exchange_rates.rate_value and journal-line
--   conversion_rate_snapshot mean quote-currency units per one base-currency unit.
--   For a foreign-currency journal line, base = transaction currency and quote =
--   platform functional currency. Functional amounts use PostgreSQL numeric ROUND.

BEGIN;

-- ---------------------------------------------------------------------------
-- 0. Fail closed if the expected Staging foundations are not present.
-- ---------------------------------------------------------------------------
DO $preflight$
DECLARE
    v_ugx_count integer;
BEGIN
    IF pg_catalog.to_regnamespace('private') IS NULL THEN
        RAISE EXCEPTION 'Required private schema is missing; reconcile the target database before applying this migration.';
    END IF;

    IF pg_catalog.to_regclass('public.accounting_currency_catalog') IS NULL THEN
        RAISE EXCEPTION 'Required public.accounting_currency_catalog is missing; apply/reconcile the canonical ISO catalogue first.';
    END IF;

    SELECT count(*)
      INTO v_ugx_count
      FROM public.accounting_currency_catalog c
     WHERE c.currency_code = 'UGX'
       AND c.is_current IS TRUE
       AND c.is_platform_supported IS TRUE
       AND c.iso_item_type = 'currency'
       AND c.minor_unit_exponent = 0;

    IF v_ugx_count <> 1 THEN
        RAISE EXCEPTION 'UGX must exist once as a current platform-supported ISO currency with zero minor-unit exponent.';
    END IF;

    IF pg_catalog.to_regclass('private.platform_finance_settings') IS NOT NULL
       OR pg_catalog.to_regclass('private.platform_finance_currencies') IS NOT NULL
       OR pg_catalog.to_regclass('private.platform_finance_exchange_rates') IS NOT NULL
       OR pg_catalog.to_regclass('private.platform_finance_periods') IS NOT NULL
       OR pg_catalog.to_regclass('private.platform_finance_accounts') IS NOT NULL
       OR pg_catalog.to_regclass('private.platform_finance_source_events') IS NOT NULL
       OR pg_catalog.to_regclass('private.platform_finance_journals') IS NOT NULL
       OR pg_catalog.to_regclass('private.platform_finance_journal_lines') IS NOT NULL
       OR pg_catalog.to_regclass('private.platform_finance_audit_log') IS NOT NULL THEN
        RAISE EXCEPTION 'One or more platform finance foundation objects already exist; reconcile before applying this migration.';
    END IF;
END;
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. Platform currency enablement.
--    Reuse the canonical ISO catalogue; do not create a second currency master.
-- ---------------------------------------------------------------------------
CREATE TABLE private.platform_finance_currencies (
    currency_code text PRIMARY KEY,
    is_enabled boolean NOT NULL DEFAULT false,
    enabled_by uuid,
    enabled_at timestamptz,
    disabled_by uuid,
    disabled_at timestamptz,
    change_reason text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT platform_finance_currencies_catalog_fk
        FOREIGN KEY (currency_code)
        REFERENCES public.accounting_currency_catalog(currency_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,

    CONSTRAINT platform_finance_currencies_state_chk
        CHECK (
            (is_enabled IS TRUE AND enabled_at IS NOT NULL AND disabled_at IS NULL)
            OR
            (is_enabled IS FALSE AND (enabled_at IS NULL OR disabled_at IS NOT NULL))
        )
);

INSERT INTO private.platform_finance_currencies (
    currency_code, is_enabled, enabled_at, change_reason
)
SELECT
    c.currency_code,
    c.currency_code = 'UGX',
    CASE WHEN c.currency_code = 'UGX' THEN pg_catalog.clock_timestamp() END,
    CASE
        WHEN c.currency_code = 'UGX'
            THEN 'Initial platform functional currency; enabled during foundation bootstrap.'
        ELSE 'Provisioned from the canonical ISO catalogue; awaiting explicit platform enablement.'
    END
FROM public.accounting_currency_catalog c
WHERE c.is_current IS TRUE
  AND c.is_platform_supported IS TRUE
  AND c.iso_item_type = 'currency'
  AND c.minor_unit_exponent IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 2. Singleton platform finance settings.
--    Legal entity/fiscal policy remain unset until approved configuration.
-- ---------------------------------------------------------------------------
CREATE TABLE private.platform_finance_settings (
    singleton_id smallint PRIMARY KEY DEFAULT 1,
    functional_currency_code text NOT NULL,
    legal_entity_name text,
    timezone_name text,
    fiscal_year_start_month smallint,
    fx_rate_max_age_days smallint,
    posting_enabled boolean NOT NULL DEFAULT false,
    setup_status text NOT NULL DEFAULT 'setup_required',
    functional_currency_locked_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT platform_finance_settings_singleton_chk
        CHECK (singleton_id = 1),
    CONSTRAINT platform_finance_settings_currency_fk
        FOREIGN KEY (functional_currency_code)
        REFERENCES private.platform_finance_currencies(currency_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_settings_fiscal_month_chk
        CHECK (fiscal_year_start_month IS NULL OR fiscal_year_start_month BETWEEN 1 AND 12),
    CONSTRAINT platform_finance_settings_fx_age_chk
        CHECK (fx_rate_max_age_days IS NULL OR fx_rate_max_age_days BETWEEN 0 AND 365),
    CONSTRAINT platform_finance_settings_status_chk
        CHECK (setup_status IN ('setup_required','configuration_review','ready','suspended')),
    CONSTRAINT platform_finance_settings_legal_name_chk
        CHECK (legal_entity_name IS NULL OR length(pg_catalog.btrim(legal_entity_name)) BETWEEN 1 AND 200)
);

INSERT INTO private.platform_finance_settings (
    singleton_id, functional_currency_code, setup_status, posting_enabled
) VALUES (1, 'UGX', 'setup_required', false);

-- ---------------------------------------------------------------------------
-- 3. Platform accounting periods.
-- ---------------------------------------------------------------------------
CREATE TABLE private.platform_finance_periods (
    period_id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    period_code text NOT NULL UNIQUE,
    period_type text NOT NULL,
    period_start date NOT NULL,
    period_end date NOT NULL,
    status text NOT NULL DEFAULT 'draft',
    created_by uuid NOT NULL,
    opened_by uuid,
    opened_at timestamptz,
    closed_by uuid,
    closed_at timestamptz,
    locked_by uuid,
    locked_at timestamptz,
    change_reason text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT platform_finance_periods_code_chk
        CHECK (period_code ~ '^[A-Z0-9][A-Z0-9._/-]{1,39}$'),
    CONSTRAINT platform_finance_periods_type_chk
        CHECK (period_type IN ('monthly','quarterly','annual','adjustment','custom')),
    CONSTRAINT platform_finance_periods_dates_chk
        CHECK (period_end >= period_start),
    CONSTRAINT platform_finance_periods_status_chk
        CHECK (status IN ('draft','open','closed','locked')),
    CONSTRAINT platform_finance_periods_opened_chk
        CHECK (status NOT IN ('open','closed','locked') OR (opened_by IS NOT NULL AND opened_at IS NOT NULL)),
    CONSTRAINT platform_finance_periods_closed_chk
        CHECK (status NOT IN ('closed','locked') OR (closed_by IS NOT NULL AND closed_at IS NOT NULL)),
    CONSTRAINT platform_finance_periods_locked_chk
        CHECK (status <> 'locked' OR (locked_by IS NOT NULL AND locked_at IS NOT NULL))
);

CREATE INDEX platform_finance_periods_status_dates_idx
    ON private.platform_finance_periods (status, period_start, period_end);

-- ---------------------------------------------------------------------------
-- 4. Platform chart of accounts. No account codes/balances are fabricated.
-- ---------------------------------------------------------------------------
CREATE TABLE private.platform_finance_accounts (
    account_id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    account_code text NOT NULL UNIQUE,
    account_name text NOT NULL,
    account_type text NOT NULL,
    normal_balance text NOT NULL,
    currency_policy text NOT NULL DEFAULT 'functional_only',
    currency_code text,
    is_system_account boolean NOT NULL DEFAULT false,
    system_key text,
    is_active boolean NOT NULL DEFAULT true,
    allow_direct_posting boolean NOT NULL DEFAULT true,
    created_by uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT platform_finance_accounts_code_chk
        CHECK (account_code ~ '^[A-Z0-9][A-Z0-9._-]{1,31}$'),
    CONSTRAINT platform_finance_accounts_name_chk
        CHECK (length(pg_catalog.btrim(account_name)) BETWEEN 1 AND 160),
    CONSTRAINT platform_finance_accounts_type_chk
        CHECK (account_type IN ('asset','liability','equity','revenue','expense')),
    CONSTRAINT platform_finance_accounts_normal_chk
        CHECK (
            (account_type IN ('asset','expense') AND normal_balance = 'debit')
            OR
            (account_type IN ('liability','equity','revenue') AND normal_balance = 'credit')
        ),
    CONSTRAINT platform_finance_accounts_currency_policy_chk
        CHECK (
            (currency_policy IN ('functional_only','any_enabled_currency') AND currency_code IS NULL)
            OR
            (currency_policy = 'single_currency' AND currency_code IS NOT NULL)
        ),
    CONSTRAINT platform_finance_accounts_currency_fk
        FOREIGN KEY (currency_code)
        REFERENCES private.platform_finance_currencies(currency_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_accounts_system_key_chk
        CHECK ((is_system_account IS TRUE AND system_key IS NOT NULL)
            OR (is_system_account IS FALSE AND system_key IS NULL)),
    CONSTRAINT platform_finance_accounts_system_key_uq UNIQUE (system_key)
);

-- ---------------------------------------------------------------------------
-- 5. Platform exchange rates. Base = native/source currency; quote = target
--    functional currency; rate_value = quote units for one base unit.
-- ---------------------------------------------------------------------------
CREATE TABLE private.platform_finance_exchange_rates (
    rate_id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    base_currency_code text NOT NULL,
    quote_currency_code text NOT NULL,
    effective_date date NOT NULL,
    rate_type text NOT NULL,
    rate_value numeric(38,18) NOT NULL,
    rate_source text NOT NULL,
    source_reference text,
    source_kind text NOT NULL,
    revision_no integer NOT NULL DEFAULT 1,
    status text NOT NULL DEFAULT 'draft',
    created_by uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    submitted_by uuid,
    submitted_at timestamptz,
    approved_by uuid,
    approved_at timestamptz,
    supersedes_rate_id uuid,
    change_reason text NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT platform_finance_exchange_rates_base_fk
        FOREIGN KEY (base_currency_code)
        REFERENCES private.platform_finance_currencies(currency_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_exchange_rates_quote_fk
        FOREIGN KEY (quote_currency_code)
        REFERENCES private.platform_finance_currencies(currency_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_exchange_rates_supersedes_fk
        FOREIGN KEY (supersedes_rate_id)
        REFERENCES private.platform_finance_exchange_rates(rate_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_exchange_rates_pair_chk
        CHECK (base_currency_code <> quote_currency_code),
    CONSTRAINT platform_finance_exchange_rates_positive_chk
        CHECK (rate_value > 0 AND rate_value < 100000000000000000000),
    CONSTRAINT platform_finance_exchange_rates_type_chk
        CHECK (rate_type IN ('spot','average','closing','historical','provider_settlement')),
    CONSTRAINT platform_finance_exchange_rates_source_kind_chk
        CHECK (source_kind IN ('manual','official_source','provider','bank_statement','system')),
    CONSTRAINT platform_finance_exchange_rates_source_chk
        CHECK (length(pg_catalog.btrim(rate_source)) BETWEEN 1 AND 160),
    CONSTRAINT platform_finance_exchange_rates_revision_chk
        CHECK (revision_no > 0),
    CONSTRAINT platform_finance_exchange_rates_status_chk
        CHECK (status IN ('draft','submitted','approved','rejected','superseded')),
    CONSTRAINT platform_finance_exchange_rates_approval_chk
        CHECK (
            status NOT IN ('approved','superseded')
            OR
            (approved_by IS NOT NULL AND approved_at IS NOT NULL AND approved_by = created_by)
        ),
    CONSTRAINT platform_finance_exchange_rates_reason_chk
        CHECK (length(pg_catalog.btrim(change_reason)) BETWEEN 1 AND 500),
    CONSTRAINT platform_finance_exchange_rates_revision_uq
        UNIQUE (base_currency_code, quote_currency_code, effective_date, rate_type, revision_no)
);

CREATE UNIQUE INDEX platform_finance_exchange_rates_one_approved_revision_idx
    ON private.platform_finance_exchange_rates
       (base_currency_code, quote_currency_code, effective_date, rate_type)
    WHERE status = 'approved';

CREATE INDEX platform_finance_exchange_rates_lookup_idx
    ON private.platform_finance_exchange_rates
       (base_currency_code, quote_currency_code, rate_type, effective_date DESC, revision_no DESC)
    WHERE status = 'approved';

-- ---------------------------------------------------------------------------
-- 6. Immutable verified business/provider source-event ledger.
--    No raw provider payloads or secrets are stored here.
-- ---------------------------------------------------------------------------
CREATE TABLE private.platform_finance_source_events (
    source_event_id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    provider_code text NOT NULL,
    event_type text NOT NULL,
    provider_event_key text NOT NULL,
    idempotency_key text NOT NULL,
    provider_reference text,
    provider_tracking_id text,
    customer_church_id uuid,
    customer_invoice_id uuid,
    customer_payment_id uuid,
    transaction_currency_code text NOT NULL,
    transaction_amount numeric(38,12) NOT NULL,
    minor_unit_exponent_snapshot smallint NOT NULL,
    payload_sha256 text NOT NULL,
    status text NOT NULL DEFAULT 'received',
    received_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    verified_at timestamptz,
    verified_by uuid,
    verification_source text,
    review_reason text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT platform_finance_source_events_provider_chk
        CHECK (provider_code IN ('pesapal','flutterwave','manual','bank','fx')),
    CONSTRAINT platform_finance_source_events_type_chk
        CHECK (event_type IN (
            'subscription_payment','provider_settlement','provider_fee',
            'refund','chargeback','fx_adjustment','manual_adjustment'
        )),
    CONSTRAINT platform_finance_source_events_provider_key_uq
        UNIQUE (provider_code, provider_event_key),
    CONSTRAINT platform_finance_source_events_idempotency_uq
        UNIQUE (provider_code, idempotency_key),
    CONSTRAINT platform_finance_source_events_currency_fk
        FOREIGN KEY (transaction_currency_code)
        REFERENCES private.platform_finance_currencies(currency_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_source_events_amount_chk
        CHECK (
            transaction_amount > 0
            AND transaction_amount < 100000000000000000000000000
            AND minor_unit_exponent_snapshot BETWEEN 0 AND 4
            AND transaction_amount = pg_catalog.round(transaction_amount, minor_unit_exponent_snapshot)
        ),
    CONSTRAINT platform_finance_source_events_hash_chk
        CHECK (payload_sha256 ~ '^[0-9a-f]{64}$'),
    CONSTRAINT platform_finance_source_events_status_chk
        CHECK (status IN ('received','verified','requires_review','rejected','journaled')),
    CONSTRAINT platform_finance_source_events_verified_chk
        CHECK (
            status NOT IN ('verified','journaled')
            OR (verified_at IS NOT NULL AND length(pg_catalog.btrim(verification_source)) > 0)
        )
);

CREATE INDEX platform_finance_source_events_customer_idx
    ON private.platform_finance_source_events
       (customer_church_id, received_at DESC);

CREATE INDEX platform_finance_source_events_status_idx
    ON private.platform_finance_source_events (status, received_at);

-- ---------------------------------------------------------------------------
-- 7. Platform journal headers and double-entry lines.
-- ---------------------------------------------------------------------------
CREATE TABLE private.platform_finance_journals (
    journal_id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    journal_number bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
    journal_date date NOT NULL,
    period_id uuid NOT NULL,
    journal_type text NOT NULL,
    source_event_id uuid UNIQUE,
    reversal_of_journal_id uuid UNIQUE,
    functional_currency_code text NOT NULL,
    functional_currency_exponent_snapshot smallint NOT NULL,
    description text NOT NULL,
    status text NOT NULL DEFAULT 'draft',
    created_by uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    submitted_by uuid,
    submitted_at timestamptz,
    approved_by uuid,
    approved_at timestamptz,
    posted_by uuid,
    posted_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT platform_finance_journals_period_fk
        FOREIGN KEY (period_id)
        REFERENCES private.platform_finance_periods(period_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_journals_source_fk
        FOREIGN KEY (source_event_id)
        REFERENCES private.platform_finance_source_events(source_event_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_journals_reversal_fk
        FOREIGN KEY (reversal_of_journal_id)
        REFERENCES private.platform_finance_journals(journal_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_journals_currency_fk
        FOREIGN KEY (functional_currency_code)
        REFERENCES private.platform_finance_currencies(currency_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_journals_type_chk
        CHECK (journal_type IN (
            'manual','subscription_receipt','settlement','fee','refund',
            'chargeback','fx_valuation','reversal','adjustment'
        )),
    CONSTRAINT platform_finance_journals_source_type_chk
        CHECK (
            (journal_type IN ('manual','reversal','adjustment') )
            OR source_event_id IS NOT NULL
        ),
    CONSTRAINT platform_finance_journals_reversal_type_chk
        CHECK (
            (journal_type = 'reversal' AND reversal_of_journal_id IS NOT NULL)
            OR
            (journal_type <> 'reversal' AND reversal_of_journal_id IS NULL)
        ),
    CONSTRAINT platform_finance_journals_currency_exponent_chk
        CHECK (functional_currency_exponent_snapshot BETWEEN 0 AND 4),
    CONSTRAINT platform_finance_journals_description_chk
        CHECK (length(pg_catalog.btrim(description)) BETWEEN 1 AND 500),
    CONSTRAINT platform_finance_journals_status_chk
        CHECK (status IN ('draft','submitted','approved','posted','voided')),
    CONSTRAINT platform_finance_journals_submitted_chk
        CHECK (status NOT IN ('submitted','approved','posted')
            OR (submitted_by IS NOT NULL AND submitted_at IS NOT NULL AND submitted_by = created_by)),
    CONSTRAINT platform_finance_journals_approved_chk
        CHECK (status NOT IN ('approved','posted')
            OR (approved_by IS NOT NULL AND approved_at IS NOT NULL AND approved_by = created_by)),
    CONSTRAINT platform_finance_journals_posted_chk
        CHECK (status <> 'posted'
            OR (posted_by IS NOT NULL AND posted_at IS NOT NULL AND posted_by = created_by))
);

CREATE INDEX platform_finance_journals_date_status_idx
    ON private.platform_finance_journals (journal_date, status);

CREATE INDEX platform_finance_journals_period_idx
    ON private.platform_finance_journals (period_id, journal_date);

CREATE TABLE private.platform_finance_journal_lines (
    journal_line_id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    journal_id uuid NOT NULL,
    line_number integer NOT NULL,
    account_id uuid NOT NULL,
    line_description text NOT NULL,
    transaction_currency_code text NOT NULL,
    transaction_minor_unit_exponent_snapshot smallint NOT NULL,
    native_debit numeric(38,12) NOT NULL DEFAULT 0,
    native_credit numeric(38,12) NOT NULL DEFAULT 0,
    functional_currency_code text NOT NULL,
    functional_minor_unit_exponent_snapshot smallint NOT NULL,
    conversion_rate_snapshot numeric(38,18) NOT NULL DEFAULT 1,
    exchange_rate_id uuid,
    functional_debit numeric(38,12) NOT NULL DEFAULT 0,
    functional_credit numeric(38,12) NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT platform_finance_journal_lines_journal_fk
        FOREIGN KEY (journal_id)
        REFERENCES private.platform_finance_journals(journal_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_journal_lines_account_fk
        FOREIGN KEY (account_id)
        REFERENCES private.platform_finance_accounts(account_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_journal_lines_transaction_currency_fk
        FOREIGN KEY (transaction_currency_code)
        REFERENCES private.platform_finance_currencies(currency_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_journal_lines_rate_fk
        FOREIGN KEY (exchange_rate_id)
        REFERENCES private.platform_finance_exchange_rates(rate_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT platform_finance_journal_lines_number_chk
        CHECK (line_number > 0),
    CONSTRAINT platform_finance_journal_lines_description_chk
        CHECK (length(pg_catalog.btrim(line_description)) BETWEEN 1 AND 500),
    CONSTRAINT platform_finance_journal_lines_exponents_chk
        CHECK (
            transaction_minor_unit_exponent_snapshot BETWEEN 0 AND 4
            AND functional_minor_unit_exponent_snapshot BETWEEN 0 AND 4
        ),
    CONSTRAINT platform_finance_journal_lines_rate_chk
        CHECK (
            conversion_rate_snapshot > 0
            AND conversion_rate_snapshot < 100000000000000000000
        ),
    CONSTRAINT platform_finance_journal_lines_amounts_chk
        CHECK (
            native_debit >= 0 AND native_credit >= 0
            AND functional_debit >= 0 AND functional_credit >= 0
            AND native_debit < 100000000000000000000000000
            AND native_credit < 100000000000000000000000000
            AND functional_debit < 100000000000000000000000000
            AND functional_credit < 100000000000000000000000000
            AND (
                (native_debit > 0 AND native_credit = 0
                 AND functional_debit > 0 AND functional_credit = 0)
                OR
                (native_credit > 0 AND native_debit = 0
                 AND functional_credit > 0 AND functional_debit = 0)
            )
            AND native_debit = pg_catalog.round(native_debit, transaction_minor_unit_exponent_snapshot)
            AND native_credit = pg_catalog.round(native_credit, transaction_minor_unit_exponent_snapshot)
            AND functional_debit = pg_catalog.round(functional_debit, functional_minor_unit_exponent_snapshot)
            AND functional_credit = pg_catalog.round(functional_credit, functional_minor_unit_exponent_snapshot)
        ),
    CONSTRAINT platform_finance_journal_lines_number_uq UNIQUE (journal_id, line_number)
);

CREATE INDEX platform_finance_journal_lines_account_idx
    ON private.platform_finance_journal_lines (account_id, journal_id);

CREATE INDEX platform_finance_journal_lines_currency_idx
    ON private.platform_finance_journal_lines (transaction_currency_code, journal_id);

-- ---------------------------------------------------------------------------
-- 8. Append-only platform finance audit log.
-- ---------------------------------------------------------------------------
CREATE TABLE private.platform_finance_audit_log (
    audit_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    actor_user_id uuid,
    database_role text NOT NULL DEFAULT CURRENT_USER,
    action text NOT NULL,
    entity_type text NOT NULL,
    entity_id text,
    reason text,
    before_data jsonb,
    after_data jsonb,

    CONSTRAINT platform_finance_audit_action_chk
        CHECK (action IN ('INSERT','UPDATE','DELETE','BOOTSTRAP')),
    CONSTRAINT platform_finance_audit_entity_chk
        CHECK (length(pg_catalog.btrim(entity_type)) BETWEEN 1 AND 100)
);

-- ---------------------------------------------------------------------------
-- 9. Guard and audit trigger functions. No SECURITY DEFINER functions are
--    introduced. Functions are schema-qualified and have an empty search_path.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.platform_finance_audit_row()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_row jsonb;
    v_actor_text text;
    v_actor uuid;
    v_entity_id text;
BEGIN
    v_row := CASE WHEN TG_OP = 'DELETE' THEN pg_catalog.to_jsonb(OLD) ELSE pg_catalog.to_jsonb(NEW) END;

    v_actor_text := COALESCE(
        NULLIF(pg_catalog.current_setting('app.platform_finance_actor_user_id', true), ''),
        NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')
    );
    IF v_actor_text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_actor := v_actor_text::uuid;
    END IF;

    v_entity_id := COALESCE(
        v_row ->> 'journal_id',
        v_row ->> 'journal_line_id',
        v_row ->> 'source_event_id',
        v_row ->> 'period_id',
        v_row ->> 'rate_id',
        v_row ->> 'account_id',
        v_row ->> 'currency_code',
        v_row ->> 'singleton_id'
    );

    INSERT INTO private.platform_finance_audit_log (
        actor_user_id, database_role, action, entity_type, entity_id,
        reason, before_data, after_data
    ) VALUES (
        v_actor, CURRENT_USER, TG_OP, TG_TABLE_NAME, v_entity_id,
        NULLIF(pg_catalog.current_setting('app.platform_finance_reason', true), ''),
        CASE WHEN TG_OP IN ('UPDATE','DELETE') THEN pg_catalog.to_jsonb(OLD) END,
        CASE WHEN TG_OP IN ('INSERT','UPDATE') THEN pg_catalog.to_jsonb(NEW) END
    );

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_audit_log_immutable()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Platform finance audit records are append-only.';
END;
$function$;

CREATE FUNCTION private.platform_finance_settings_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_enabled boolean;
BEGIN
    SELECT c.is_enabled
      INTO v_enabled
      FROM private.platform_finance_currencies c
     WHERE c.currency_code = NEW.functional_currency_code;

    IF v_enabled IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Platform functional currency % is not enabled.', NEW.functional_currency_code;
    END IF;

    IF TG_OP = 'UPDATE'
       AND NEW.functional_currency_code IS DISTINCT FROM OLD.functional_currency_code
       AND EXISTS (
           SELECT 1
             FROM private.platform_finance_journals j
            WHERE j.status = 'posted'
       ) THEN
        RAISE EXCEPTION 'Platform functional currency cannot be changed after the first posted journal.';
    END IF;

    IF NEW.timezone_name IS NOT NULL
       AND NOT EXISTS (
           SELECT 1
             FROM pg_catalog.pg_timezone_names z
            WHERE z.name = NEW.timezone_name
       ) THEN
        RAISE EXCEPTION 'Unknown platform timezone: %', NEW.timezone_name;
    END IF;

    IF NEW.posting_enabled IS TRUE
       AND (
           NULLIF(pg_catalog.btrim(NEW.legal_entity_name), '') IS NULL
           OR NEW.timezone_name IS NULL
           OR NEW.fiscal_year_start_month IS NULL
           OR NEW.setup_status <> 'ready'
       ) THEN
        RAISE EXCEPTION 'Posting cannot be enabled until legal entity, timezone, fiscal calendar and setup review are complete.';
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_currency_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_supported boolean;
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.currency_code IS DISTINCT FROM OLD.currency_code THEN
        RAISE EXCEPTION 'A platform currency code is immutable; disable the old code and provision a new catalogue item.';
    END IF;

    SELECT (c.is_current IS TRUE
            AND c.is_platform_supported IS TRUE
            AND c.iso_item_type = 'currency'
            AND c.minor_unit_exponent IS NOT NULL
            AND c.minor_unit_exponent BETWEEN 0 AND 4)
      INTO v_supported
      FROM public.accounting_currency_catalog c
     WHERE c.currency_code = NEW.currency_code;

    IF v_supported IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Currency % is not a current, platform-supported ISO currency.', NEW.currency_code;
    END IF;

    IF TG_OP = 'UPDATE' AND NEW.is_enabled IS DISTINCT FROM OLD.is_enabled THEN
        IF NULLIF(pg_catalog.btrim(NEW.change_reason), '') IS NULL THEN
            RAISE EXCEPTION 'A reason is required to enable or disable platform currency %.', NEW.currency_code;
        END IF;

        IF NEW.is_enabled IS TRUE THEN
            IF NEW.enabled_by IS NULL OR NEW.enabled_at IS NULL THEN
                RAISE EXCEPTION 'Enabling a currency requires an actor and timestamp.';
            END IF;
            NEW.disabled_by := NULL;
            NEW.disabled_at := NULL;
        ELSE
            IF NEW.disabled_by IS NULL OR NEW.disabled_at IS NULL THEN
                RAISE EXCEPTION 'Disabling a currency requires an actor and timestamp.';
            END IF;
            IF EXISTS (
                SELECT 1
                  FROM private.platform_finance_settings s
                 WHERE s.functional_currency_code = NEW.currency_code
            ) THEN
                RAISE EXCEPTION 'The current platform functional currency cannot be disabled.';
            END IF;
        END IF;
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_period_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_unfinished_journals bigint;
BEGIN
    -- Serialize period creation and lifecycle changes, including overlap checks.
    PERFORM pg_catalog.pg_advisory_xact_lock(642001, 1);

    IF TG_OP = 'UPDATE' THEN
        IF OLD.status = 'locked' THEN
            RAISE EXCEPTION 'A locked platform accounting period is immutable.';
        END IF;

        IF NEW.period_id IS DISTINCT FROM OLD.period_id
           OR NEW.period_code IS DISTINCT FROM OLD.period_code
           OR NEW.period_type IS DISTINCT FROM OLD.period_type
           OR NEW.period_start IS DISTINCT FROM OLD.period_start
           OR NEW.period_end IS DISTINCT FROM OLD.period_end
           OR NEW.created_by IS DISTINCT FROM OLD.created_by
           OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
            RAISE EXCEPTION 'Platform accounting period identity and date range are immutable.';
        END IF;

        IF OLD.opened_by IS NOT NULL
           AND (NEW.opened_by IS DISTINCT FROM OLD.opened_by
                OR NEW.opened_at IS DISTINCT FROM OLD.opened_at) THEN
            RAISE EXCEPTION 'Platform accounting period opening metadata is immutable.';
        END IF;

        IF OLD.closed_by IS NOT NULL
           AND (NEW.closed_by IS DISTINCT FROM OLD.closed_by
                OR NEW.closed_at IS DISTINCT FROM OLD.closed_at) THEN
            RAISE EXCEPTION 'Platform accounting period closing metadata is immutable.';
        END IF;

        IF OLD.locked_by IS NOT NULL
           AND (NEW.locked_by IS DISTINCT FROM OLD.locked_by
                OR NEW.locked_at IS DISTINCT FROM OLD.locked_at) THEN
            RAISE EXCEPTION 'Platform accounting period lock metadata is immutable.';
        END IF;

        IF NEW.status IS DISTINCT FROM OLD.status
           AND NOT (
               (OLD.status = 'draft' AND NEW.status = 'open')
               OR (OLD.status = 'open' AND NEW.status = 'closed')
               OR (OLD.status = 'closed' AND NEW.status = 'locked')
           ) THEN
            RAISE EXCEPTION 'Invalid platform accounting period transition: % to %.', OLD.status, NEW.status;
        END IF;

        IF OLD.status = 'draft' AND NEW.status = 'open' THEN
            IF NEW.opened_by IS NULL OR NEW.opened_at IS NULL
               OR NEW.closed_by IS NOT NULL OR NEW.closed_at IS NOT NULL
               OR NEW.locked_by IS NOT NULL OR NEW.locked_at IS NOT NULL THEN
                RAISE EXCEPTION 'Opening a platform accounting period requires only opening actor metadata.';
            END IF;
        ELSIF OLD.status = 'open' AND NEW.status = 'closed' THEN
            IF NEW.opened_by IS DISTINCT FROM OLD.opened_by
               OR NEW.opened_at IS DISTINCT FROM OLD.opened_at
               OR NEW.closed_by IS NULL OR NEW.closed_at IS NULL
               OR NEW.locked_by IS NOT NULL OR NEW.locked_at IS NOT NULL THEN
                RAISE EXCEPTION 'Closing a platform accounting period requires immutable opening metadata and new closing metadata.';
            END IF;

            SELECT count(*)
              INTO v_unfinished_journals
              FROM private.platform_finance_journals j
             WHERE j.period_id = OLD.period_id
               AND j.status NOT IN ('posted', 'voided');

            IF v_unfinished_journals > 0 THEN
                RAISE EXCEPTION 'A platform accounting period cannot be closed while % journal(s) remain unfinished.', v_unfinished_journals;
            END IF;
        ELSIF OLD.status = 'closed' AND NEW.status = 'locked' THEN
            IF NEW.opened_by IS DISTINCT FROM OLD.opened_by
               OR NEW.opened_at IS DISTINCT FROM OLD.opened_at
               OR NEW.closed_by IS DISTINCT FROM OLD.closed_by
               OR NEW.closed_at IS DISTINCT FROM OLD.closed_at
               OR NEW.locked_by IS NULL OR NEW.locked_at IS NULL THEN
                RAISE EXCEPTION 'Locking a platform accounting period requires immutable opening/closing metadata and new lock metadata.';
            END IF;
        ELSIF NEW.status IS NOT DISTINCT FROM OLD.status
          AND (NEW.opened_by IS DISTINCT FROM OLD.opened_by
               OR NEW.opened_at IS DISTINCT FROM OLD.opened_at
               OR NEW.closed_by IS DISTINCT FROM OLD.closed_by
               OR NEW.closed_at IS DISTINCT FROM OLD.closed_at
               OR NEW.locked_by IS DISTINCT FROM OLD.locked_by
               OR NEW.locked_at IS DISTINCT FROM OLD.locked_at) THEN
            RAISE EXCEPTION 'Platform accounting period lifecycle metadata may change only during its matching status transition.';
        END IF;
    ELSE
        IF NEW.status <> 'draft'
           OR NEW.opened_by IS NOT NULL OR NEW.opened_at IS NOT NULL
           OR NEW.closed_by IS NOT NULL OR NEW.closed_at IS NOT NULL
           OR NEW.locked_by IS NOT NULL OR NEW.locked_at IS NOT NULL THEN
            RAISE EXCEPTION 'A platform accounting period must be created as a clean draft.';
        END IF;
    END IF;

    IF NEW.status IN ('open','closed','locked')
       AND (NEW.opened_by IS NULL OR NEW.opened_at IS NULL) THEN
        RAISE EXCEPTION 'Opening a platform accounting period requires actor and timestamp.';
    END IF;

    IF NEW.status IN ('closed','locked')
       AND (NEW.closed_by IS NULL OR NEW.closed_at IS NULL) THEN
        RAISE EXCEPTION 'Closing a platform accounting period requires actor and timestamp.';
    END IF;

    IF NEW.status = 'locked'
       AND (NEW.locked_by IS NULL OR NEW.locked_at IS NULL) THEN
        RAISE EXCEPTION 'Locking a platform accounting period requires actor and timestamp.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.platform_finance_periods p
         WHERE p.period_id IS DISTINCT FROM NEW.period_id
           AND NEW.period_start <= p.period_end
           AND NEW.period_end >= p.period_start
    ) THEN
        RAISE EXCEPTION 'Platform accounting periods may not overlap.';
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_exchange_rate_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_base_enabled boolean;
    v_quote_enabled boolean;
    v_previous private.platform_finance_exchange_rates%ROWTYPE;
    v_next_revision_no integer;
BEGIN
    IF TG_OP = 'INSERT' THEN
        PERFORM pg_catalog.pg_advisory_xact_lock(
            pg_catalog.hashtextextended(
                NEW.base_currency_code || '|' || NEW.quote_currency_code || '|' ||
                pg_catalog.to_char(NEW.effective_date, 'YYYYMMDD') || '|' || NEW.rate_type,
                0
            )
        );

        IF NEW.status <> 'draft' THEN
            RAISE EXCEPTION 'Exchange rates must be created in draft status.';
        END IF;
        IF NEW.created_by IS NULL THEN
            RAISE EXCEPTION 'Exchange rate creator is required.';
        END IF;

        SELECT is_enabled INTO v_base_enabled
          FROM private.platform_finance_currencies
         WHERE currency_code = NEW.base_currency_code;
        SELECT is_enabled INTO v_quote_enabled
          FROM private.platform_finance_currencies
         WHERE currency_code = NEW.quote_currency_code;
        IF v_base_enabled IS DISTINCT FROM true OR v_quote_enabled IS DISTINCT FROM true THEN
            RAISE EXCEPTION 'Both currencies must be enabled before creating a platform exchange rate.';
        END IF;

        SELECT COALESCE(pg_catalog.max(r.revision_no), 0) + 1
          INTO v_next_revision_no
          FROM private.platform_finance_exchange_rates r
         WHERE r.base_currency_code = NEW.base_currency_code
           AND r.quote_currency_code = NEW.quote_currency_code
           AND r.effective_date = NEW.effective_date
           AND r.rate_type = NEW.rate_type;

        IF NEW.revision_no <> v_next_revision_no THEN
            RAISE EXCEPTION 'A platform exchange-rate revision must use the next available revision number (%).', v_next_revision_no;
        END IF;

        IF NEW.supersedes_rate_id IS NOT NULL THEN
            SELECT * INTO v_previous
              FROM private.platform_finance_exchange_rates r
             WHERE r.rate_id = NEW.supersedes_rate_id
             FOR UPDATE;

            IF NOT FOUND
               OR v_previous.status <> 'approved'
               OR v_previous.base_currency_code <> NEW.base_currency_code
               OR v_previous.quote_currency_code <> NEW.quote_currency_code
               OR v_previous.effective_date <> NEW.effective_date
               OR v_previous.rate_type <> NEW.rate_type
               OR NEW.revision_no <= v_previous.revision_no THEN
                RAISE EXCEPTION 'A replacement FX rate must reference the current approved prior revision for the same pair, date and rate type.';
            END IF;

            IF EXISTS (
                SELECT 1
                  FROM private.platform_finance_exchange_rates r
                 WHERE r.supersedes_rate_id = NEW.supersedes_rate_id
                   AND r.status IN ('draft','submitted')
            ) THEN
                RAISE EXCEPTION 'A pending replacement already exists for this approved FX revision.';
            END IF;
        END IF;
    ELSE
        IF NEW.rate_id IS DISTINCT FROM OLD.rate_id
           OR NEW.base_currency_code IS DISTINCT FROM OLD.base_currency_code
           OR NEW.quote_currency_code IS DISTINCT FROM OLD.quote_currency_code
           OR NEW.effective_date IS DISTINCT FROM OLD.effective_date
           OR NEW.rate_type IS DISTINCT FROM OLD.rate_type
           OR NEW.rate_value IS DISTINCT FROM OLD.rate_value
           OR NEW.rate_source IS DISTINCT FROM OLD.rate_source
           OR NEW.source_reference IS DISTINCT FROM OLD.source_reference
           OR NEW.source_kind IS DISTINCT FROM OLD.source_kind
           OR NEW.revision_no IS DISTINCT FROM OLD.revision_no
           OR NEW.supersedes_rate_id IS DISTINCT FROM OLD.supersedes_rate_id
           OR NEW.created_by IS DISTINCT FROM OLD.created_by
           OR NEW.created_at IS DISTINCT FROM OLD.created_at
           OR NEW.change_reason IS DISTINCT FROM OLD.change_reason THEN
            RAISE EXCEPTION 'Exchange-rate values and revision lineage are immutable; create a new revision instead.';
        END IF;

        IF OLD.status IN ('submitted','approved','superseded')
           AND (NEW.submitted_by IS DISTINCT FROM OLD.submitted_by
                OR NEW.submitted_at IS DISTINCT FROM OLD.submitted_at) THEN
            RAISE EXCEPTION 'Exchange-rate submission metadata is immutable.';
        END IF;

        IF OLD.status IN ('approved','superseded')
           AND (NEW.approved_by IS DISTINCT FROM OLD.approved_by
                OR NEW.approved_at IS DISTINCT FROM OLD.approved_at) THEN
            RAISE EXCEPTION 'Exchange-rate approval metadata is immutable.';
        END IF;

        IF NOT (
            (OLD.status = 'draft' AND NEW.status IN ('submitted','rejected'))
            OR (OLD.status = 'submitted' AND NEW.status IN ('approved','rejected'))
            OR (OLD.status = 'approved' AND NEW.status = 'superseded')
            OR (
                OLD.status = 'superseded'
                AND NEW.status = 'approved'
                AND EXISTS (
                    SELECT 1
                      FROM private.platform_finance_exchange_rates r
                     WHERE r.supersedes_rate_id = OLD.rate_id
                       AND r.status = 'rejected'
                       AND r.base_currency_code = OLD.base_currency_code
                       AND r.quote_currency_code = OLD.quote_currency_code
                       AND r.effective_date = OLD.effective_date
                       AND r.rate_type = OLD.rate_type
                )
            )
        ) THEN
            RAISE EXCEPTION 'Invalid platform exchange-rate transition: % to %.', OLD.status, NEW.status;
        END IF;

        IF OLD.status = 'approved' AND NEW.status = 'superseded'
           AND NOT EXISTS (
                SELECT 1
                  FROM private.platform_finance_exchange_rates r
                 WHERE r.supersedes_rate_id = OLD.rate_id
                   AND r.base_currency_code = OLD.base_currency_code
                   AND r.quote_currency_code = OLD.quote_currency_code
                   AND r.effective_date = OLD.effective_date
                   AND r.rate_type = OLD.rate_type
                   AND r.revision_no > OLD.revision_no
                   AND r.status = 'submitted'
           ) THEN
            RAISE EXCEPTION 'An approved FX rate cannot be superseded without its matching submitted replacement revision.';
        END IF;
    END IF;

    IF NEW.status IN ('submitted','approved','superseded') THEN
        IF NEW.submitted_by IS NULL OR NEW.submitted_at IS NULL
           OR NEW.submitted_by <> NEW.created_by THEN
            RAISE EXCEPTION 'Submitting an exchange rate requires the original Super Admin and a timestamp.';
        END IF;
    END IF;

    IF NEW.status IN ('approved','superseded') THEN
        IF NEW.approved_by IS NULL OR NEW.approved_at IS NULL
           OR NEW.approved_by IS DISTINCT FROM NEW.created_by THEN
            RAISE EXCEPTION 'An exchange rate must be confirmed by the same Super Admin who created it.';
        END IF;
    END IF;

    IF NEW.status = 'approved' AND NEW.supersedes_rate_id IS NOT NULL THEN
        SELECT * INTO v_previous
          FROM private.platform_finance_exchange_rates r
         WHERE r.rate_id = NEW.supersedes_rate_id
         FOR UPDATE;

        IF NOT FOUND
           OR v_previous.status <> 'superseded'
           OR v_previous.base_currency_code <> NEW.base_currency_code
           OR v_previous.quote_currency_code <> NEW.quote_currency_code
           OR v_previous.effective_date <> NEW.effective_date
           OR v_previous.rate_type <> NEW.rate_type
           OR NEW.revision_no <= v_previous.revision_no
           OR EXISTS (
                SELECT 1
                  FROM private.platform_finance_exchange_rates r
                 WHERE r.base_currency_code = NEW.base_currency_code
                   AND r.quote_currency_code = NEW.quote_currency_code
                   AND r.effective_date = NEW.effective_date
                   AND r.rate_type = NEW.rate_type
                   AND r.status = 'approved'
                   AND r.rate_id <> NEW.rate_id
           ) THEN
            RAISE EXCEPTION 'A replacement FX rate can be approved only after its matching prior revision is superseded and no other revision remains current.';
        END IF;
    ELSIF NEW.status = 'approved' AND EXISTS (
        SELECT 1
          FROM private.platform_finance_exchange_rates r
         WHERE r.base_currency_code = NEW.base_currency_code
           AND r.quote_currency_code = NEW.quote_currency_code
           AND r.effective_date = NEW.effective_date
           AND r.rate_type = NEW.rate_type
           AND r.status IN ('approved','superseded')
           AND r.rate_id <> NEW.rate_id
    ) THEN
        RAISE EXCEPTION 'An FX rate with prior approved history must explicitly supersede its approved predecessor.';
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_exchange_rate_rejection_recovery()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    IF OLD.status IS DISTINCT FROM 'rejected'
       AND NEW.status = 'rejected'
       AND NEW.supersedes_rate_id IS NOT NULL THEN
        UPDATE private.platform_finance_exchange_rates
           SET status = 'approved'
         WHERE rate_id = NEW.supersedes_rate_id
           AND status = 'superseded'
           AND base_currency_code = NEW.base_currency_code
           AND quote_currency_code = NEW.quote_currency_code
           AND effective_date = NEW.effective_date
           AND rate_type = NEW.rate_type;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_account_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    IF NEW.currency_policy = 'single_currency'
       AND (
           TG_OP = 'INSERT'
           OR NEW.currency_policy IS DISTINCT FROM OLD.currency_policy
           OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       )
       AND NOT EXISTS (
           SELECT 1 FROM private.platform_finance_currencies c
            WHERE c.currency_code = NEW.currency_code
              AND c.is_enabled IS TRUE
       ) THEN
        RAISE EXCEPTION 'A single-currency platform account requires an enabled platform currency.';
    END IF;

    IF TG_OP = 'UPDATE' AND (
        NEW.account_id IS DISTINCT FROM OLD.account_id
        OR NEW.account_code IS DISTINCT FROM OLD.account_code
        OR NEW.created_by IS DISTINCT FROM OLD.created_by
        OR NEW.created_at IS DISTINCT FROM OLD.created_at
        OR NEW.is_system_account IS DISTINCT FROM OLD.is_system_account
        OR NEW.system_key IS DISTINCT FROM OLD.system_key
    ) THEN
        RAISE EXCEPTION 'Platform account identity and system-account keys are immutable.';
    END IF;

    IF TG_OP = 'UPDATE'
       AND EXISTS (
           SELECT 1 FROM private.platform_finance_journal_lines l
            WHERE l.account_id = OLD.account_id
       )
       AND (
           NEW.account_type IS DISTINCT FROM OLD.account_type
           OR NEW.normal_balance IS DISTINCT FROM OLD.normal_balance
           OR NEW.currency_policy IS DISTINCT FROM OLD.currency_policy
           OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       ) THEN
        RAISE EXCEPTION 'A platform account classification or currency policy cannot change after it is used by a journal line.';
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_source_event_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_catalogue_exponent smallint;
    v_currency_enabled boolean;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status <> 'received' THEN
            RAISE EXCEPTION 'Platform source events must be inserted in received status and verified in a separate step.';
        END IF;

        SELECT c.minor_unit_exponent
          INTO v_catalogue_exponent
          FROM public.accounting_currency_catalog c
         WHERE c.currency_code = NEW.transaction_currency_code
           AND c.is_current IS TRUE
           AND c.is_platform_supported IS TRUE
           AND c.iso_item_type = 'currency';

        SELECT c.is_enabled
          INTO v_currency_enabled
          FROM private.platform_finance_currencies c
         WHERE c.currency_code = NEW.transaction_currency_code;

        IF v_catalogue_exponent IS NULL
           OR NEW.minor_unit_exponent_snapshot <> v_catalogue_exponent
           OR v_currency_enabled IS DISTINCT FROM true THEN
            RAISE EXCEPTION 'Source-event currency must be enabled and its precision snapshot must match the canonical ISO catalogue.';
        END IF;
    END IF;

    IF TG_OP = 'UPDATE' THEN
        IF NEW.source_event_id IS DISTINCT FROM OLD.source_event_id
           OR NEW.provider_code IS DISTINCT FROM OLD.provider_code
           OR NEW.event_type IS DISTINCT FROM OLD.event_type
           OR NEW.provider_event_key IS DISTINCT FROM OLD.provider_event_key
           OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
           OR NEW.provider_reference IS DISTINCT FROM OLD.provider_reference
           OR NEW.provider_tracking_id IS DISTINCT FROM OLD.provider_tracking_id
           OR NEW.customer_church_id IS DISTINCT FROM OLD.customer_church_id
           OR NEW.customer_invoice_id IS DISTINCT FROM OLD.customer_invoice_id
           OR NEW.customer_payment_id IS DISTINCT FROM OLD.customer_payment_id
           OR NEW.transaction_currency_code IS DISTINCT FROM OLD.transaction_currency_code
           OR NEW.transaction_amount IS DISTINCT FROM OLD.transaction_amount
           OR NEW.minor_unit_exponent_snapshot IS DISTINCT FROM OLD.minor_unit_exponent_snapshot
           OR NEW.payload_sha256 IS DISTINCT FROM OLD.payload_sha256
           OR NEW.received_at IS DISTINCT FROM OLD.received_at THEN
            RAISE EXCEPTION 'Platform source-event evidence is immutable; record a new correcting event.';
        END IF;

        IF OLD.status IN ('verified','journaled')
           AND (
               NEW.verified_at IS DISTINCT FROM OLD.verified_at
               OR NEW.verified_by IS DISTINCT FROM OLD.verified_by
               OR NEW.verification_source IS DISTINCT FROM OLD.verification_source
           ) THEN
            RAISE EXCEPTION 'Verified source-event evidence is immutable.';
        END IF;

        IF OLD.status = 'journaled' THEN
            RAISE EXCEPTION 'A journaled platform source event is immutable.';
        END IF;

        IF NEW.status IS DISTINCT FROM OLD.status AND NOT (
            (OLD.status = 'received' AND NEW.status IN ('verified','requires_review','rejected'))
            OR (OLD.status = 'verified' AND NEW.status IN ('journaled','requires_review'))
        ) THEN
            RAISE EXCEPTION 'Invalid platform source-event status transition: % to %.', OLD.status, NEW.status;
        END IF;
    END IF;

    IF NEW.status IN ('verified','journaled')
       AND (NEW.verified_at IS NULL
            OR NEW.verified_by IS NULL
            OR NULLIF(pg_catalog.btrim(NEW.verification_source), '') IS NULL) THEN
        RAISE EXCEPTION 'Verified platform source events require actor, timestamp and verification source.';
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_journal_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_period private.platform_finance_periods%ROWTYPE;
    v_settings private.platform_finance_settings%ROWTYPE;
    v_source_status text;
    v_functional_exponent smallint;
    v_line_count bigint;
    v_debits numeric(38,12);
    v_credits numeric(38,12);
BEGIN
    SELECT * INTO v_settings
      FROM private.platform_finance_settings
     WHERE singleton_id = 1;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Platform finance settings have not been initialized.';
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.status <> 'draft'
           OR NEW.submitted_by IS NOT NULL OR NEW.submitted_at IS NOT NULL
           OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL
           OR NEW.posted_by IS NOT NULL OR NEW.posted_at IS NOT NULL THEN
            RAISE EXCEPTION 'Platform journals must be created as clean drafts without lifecycle metadata.';
        END IF;

        IF NEW.functional_currency_code <> v_settings.functional_currency_code THEN
            RAISE EXCEPTION 'Journal functional currency must match current platform settings.';
        END IF;

        IF NOT EXISTS (
            SELECT 1 FROM private.platform_finance_currencies c
             WHERE c.currency_code = NEW.functional_currency_code
               AND c.is_enabled IS TRUE
        ) THEN
            RAISE EXCEPTION 'Journal functional currency is not enabled.';
        END IF;

        SELECT c.minor_unit_exponent
          INTO v_functional_exponent
          FROM public.accounting_currency_catalog c
         WHERE c.currency_code = NEW.functional_currency_code
           AND c.is_current IS TRUE
           AND c.is_platform_supported IS TRUE
           AND c.iso_item_type = 'currency';

        IF v_functional_exponent IS NULL
           OR NEW.functional_currency_exponent_snapshot <> v_functional_exponent THEN
            RAISE EXCEPTION 'Journal functional-currency precision snapshot does not match the canonical ISO catalogue.';
        END IF;

        SELECT * INTO v_period
          FROM private.platform_finance_periods p
         WHERE p.period_id = NEW.period_id
         FOR UPDATE;

        IF NOT FOUND OR NEW.journal_date < v_period.period_start
           OR NEW.journal_date > v_period.period_end
           OR v_period.status <> 'open' THEN
            RAISE EXCEPTION 'Journal date must fall inside an open platform accounting period.';
        END IF;

        IF NEW.reversal_of_journal_id IS NOT NULL
           AND NOT EXISTS (
               SELECT 1
                 FROM private.platform_finance_journals original
                WHERE original.journal_id = NEW.reversal_of_journal_id
                  AND original.status = 'posted'
           ) THEN
            RAISE EXCEPTION 'A platform reversal must reference an existing posted original journal.';
        END IF;

        IF NEW.source_event_id IS NOT NULL THEN
            SELECT e.status INTO v_source_status
              FROM private.platform_finance_source_events e
             WHERE e.source_event_id = NEW.source_event_id
             FOR SHARE;
            IF v_source_status IS DISTINCT FROM 'verified' THEN
                RAISE EXCEPTION 'Only a verified platform source event may be linked to a source journal.';
            END IF;
        END IF;

        NEW.updated_at := pg_catalog.clock_timestamp();
        RETURN NEW;
    END IF;

    IF OLD.status = 'posted' OR OLD.status = 'voided' THEN
        RAISE EXCEPTION 'Posted and voided platform journals cannot be modified.';
    END IF;

    IF NEW.journal_id IS DISTINCT FROM OLD.journal_id
       OR NEW.journal_number IS DISTINCT FROM OLD.journal_number
       OR NEW.journal_date IS DISTINCT FROM OLD.journal_date
       OR NEW.period_id IS DISTINCT FROM OLD.period_id
       OR NEW.journal_type IS DISTINCT FROM OLD.journal_type
       OR NEW.source_event_id IS DISTINCT FROM OLD.source_event_id
       OR NEW.reversal_of_journal_id IS DISTINCT FROM OLD.reversal_of_journal_id
       OR NEW.functional_currency_code IS DISTINCT FROM OLD.functional_currency_code
       OR NEW.functional_currency_exponent_snapshot IS DISTINCT FROM OLD.functional_currency_exponent_snapshot
       OR NEW.created_by IS DISTINCT FROM OLD.created_by
       OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Platform journal identity, date, ownership and currency snapshots are immutable.';
    END IF;

    IF OLD.status IN ('submitted','approved')
       AND (NEW.submitted_by IS DISTINCT FROM OLD.submitted_by
            OR NEW.submitted_at IS DISTINCT FROM OLD.submitted_at) THEN
        RAISE EXCEPTION 'Platform journal submission metadata is immutable.';
    END IF;

    IF OLD.status IN ('submitted','approved')
       AND NEW.description IS DISTINCT FROM OLD.description THEN
        RAISE EXCEPTION 'Platform journal description cannot be modified after submission; return it to draft or create a replacement journal.';
    END IF;

    IF OLD.status = 'approved'
       AND (NEW.approved_by IS DISTINCT FROM OLD.approved_by
            OR NEW.approved_at IS DISTINCT FROM OLD.approved_at) THEN
        RAISE EXCEPTION 'Platform journal approval metadata is immutable.';
    END IF;

    IF NEW.status IS DISTINCT FROM OLD.status AND NOT (
        (OLD.status = 'draft' AND NEW.status IN ('submitted','voided'))
        OR (OLD.status = 'submitted' AND NEW.status IN ('draft','approved','voided'))
        OR (OLD.status = 'approved' AND NEW.status IN ('posted','voided'))
    ) THEN
        RAISE EXCEPTION 'Invalid platform journal transition: % to %.', OLD.status, NEW.status;
    END IF;

    IF NEW.status IN ('submitted','approved','posted')
       AND (NEW.submitted_by IS NULL OR NEW.submitted_at IS NULL
            OR NEW.submitted_by <> NEW.created_by) THEN
        RAISE EXCEPTION 'Platform journal submission must be recorded by the original Super Admin.';
    END IF;

    IF NEW.status = 'submitted'
       AND (NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL
            OR NEW.posted_by IS NOT NULL OR NEW.posted_at IS NOT NULL) THEN
        RAISE EXCEPTION 'A submitted platform journal cannot contain approval or posting metadata.';
    END IF;

    IF NEW.status IN ('submitted','approved','posted') THEN
        SELECT count(*),
               COALESCE(sum(l.functional_debit),0),
               COALESCE(sum(l.functional_credit),0)
          INTO v_line_count, v_debits, v_credits
          FROM private.platform_finance_journal_lines l
         WHERE l.journal_id = NEW.journal_id;

        IF v_line_count < 2 OR v_debits <= 0 OR v_debits <> v_credits THEN
            RAISE EXCEPTION 'Platform journal must contain at least two lines and balance in functional currency (debits %, credits %).',
                v_debits, v_credits;
        END IF;
    END IF;

    IF NEW.status = 'approved' THEN
        IF NEW.approved_by IS NULL OR NEW.approved_at IS NULL
           OR NEW.approved_by IS DISTINCT FROM NEW.created_by THEN
            RAISE EXCEPTION 'Platform journal confirmation must be recorded by the same Super Admin who created it.';
        END IF;
        IF NEW.posted_by IS NOT NULL OR NEW.posted_at IS NOT NULL THEN
            RAISE EXCEPTION 'An approved platform journal cannot contain posting metadata before posting.';
        END IF;
    END IF;

    IF NEW.status = 'posted' THEN
        IF OLD.status <> 'approved'
           OR NEW.approved_by IS NULL
           OR NEW.approved_by IS DISTINCT FROM NEW.created_by
           OR NEW.posted_by IS NULL
           OR NEW.posted_by IS DISTINCT FROM NEW.created_by THEN
            RAISE EXCEPTION 'Only a confirmed journal with the same Super Admin lifecycle actor may be posted.';
        END IF;

        -- Serialize posting against functional-currency and FX-policy changes.
        SELECT * INTO v_settings
          FROM private.platform_finance_settings
         WHERE singleton_id = 1
         FOR UPDATE;

        IF v_settings.functional_currency_code <> NEW.functional_currency_code THEN
            RAISE EXCEPTION 'Journal functional currency no longer matches the platform configuration.';
        END IF;

        IF v_settings.posting_enabled IS NOT TRUE
           OR v_settings.setup_status <> 'ready'
           OR v_settings.legal_entity_name IS NULL
           OR v_settings.timezone_name IS NULL
           OR v_settings.fiscal_year_start_month IS NULL THEN
            RAISE EXCEPTION 'Platform posting is disabled until the legal entity and accounting setup are approved.';
        END IF;

        SELECT * INTO v_period
          FROM private.platform_finance_periods p
         WHERE p.period_id = NEW.period_id
         FOR UPDATE;

        IF NOT FOUND OR v_period.status <> 'open'
           OR NEW.journal_date < v_period.period_start
           OR NEW.journal_date > v_period.period_end THEN
            RAISE EXCEPTION 'The journal accounting period is not open for posting.';
        END IF;

        PERFORM 1
          FROM private.platform_finance_accounts a
         WHERE a.account_id IN (
             SELECT l.account_id FROM private.platform_finance_journal_lines l
              WHERE l.journal_id = NEW.journal_id
         )
         ORDER BY a.account_id
         FOR SHARE OF a;

        PERFORM 1
          FROM private.platform_finance_currencies c
         WHERE c.currency_code IN (
             SELECT l.transaction_currency_code FROM private.platform_finance_journal_lines l
              WHERE l.journal_id = NEW.journal_id
         )
         ORDER BY c.currency_code
         FOR SHARE OF c;

        PERFORM 1
          FROM private.platform_finance_exchange_rates r
         WHERE r.rate_id IN (
             SELECT l.exchange_rate_id FROM private.platform_finance_journal_lines l
              WHERE l.journal_id = NEW.journal_id AND l.exchange_rate_id IS NOT NULL
         )
         ORDER BY r.rate_id
         FOR SHARE OF r;

        IF EXISTS (
            SELECT 1
              FROM private.platform_finance_journal_lines l
              JOIN private.platform_finance_accounts a ON a.account_id = l.account_id
             WHERE l.journal_id = NEW.journal_id
               AND (a.is_active IS NOT TRUE OR a.allow_direct_posting IS NOT TRUE)
        ) THEN
            RAISE EXCEPTION 'A platform journal contains an inactive or non-postable account.';
        END IF;

        IF EXISTS (
            SELECT 1
              FROM private.platform_finance_journal_lines l
              LEFT JOIN private.platform_finance_currencies c
                ON c.currency_code = l.transaction_currency_code
             WHERE l.journal_id = NEW.journal_id
               AND c.is_enabled IS DISTINCT FROM true
        ) THEN
            RAISE EXCEPTION 'A platform journal contains a currency that is no longer enabled.';
        END IF;

        IF EXISTS (
            SELECT 1
              FROM private.platform_finance_journal_lines l
              LEFT JOIN private.platform_finance_exchange_rates r
                ON r.rate_id = l.exchange_rate_id
             WHERE l.journal_id = NEW.journal_id
               AND l.transaction_currency_code <> NEW.functional_currency_code
               AND (
                   r.rate_id IS NULL
                   OR r.status <> 'approved'
                   OR r.base_currency_code <> l.transaction_currency_code
                   OR r.quote_currency_code <> NEW.functional_currency_code
                   OR r.rate_value <> l.conversion_rate_snapshot
                   OR r.effective_date > NEW.journal_date
                   OR v_settings.fx_rate_max_age_days IS NULL
                   OR NEW.journal_date - r.effective_date > v_settings.fx_rate_max_age_days
               )
        ) THEN
            RAISE EXCEPTION 'A platform journal contains an FX rate that is no longer approved, correctly directed or current.';
        END IF;

        IF NEW.source_event_id IS NOT NULL
           AND NOT EXISTS (
               SELECT 1 FROM private.platform_finance_source_events e
                WHERE e.source_event_id = NEW.source_event_id
                  AND e.status = 'verified'
                FOR SHARE
           ) THEN
            RAISE EXCEPTION 'The linked platform source event is not verified and available for posting.';
        END IF;

        UPDATE private.platform_finance_settings
           SET functional_currency_locked_at =
               COALESCE(functional_currency_locked_at, pg_catalog.clock_timestamp())
         WHERE singleton_id = 1;

        NEW.posted_at := COALESCE(NEW.posted_at, pg_catalog.clock_timestamp());
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_journal_line_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_journal private.platform_finance_journals%ROWTYPE;
    v_account private.platform_finance_accounts%ROWTYPE;
    v_transaction_exponent smallint;
    v_functional_exponent smallint;
    v_rate private.platform_finance_exchange_rates%ROWTYPE;
    v_max_rate_age smallint;
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.journal_line_id IS DISTINCT FROM OLD.journal_line_id THEN
        RAISE EXCEPTION 'Platform journal-line identity is immutable.';
    END IF;
    IF TG_OP = 'UPDATE' AND NEW.journal_id IS DISTINCT FROM OLD.journal_id THEN
        RAISE EXCEPTION 'Platform journal-line parent journal is immutable; create a replacement line in the intended draft journal.';
    END IF;

    SELECT * INTO v_journal
      FROM private.platform_finance_journals j
     WHERE j.journal_id = NEW.journal_id
     FOR UPDATE;

    IF NOT FOUND OR v_journal.status <> 'draft' THEN
        RAISE EXCEPTION 'Platform journal lines may only be inserted, updated or deleted while the journal is draft.';
    END IF;

    SELECT * INTO v_account
      FROM private.platform_finance_accounts a
     WHERE a.account_id = NEW.account_id
     FOR SHARE;

    IF NOT FOUND OR v_account.is_active IS NOT TRUE OR v_account.allow_direct_posting IS NOT TRUE THEN
        RAISE EXCEPTION 'The selected platform account is not active and directly postable.';
    END IF;

    SELECT c.minor_unit_exponent
      INTO v_transaction_exponent
      FROM public.accounting_currency_catalog c
     WHERE c.currency_code = NEW.transaction_currency_code
       AND c.is_current IS TRUE
       AND c.is_platform_supported IS TRUE
       AND c.iso_item_type = 'currency';

    SELECT c.minor_unit_exponent
      INTO v_functional_exponent
      FROM public.accounting_currency_catalog c
     WHERE c.currency_code = NEW.functional_currency_code
       AND c.is_current IS TRUE
       AND c.is_platform_supported IS TRUE
       AND c.iso_item_type = 'currency';

    IF v_transaction_exponent IS NULL
       OR NEW.transaction_minor_unit_exponent_snapshot <> v_transaction_exponent THEN
        RAISE EXCEPTION 'Transaction currency precision snapshot does not match the current supported ISO catalogue.';
    END IF;

    IF v_functional_exponent IS NULL
       OR NEW.functional_minor_unit_exponent_snapshot <> v_functional_exponent
       OR NEW.functional_currency_code <> v_journal.functional_currency_code THEN
        RAISE EXCEPTION 'Functional currency precision or code does not match the journal snapshot.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.platform_finance_currencies c
         WHERE c.currency_code = NEW.transaction_currency_code
           AND c.is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'Transaction currency % is not enabled for platform finance.', NEW.transaction_currency_code;
    END IF;

    IF v_account.currency_policy = 'functional_only'
       AND NEW.transaction_currency_code <> v_journal.functional_currency_code THEN
        RAISE EXCEPTION 'This platform account accepts functional-currency postings only.';
    ELSIF v_account.currency_policy = 'single_currency'
       AND NEW.transaction_currency_code <> v_account.currency_code THEN
        RAISE EXCEPTION 'This platform account only accepts currency %.', v_account.currency_code;
    END IF;

    IF NEW.transaction_currency_code = v_journal.functional_currency_code THEN
        IF NEW.conversion_rate_snapshot <> 1 OR NEW.exchange_rate_id IS NOT NULL THEN
            RAISE EXCEPTION 'Same-currency journal lines must use a 1:1 conversion and no FX rate record.';
        END IF;
    ELSE
        SELECT s.fx_rate_max_age_days INTO v_max_rate_age
          FROM private.platform_finance_settings s
         WHERE s.singleton_id = 1;

        IF v_max_rate_age IS NULL THEN
            RAISE EXCEPTION 'Platform FX rate freshness policy is not configured; foreign-currency posting is disabled.';
        END IF;

        IF NEW.exchange_rate_id IS NULL THEN
            RAISE EXCEPTION 'Foreign-currency journal lines require an approved platform FX rate snapshot.';
        END IF;

        SELECT * INTO v_rate
          FROM private.platform_finance_exchange_rates r
         WHERE r.rate_id = NEW.exchange_rate_id
           AND r.status = 'approved'
         FOR SHARE;

        IF NOT FOUND
           OR v_rate.base_currency_code <> NEW.transaction_currency_code
           OR v_rate.quote_currency_code <> v_journal.functional_currency_code
           OR v_rate.effective_date > v_journal.journal_date
           OR v_journal.journal_date - v_rate.effective_date > v_max_rate_age
           OR v_rate.rate_value <> NEW.conversion_rate_snapshot THEN
            RAISE EXCEPTION 'FX rate snapshot is not approved, correctly directed, or current for the journal date.';
        END IF;
    END IF;

    IF NEW.functional_debit <> pg_catalog.round(NEW.native_debit * NEW.conversion_rate_snapshot,
                                               NEW.functional_minor_unit_exponent_snapshot)
       OR NEW.functional_credit <> pg_catalog.round(NEW.native_credit * NEW.conversion_rate_snapshot,
                                                    NEW.functional_minor_unit_exponent_snapshot) THEN
        RAISE EXCEPTION 'Functional amounts do not match native amounts, rate snapshot and functional-currency precision.';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE FUNCTION private.platform_finance_journal_line_delete_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_status text;
BEGIN
    -- Lock the header so delete cannot race a draft -> submitted/approved transition.
    SELECT j.status INTO v_status
      FROM private.platform_finance_journals j
     WHERE j.journal_id = OLD.journal_id
     FOR UPDATE;

    IF v_status IS DISTINCT FROM 'draft' THEN
        RAISE EXCEPTION 'Platform journal lines cannot be deleted after submission.';
    END IF;
    RETURN OLD;
END;
$function$;

CREATE FUNCTION private.platform_finance_journal_after_post()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    IF OLD.status IS DISTINCT FROM 'posted' AND NEW.status = 'posted'
       AND NEW.source_event_id IS NOT NULL THEN
        UPDATE private.platform_finance_source_events
           SET status = 'journaled'
         WHERE source_event_id = NEW.source_event_id
           AND status = 'verified';
    END IF;
    RETURN NEW;
END;
$function$;

-- ---------------------------------------------------------------------------
-- 10. Trigger attachment.
-- ---------------------------------------------------------------------------
CREATE TRIGGER platform_finance_settings_guard_trg
BEFORE INSERT OR UPDATE ON private.platform_finance_settings
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_settings_guard();

CREATE TRIGGER platform_finance_currencies_guard_trg
BEFORE INSERT OR UPDATE ON private.platform_finance_currencies
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_currency_guard();

CREATE TRIGGER platform_finance_periods_guard_trg
BEFORE INSERT OR UPDATE ON private.platform_finance_periods
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_period_guard();

CREATE TRIGGER platform_finance_accounts_guard_trg
BEFORE INSERT OR UPDATE ON private.platform_finance_accounts
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_account_guard();

CREATE TRIGGER platform_finance_exchange_rates_guard_trg
BEFORE INSERT OR UPDATE ON private.platform_finance_exchange_rates
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_exchange_rate_guard();

CREATE TRIGGER platform_finance_exchange_rate_rejection_recovery_trg
AFTER UPDATE OF status ON private.platform_finance_exchange_rates
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_exchange_rate_rejection_recovery();

CREATE TRIGGER platform_finance_source_events_guard_trg
BEFORE INSERT OR UPDATE ON private.platform_finance_source_events
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_source_event_guard();

CREATE TRIGGER platform_finance_journals_guard_trg
BEFORE INSERT OR UPDATE ON private.platform_finance_journals
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_journal_guard();

CREATE TRIGGER platform_finance_journal_lines_guard_trg
BEFORE INSERT OR UPDATE ON private.platform_finance_journal_lines
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_journal_line_guard();

CREATE TRIGGER platform_finance_journal_lines_delete_guard_trg
BEFORE DELETE ON private.platform_finance_journal_lines
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_journal_line_delete_guard();

CREATE TRIGGER platform_finance_journal_after_post_trg
AFTER UPDATE OF status ON private.platform_finance_journals
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_journal_after_post();

-- Journals are never deleted, including drafts: use explicit void status.
CREATE FUNCTION private.platform_finance_journal_no_delete()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Platform journals are never deleted; void an eligible draft instead.';
END;
$function$;

CREATE TRIGGER platform_finance_journals_no_delete_trg
BEFORE DELETE ON private.platform_finance_journals
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_journal_no_delete();

-- Append-only audit history.
CREATE TRIGGER platform_finance_audit_log_immutable_trg
BEFORE UPDATE OR DELETE ON private.platform_finance_audit_log
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_audit_log_immutable();

-- Audit every mutable finance object; the audit log itself is excluded.
CREATE TRIGGER platform_finance_settings_audit_trg
AFTER INSERT OR UPDATE OR DELETE ON private.platform_finance_settings
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_audit_row();

CREATE TRIGGER platform_finance_currencies_audit_trg
AFTER INSERT OR UPDATE OR DELETE ON private.platform_finance_currencies
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_audit_row();

CREATE TRIGGER platform_finance_periods_audit_trg
AFTER INSERT OR UPDATE OR DELETE ON private.platform_finance_periods
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_audit_row();

CREATE TRIGGER platform_finance_accounts_audit_trg
AFTER INSERT OR UPDATE OR DELETE ON private.platform_finance_accounts
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_audit_row();

CREATE TRIGGER platform_finance_exchange_rates_audit_trg
AFTER INSERT OR UPDATE OR DELETE ON private.platform_finance_exchange_rates
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_audit_row();

CREATE TRIGGER platform_finance_source_events_audit_trg
AFTER INSERT OR UPDATE OR DELETE ON private.platform_finance_source_events
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_audit_row();

CREATE TRIGGER platform_finance_journals_audit_trg
AFTER INSERT OR UPDATE OR DELETE ON private.platform_finance_journals
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_audit_row();

CREATE TRIGGER platform_finance_journal_lines_audit_trg
AFTER INSERT OR UPDATE OR DELETE ON private.platform_finance_journal_lines
FOR EACH ROW EXECUTE FUNCTION private.platform_finance_audit_row();

-- ---------------------------------------------------------------------------
-- 11. Security: private tables only, RLS enabled and forced, no client access.
--     service_role is the only application role with direct table DML.
-- ---------------------------------------------------------------------------
ALTER TABLE private.platform_finance_currencies ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_currencies FORCE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_settings FORCE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_periods ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_periods FORCE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_accounts FORCE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_exchange_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_exchange_rates FORCE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_source_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_source_events FORCE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_journals ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_journals FORCE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_journal_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_journal_lines FORCE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.platform_finance_audit_log FORCE ROW LEVEL SECURITY;

CREATE POLICY platform_finance_currencies_deny_clients
    ON private.platform_finance_currencies FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);
CREATE POLICY platform_finance_settings_deny_clients
    ON private.platform_finance_settings FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);
CREATE POLICY platform_finance_periods_deny_clients
    ON private.platform_finance_periods FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);
CREATE POLICY platform_finance_accounts_deny_clients
    ON private.platform_finance_accounts FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);
CREATE POLICY platform_finance_exchange_rates_deny_clients
    ON private.platform_finance_exchange_rates FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);
CREATE POLICY platform_finance_source_events_deny_clients
    ON private.platform_finance_source_events FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);
CREATE POLICY platform_finance_journals_deny_clients
    ON private.platform_finance_journals FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);
CREATE POLICY platform_finance_journal_lines_deny_clients
    ON private.platform_finance_journal_lines FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);
CREATE POLICY platform_finance_audit_log_deny_clients
    ON private.platform_finance_audit_log FOR ALL TO anon, authenticated
    USING (false) WITH CHECK (false);

REVOKE ALL ON TABLE
    private.platform_finance_currencies,
    private.platform_finance_settings,
    private.platform_finance_periods,
    private.platform_finance_accounts,
    private.platform_finance_exchange_rates,
    private.platform_finance_source_events,
    private.platform_finance_journals,
    private.platform_finance_journal_lines,
    private.platform_finance_audit_log
FROM PUBLIC, anon, authenticated;

GRANT USAGE ON SCHEMA private TO service_role;
GRANT SELECT ON TABLE public.accounting_currency_catalog TO service_role;

GRANT SELECT, INSERT, UPDATE ON TABLE
    private.platform_finance_currencies,
    private.platform_finance_settings,
    private.platform_finance_periods,
    private.platform_finance_accounts,
    private.platform_finance_exchange_rates,
    private.platform_finance_source_events,
    private.platform_finance_journals,
    private.platform_finance_journal_lines,
    private.platform_finance_audit_log
TO service_role;

GRANT USAGE, SELECT ON SEQUENCE private.platform_finance_journals_journal_number_seq
TO service_role;
GRANT USAGE, SELECT ON SEQUENCE private.platform_finance_audit_log_audit_id_seq
TO service_role;

REVOKE ALL ON FUNCTION private.platform_finance_audit_row() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_audit_log_immutable() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_settings_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_currency_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_period_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_exchange_rate_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_exchange_rate_rejection_recovery() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_account_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_source_event_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_journal_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_journal_line_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_journal_line_delete_guard() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_journal_after_post() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.platform_finance_journal_no_delete() FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 12. Documentation metadata.
-- ---------------------------------------------------------------------------
COMMENT ON TABLE private.platform_finance_currencies IS
    'Platform-specific enablement of canonical ISO 4217 currency catalogue entries. Only UGX is enabled at bootstrap; other current platform-supported currencies are provisioned disabled.';
COMMENT ON TABLE private.platform_finance_settings IS
    'Singleton settings for BelieversMeet platform books. Initial functional currency is UGX. Posting is disabled until legal entity and accounting policy setup is approved.';
COMMENT ON COLUMN private.platform_finance_settings.fx_rate_max_age_days IS
    'Maximum permitted age of an approved FX rate at journal date. NULL deliberately blocks foreign-currency journal lines until an accountant-approved freshness policy is configured.';
COMMENT ON TABLE private.platform_finance_periods IS
    'Platform-owned fiscal periods. Period ranges may not overlap; lifecycle is draft → open → closed → locked. This table is independent of church accounting periods.';
COMMENT ON TABLE private.platform_finance_accounts IS
    'Platform chart of accounts. No bank accounts, opening balances or account numbers are fabricated by the foundation migration.';
COMMENT ON TABLE private.platform_finance_exchange_rates IS
    'Platform-specific exchange rates; base is native/source currency and quote is target functional currency. rate_value means quote units per one base unit. Approved rate revisions are controlled by the sole platform Super Admin.';
COMMENT ON TABLE private.platform_finance_source_events IS
    'Idempotent verified provider/business event ledger for BelieversMeet platform finance. Customer church/invoice/payment IDs are traceability references only and do not assign journal ownership to a church. Raw provider payloads and secrets are not stored.';
COMMENT ON TABLE private.platform_finance_journals IS
    'Platform-owned double-entry journal headers. Posted journals are immutable and corrected by separate linked reversal journals.';
COMMENT ON TABLE private.platform_finance_journal_lines IS
    'Platform journal lines retain transaction/native currency and amount plus functional-currency amount and explicit conversion-rate snapshot. Values use numeric, never binary floating point.';
COMMENT ON TABLE private.platform_finance_audit_log IS
    'Append-only audit history for platform finance configuration, FX, periods, accounts, source events and journals. Actor UUIDs are retained without an Auth foreign key.';
COMMENT ON COLUMN private.platform_finance_journal_lines.conversion_rate_snapshot IS
    'Functional-currency units per one transaction-currency unit. For foreign currency, the linked approved rate row must use transaction currency as base and functional currency as quote.';

INSERT INTO private.platform_finance_audit_log (
    action, entity_type, entity_id, reason, after_data
) VALUES (
    'BOOTSTRAP',
    'platform_finance_settings',
    '1',
    'Initial platform finance foundation; UGX functional currency; other ISO catalogue currencies provisioned disabled.',
    pg_catalog.jsonb_build_object(
        'functional_currency_code','UGX',
        'posting_enabled',false,
        'setup_status','setup_required'
    )
);

COMMIT;
