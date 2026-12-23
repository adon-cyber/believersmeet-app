-- BelieversMeet Accounting: recovered support-table foundation.
-- Reconstructs the 11 support tables present in Staging but absent from the
-- tracked migration history. Source was captured from read-only Staging
-- catalogues on 14 December 2026 and independently reviewed for dependencies.
-- This migration is for clean installations; it must not be applied to a live
-- database where these objects already exist.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';
SET LOCAL search_path = pg_catalog, public;

DO $preflight$
DECLARE
    v_missing text[] := ARRAY[]::text[];
BEGIN
    IF pg_catalog.to_regclass('public.accounting_settings') IS NULL
       OR pg_catalog.to_regclass('public.accounting_journals') IS NULL
       OR pg_catalog.to_regclass('public.accounting_journal_lines') IS NULL
       OR pg_catalog.to_regclass('public.accounting_source_events') IS NULL
       OR pg_catalog.to_regclass('public.accounting_currency_catalog') IS NULL
       OR pg_catalog.to_regclass('public.accounting_audit_log') IS NULL
       OR pg_catalog.to_regclass('public.accounting_accounts') IS NULL
       OR pg_catalog.to_regclass('public.accounting_funds') IS NULL
       OR pg_catalog.to_regclass('public.accounting_departments') IS NULL
       OR pg_catalog.to_regclass('public.accounting_periods') IS NULL
       OR pg_catalog.to_regclass('public.event_ticket_orders') IS NULL
       OR pg_catalog.to_regclass('public.transactions') IS NULL
       OR pg_catalog.to_regclass('auth.users') IS NULL
       OR pg_catalog.to_regprocedure('public.has_church_financial_permission(uuid,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_prevent_audit_mutation()') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_prevent_ledger_truncate()') IS NULL THEN
        RAISE EXCEPTION 'Accounting recovery preflight failed: required base Accounting, Auth, payment or permission objects are missing.';
    END IF;

    IF pg_catalog.to_regclass('public.accounting_event_ticket_accounting_snapshots') IS NULL
       OR pg_catalog.to_regclass('public.accounting_event_ticket_mapping_audit') IS NULL
       OR pg_catalog.to_regclass('public.accounting_event_ticket_mappings') IS NULL THEN
        RAISE EXCEPTION 'Accounting support recovery requires the event-ticket Accounting tables restored by Tranche 2C.';
    END IF;

    IF pg_catalog.to_regclass('public.accounting_fiscal_year_close_items') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_fiscal_year_close_runs') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_fund_net_asset_mappings') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_reconciliation_accounts') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_reconciliation_matches') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_reconciliation_statement_lines') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_reconciliation_statements') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_reconciliations') IS NOT NULL THEN
        RAISE EXCEPTION 'Accounting recovery preflight failed: one or more recovered non-ticket support tables already exist; inspect schema and migration history instead of replaying.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_constraint c
         WHERE c.conrelid = 'public.event_ticket_orders'::regclass
           AND c.contype IN ('p','u')
           AND (SELECT pg_catalog.array_agg(a.attname::text ORDER BY k.ord)
                  FROM pg_catalog.unnest(c.conkey) WITH ORDINALITY AS k(attnum,ord)
                  JOIN pg_catalog.pg_attribute a
                    ON a.attrelid = c.conrelid AND a.attnum = k.attnum) = ARRAY['church_id','id']::text[]
    ) THEN
        RAISE EXCEPTION 'Accounting recovery preflight failed: event_ticket_orders must expose a unique (church_id,id) key.';
    END IF;
END;
$preflight$;

-- Exact current column definitions, followed by separately ordered
-- constraints, indexes, RLS, policies and grants.






CREATE TABLE public.accounting_fiscal_year_close_items (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
close_run_id uuid NOT NULL,
line_number integer NOT NULL,
line_kind text NOT NULL,
fund_id uuid NOT NULL,
account_id uuid NOT NULL,
department_id uuid,
account_code_snapshot text NOT NULL,
account_name_snapshot text NOT NULL,
line_description_snapshot text NOT NULL,
signed_balance_snapshot numeric(20,4) NOT NULL,
debit_amount numeric(20,4) DEFAULT 0 NOT NULL,
credit_amount numeric(20,4) DEFAULT 0 NOT NULL,
journal_line_id uuid,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);

CREATE TABLE public.accounting_fiscal_year_close_runs (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
fiscal_year_start date NOT NULL,
fiscal_year_end date NOT NULL,
final_period_id uuid NOT NULL,
functional_currency text NOT NULL,
status text DEFAULT 'prepared'::text NOT NULL,
reason text NOT NULL,
journal_id uuid,
prepared_by uuid NOT NULL,
prepared_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
closed_by uuid,
closed_at timestamp with time zone,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);

CREATE TABLE public.accounting_fund_net_asset_mappings (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
fund_id uuid NOT NULL,
net_asset_account_id uuid NOT NULL,
change_reason text NOT NULL,
created_by uuid NOT NULL,
updated_by uuid NOT NULL,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);

CREATE TABLE public.accounting_reconciliation_accounts (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
ledger_account_id uuid NOT NULL,
account_kind text NOT NULL,
display_name text NOT NULL,
institution_name text,
account_identifier_last4 text,
currency text NOT NULL,
is_active boolean DEFAULT true NOT NULL,
created_by uuid NOT NULL,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);

CREATE TABLE public.accounting_reconciliation_matches (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
reconciliation_id uuid NOT NULL,
statement_line_id uuid NOT NULL,
journal_line_id uuid NOT NULL,
matched_amount numeric(20,4) NOT NULL,
matched_by uuid NOT NULL,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
currency text NOT NULL,
functional_matched_amount numeric(20,4) NOT NULL
);

CREATE TABLE public.accounting_reconciliation_statement_lines (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
statement_id uuid NOT NULL,
line_number integer NOT NULL,
transaction_date date NOT NULL,
value_date date,
direction text NOT NULL,
description text NOT NULL,
reference text,
amount numeric(20,4) NOT NULL,
running_balance numeric(20,4),
source_line_key text,
is_opening_balance boolean DEFAULT false NOT NULL,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);

CREATE TABLE public.accounting_reconciliation_statements (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
reconciliation_account_id uuid NOT NULL,
statement_type text NOT NULL,
statement_number text NOT NULL,
statement_start_date date NOT NULL,
statement_end_date date NOT NULL,
opening_balance numeric(20,4) NOT NULL,
closing_balance numeric(20,4) NOT NULL,
currency text NOT NULL,
import_file_name text,
import_sha256 text,
cash_count_details jsonb,
status text DEFAULT 'imported'::text NOT NULL,
imported_by uuid NOT NULL,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
imported_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);

CREATE TABLE public.accounting_reconciliations (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
reconciliation_account_id uuid NOT NULL,
statement_id uuid NOT NULL,
period_id uuid NOT NULL,
status text DEFAULT 'draft'::text NOT NULL,
statement_opening_balance numeric(20,4) NOT NULL,
statement_closing_balance numeric(20,4) NOT NULL,
ledger_opening_balance numeric(20,4),
ledger_closing_balance numeric(20,4),
prepared_by uuid NOT NULL,
submitted_by uuid,
approved_by uuid,
completed_by uuid,
prepared_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
submitted_at timestamp with time zone,
approved_at timestamp with time zone,
completed_at timestamp with time zone,
return_reason text,
notes text,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
currency text NOT NULL,
functional_ledger_opening_balance numeric(20,4),
functional_ledger_closing_balance numeric(20,4)
);

-- Tranche 2C already creates the immutable snapshot. Extend it with the
-- captured order-time ISO precision before installing the stronger guard.
ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    ADD COLUMN IF NOT EXISTS source_currency_minor_unit_exponent smallint;

-- Replace the original UGX/USD-only source checks with the ISO catalogue-based
-- precision contract. All other tranche checks/FKs remain intact.
ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    DROP CONSTRAINT IF EXISTS accounting_event_ticket_snapshots_source_amount_chk;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    DROP CONSTRAINT IF EXISTS accounting_event_ticket_snapshots_source_currency_chk;

ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    ADD CONSTRAINT accounting_event_ticket_snapshots_source_amount_chk
    CHECK (
      source_amount > 0
      AND source_amount::text NOT IN ('NaN','Infinity','-Infinity')
      AND (
        (source_currency_minor_unit_exponent IS NULL
          AND source_currency IN ('UGX','USD')
          AND ((source_currency='UGX' AND source_amount=pg_catalog.trunc(source_amount))
            OR (source_currency='USD' AND source_amount=pg_catalog.round(source_amount,2)))
        )
        OR
        (source_currency_minor_unit_exponent IS NOT NULL
          AND source_currency_minor_unit_exponent BETWEEN 0 AND 4
          AND source_amount=pg_catalog.round(source_amount,source_currency_minor_unit_exponent::integer))
      )
    );
ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    ADD CONSTRAINT accounting_event_ticket_snapshots_source_currency_chk
    CHECK (source_currency ~ '^[A-Z]{3}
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

;

ALTER FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard() FROM PUBLIC, anon, authenticated, service_role;

-- The recovered reconciliation-match foreign key scopes journal lines by
-- church. Add the corresponding composite candidate key explicitly; the
-- original journal line primary key is globally unique on id but PostgreSQL
-- requires a key matching the referenced (church_id,id) column list.
ALTER TABLE public.accounting_journal_lines
    ADD CONSTRAINT accounting_journal_lines_church_id_id_uk UNIQUE (church_id,id);

-- Constraints, indexes, forced RLS, scoped read policies, deny-by-default
-- table grants and immutable/audit triggers for the recovered tables.
DO $ensure_accounting_event_ticket_accounting_snapshots_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_accounting_snapshots_pkey') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_accounting_snapshots_pkey" PRIMARY KEY (transaction_id);
    END IF;
END;
$ensure_accounting_event_ticket_accounting_snapshots_pkey$;
DO $ensure_accounting_event_ticket_mapping_audit_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_pkey') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_pkey$;
DO $ensure_accounting_event_ticket_mappings_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_pkey') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_event_ticket_mappings_pkey$;
DO $ensure_accounting_fiscal_year_close_items_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_pkey') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_pkey$;
DO $ensure_accounting_fiscal_year_close_runs_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_pkey') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_pkey$;
DO $ensure_accounting_fund_net_asset_mappings_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_pkey') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_pkey$;
DO $ensure_accounting_reconciliation_accounts_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_pkey') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliation_accounts_pkey$;
DO $ensure_accounting_reconciliation_matches_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_pkey') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliation_matches_pkey$;
DO $ensure_accounting_reconciliation_statement_lines_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_pkey') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_pkey$;
DO $ensure_accounting_reconciliation_statements_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_pkey') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliation_statements_pkey$;
DO $ensure_accounting_reconciliations_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_pkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliations_pkey$;

DO $ensure_accounting_event_ticket_accounting_snapshots_order_id_key$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_accounting_snapshots_order_id_key') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_accounting_snapshots_order_id_key" UNIQUE (order_id);
    END IF;
END;
$ensure_accounting_event_ticket_accounting_snapshots_order_id_key$;
DO $ensure_accounting_event_ticket_mappings_church_id_key$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_church_id_key') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_church_id_key" UNIQUE (church_id);
    END IF;
END;
$ensure_accounting_event_ticket_mappings_church_id_key$;
DO $ensure_accounting_fiscal_year_close_items_church_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_church_id_uk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_church_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_church_id_uk$;
DO $ensure_accounting_fiscal_year_close_items_run_line_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_run_line_uk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_run_line_uk" UNIQUE (church_id, close_run_id, line_number);
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_run_line_uk$;
DO $ensure_accounting_fiscal_year_close_runs_church_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_church_id_uk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_church_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_church_id_uk$;
DO $ensure_accounting_fiscal_year_close_runs_year_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_year_uk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_year_uk" UNIQUE (church_id, fiscal_year_start);
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_year_uk$;
DO $ensure_accounting_fund_net_asset_mappings_church_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_church_id_uk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_church_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_church_id_uk$;
DO $ensure_accounting_fund_net_asset_mappings_fund_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_fund_uk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_fund_uk" UNIQUE (church_id, fund_id);
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_fund_uk$;
DO $ensure_accounting_reconciliation_accounts_church_id_id_currency_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_church_id_id_currency_uk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_church_id_id_currency_uk" UNIQUE (church_id, id, currency);
    END IF;
END;
$ensure_accounting_reconciliation_accounts_church_id_id_currency_uk$;
DO $ensure_accounting_reconciliation_accounts_church_id_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_church_id_id_uk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_church_id_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_reconciliation_accounts_church_id_id_uk$;
DO $ensure_accounting_reconciliation_accounts_ledger_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_ledger_uk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_ledger_uk" UNIQUE (church_id, ledger_account_id);
    END IF;
END;
$ensure_accounting_reconciliation_accounts_ledger_uk$;
DO $ensure_accounting_reconciliation_matches_pair_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_pair_uk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_pair_uk" UNIQUE (church_id, reconciliation_id, statement_line_id, journal_line_id);
    END IF;
END;
$ensure_accounting_reconciliation_matches_pair_uk$;
DO $ensure_accounting_reconciliation_statement_lines_church_id_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_church_id_id_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_church_id_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_church_id_id_uk$;
DO $ensure_accounting_reconciliation_statement_lines_number_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_number_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_number_uk" UNIQUE (church_id, statement_id, line_number);
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_number_uk$;
DO $ensure_accounting_reconciliation_statement_lines_source_key_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_source_key_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_source_key_uk" UNIQUE (church_id, statement_id, source_line_key);
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_source_key_uk$;
DO $ensure_accounting_reconciliation_statements_church_id_id_currency_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_church_id_id_currency_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_church_id_id_currency_uk" UNIQUE (church_id, id, currency);
    END IF;
END;
$ensure_accounting_reconciliation_statements_church_id_id_currency_uk$;
DO $ensure_accounting_reconciliation_statements_church_id_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_church_id_id_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_church_id_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_reconciliation_statements_church_id_id_uk$;
DO $ensure_accounting_reconciliations_church_id_id_currency_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_church_id_id_currency_uk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_church_id_id_currency_uk" UNIQUE (church_id, id, currency);
    END IF;
END;
$ensure_accounting_reconciliations_church_id_id_currency_uk$;
DO $ensure_accounting_reconciliations_church_id_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_church_id_id_uk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_church_id_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_reconciliations_church_id_id_uk$;
DO $ensure_accounting_reconciliations_statement_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_statement_uk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_statement_uk" UNIQUE (church_id, statement_id);
    END IF;
END;
$ensure_accounting_reconciliations_statement_uk$;

DO $ensure_accounting_event_ticket_snapshots_functional_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_functional_amount_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_functional_amount_chk" CHECK (((functional_amount > (0)::numeric) AND ((functional_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (((functional_currency = 'UGX'::text) AND (functional_amount = trunc(functional_amount))) OR ((functional_currency = 'USD'::text) AND (functional_amount = round(functional_amount, 2))))));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_functional_amount_chk$;
DO $ensure_accounting_event_ticket_snapshots_functional_currency_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_functional_currency_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_functional_currency_chk" CHECK ((functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text])));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_functional_currency_chk$;
DO $ensure_accounting_event_ticket_snapshots_mapping_version_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_mapping_version_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_mapping_version_chk" CHECK ((mapping_version > 0));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_mapping_version_chk$;
DO $ensure_accounting_event_ticket_snapshots_rate_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_rate_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_rate_chk" CHECK (((exchange_rate > (0)::numeric) AND ((exchange_rate)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (exchange_rate = round(exchange_rate, 10)) AND (((source_currency = functional_currency) AND (exchange_rate = (1)::numeric) AND (exchange_rate_id IS NULL)) OR ((source_currency <> functional_currency) AND (exchange_rate_id IS NOT NULL)))));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_rate_chk$;
DO $ensure_accounting_event_ticket_snapshots_source_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_source_amount_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_amount_chk" CHECK (((source_amount > (0)::numeric) AND ((source_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (((source_currency_minor_unit_exponent IS NULL) AND (source_currency = ANY (ARRAY['UGX'::text, 'USD'::text])) AND (((source_currency = 'UGX'::text) AND (source_amount = trunc(source_amount))) OR ((source_currency = 'USD'::text) AND (source_amount = round(source_amount, 2))))) OR ((source_currency_minor_unit_exponent IS NOT NULL) AND ((source_currency_minor_unit_exponent >= 0) AND (source_currency_minor_unit_exponent <= 4)) AND (source_amount = round(source_amount, (source_currency_minor_unit_exponent)::integer))))));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_source_amount_chk$;
DO $ensure_accounting_event_ticket_snapshots_source_currency_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_source_currency_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_currency_chk" CHECK ((source_currency ~ '^[A-Z]{3}$'::text));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_source_currency_chk$;
DO $ensure_accounting_event_ticket_mapping_audit_action_check$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_action_check') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_action_check" CHECK ((action = ANY (ARRAY['created'::text, 'updated'::text])));
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_action_check$;
DO $ensure_accounting_event_ticket_mapping_audit_snapshot_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_snapshot_chk') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_snapshot_chk" CHECK (((jsonb_typeof(new_snapshot) = 'object'::text) AND ((old_snapshot IS NULL) OR (jsonb_typeof(old_snapshot) = 'object'::text))));
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_snapshot_chk$;
DO $ensure_accounting_event_ticket_mappings_distinct_accounts_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_distinct_accounts_chk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_distinct_accounts_chk" CHECK (((clearing_account_id <> deferred_revenue_account_id) AND (clearing_account_id <> ticket_income_account_id) AND (deferred_revenue_account_id <> ticket_income_account_id)));
    END IF;
END;
$ensure_accounting_event_ticket_mappings_distinct_accounts_chk$;
DO $ensure_accounting_event_ticket_mappings_version_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_version_chk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_version_chk" CHECK ((mapping_version > 0));
    END IF;
END;
$ensure_accounting_event_ticket_mappings_version_chk$;
DO $ensure_accounting_fiscal_year_close_items_amounts_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_amounts_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_amounts_chk" CHECK (((debit_amount >= (0)::numeric) AND (credit_amount >= (0)::numeric) AND (((debit_amount > (0)::numeric) AND (credit_amount = (0)::numeric)) OR ((credit_amount > (0)::numeric) AND (debit_amount = (0)::numeric)))));
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_amounts_chk$;
DO $ensure_accounting_fiscal_year_close_items_description_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_description_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_description_chk" CHECK (((length(btrim(account_code_snapshot)) > 0) AND (length(btrim(account_name_snapshot)) > 0) AND ((length(btrim(line_description_snapshot)) >= 1) AND (length(btrim(line_description_snapshot)) <= 500))));
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_description_chk$;
DO $ensure_accounting_fiscal_year_close_items_line_kind_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_line_kind_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_line_kind_chk" CHECK ((line_kind = ANY (ARRAY['temporary_account'::text, 'net_asset_offset'::text])));
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_line_kind_chk$;
DO $ensure_accounting_fiscal_year_close_items_line_no_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_line_no_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_line_no_chk" CHECK ((line_number > 0));
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_line_no_chk$;
DO $ensure_accounting_fiscal_year_close_runs_currency_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_currency_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_currency_chk" CHECK ((functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text])));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_currency_chk$;
DO $ensure_accounting_fiscal_year_close_runs_dates_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_dates_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_dates_chk" CHECK ((fiscal_year_end >= fiscal_year_start));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_dates_chk$;
DO $ensure_accounting_fiscal_year_close_runs_reason_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_reason_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_reason_chk" CHECK (((length(btrim(reason)) >= 10) AND (length(btrim(reason)) <= 500)));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_reason_chk$;
DO $ensure_accounting_fiscal_year_close_runs_state_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_state_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_state_chk" CHECK ((((status = 'prepared'::text) AND (closed_at IS NULL) AND (closed_by IS NULL)) OR ((status = 'closed'::text) AND (closed_at IS NOT NULL) AND (closed_by IS NOT NULL))));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_state_chk$;
DO $ensure_accounting_fiscal_year_close_runs_status_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_status_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_status_chk" CHECK ((status = ANY (ARRAY['prepared'::text, 'closed'::text])));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_status_chk$;
DO $ensure_accounting_fund_net_asset_mappings_reason_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_reason_chk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_reason_chk" CHECK (((length(btrim(change_reason)) >= 10) AND (length(btrim(change_reason)) <= 500)));
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_reason_chk$;
DO $ensure_accounting_reconciliation_accounts_bank_identity_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_bank_identity_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_bank_identity_chk" CHECK (((account_kind <> 'bank'::text) OR ((institution_name IS NOT NULL) AND (account_identifier_last4 IS NOT NULL))));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_bank_identity_chk$;
DO $ensure_accounting_reconciliation_accounts_institution_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_institution_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_institution_chk" CHECK (((institution_name IS NULL) OR (length(btrim(institution_name)) <= 120)));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_institution_chk$;
DO $ensure_accounting_reconciliation_accounts_kind_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_kind_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_kind_chk" CHECK ((account_kind = ANY (ARRAY['bank'::text, 'cash'::text, 'mobile_money'::text])));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_kind_chk$;
DO $ensure_accounting_reconciliation_accounts_last4_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_last4_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_last4_chk" CHECK (((account_identifier_last4 IS NULL) OR (account_identifier_last4 ~ '^[0-9]{4}$'::text)));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_last4_chk$;
DO $ensure_accounting_reconciliation_accounts_name_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_name_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_name_chk" CHECK (((length(btrim(display_name)) >= 1) AND (length(btrim(display_name)) <= 120)));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_name_chk$;
DO $ensure_accounting_reconciliation_matches_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_amount_chk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_amount_chk" CHECK (((matched_amount > (0)::numeric) AND ((matched_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliation_matches_amount_chk$;
DO $ensure_accounting_reconciliation_matches_functional_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_functional_amount_chk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_functional_amount_chk" CHECK (((functional_matched_amount >= (0)::numeric) AND ((functional_matched_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliation_matches_functional_amount_chk$;
DO $ensure_accounting_reconciliation_statement_lines_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_amount_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_amount_chk" CHECK (((amount > (0)::numeric) AND ((amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((running_balance IS NULL) OR ((running_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_amount_chk$;
DO $ensure_accounting_reconciliation_statement_lines_description_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_description_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_description_chk" CHECK (((length(btrim(description)) >= 1) AND (length(btrim(description)) <= 500)));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_description_chk$;
DO $ensure_accounting_reconciliation_statement_lines_direction_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_direction_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_direction_chk" CHECK ((direction = ANY (ARRAY['debit'::text, 'credit'::text])));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_direction_chk$;
DO $ensure_accounting_reconciliation_statement_lines_number_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_number_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_number_chk" CHECK ((line_number > 0));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_number_chk$;
DO $ensure_accounting_reconciliation_statement_lines_reference_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_reference_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_reference_chk" CHECK (((reference IS NULL) OR (length(reference) <= 160)));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_reference_chk$;
DO $ensure_accounting_reconciliation_statement_lines_source_key_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_source_key_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_source_key_chk" CHECK (((source_line_key IS NULL) OR ((length(source_line_key) >= 1) AND (length(source_line_key) <= 160))));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_source_key_chk$;
DO $ensure_accounting_reconciliation_statements_amounts_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_amounts_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_amounts_finite_chk" CHECK ((((opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliation_statements_amounts_finite_chk$;
DO $ensure_accounting_reconciliation_statements_cash_count_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_cash_count_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_cash_count_chk" CHECK ((((statement_type = 'cash_count'::text) AND (statement_start_date = statement_end_date) AND (cash_count_details IS NOT NULL) AND (jsonb_typeof(cash_count_details) = 'object'::text)) OR ((statement_type <> 'cash_count'::text) AND (cash_count_details IS NULL))));
    END IF;
END;
$ensure_accounting_reconciliation_statements_cash_count_chk$;
DO $ensure_accounting_reconciliation_statements_dates_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_dates_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_dates_chk" CHECK ((statement_end_date >= statement_start_date));
    END IF;
END;
$ensure_accounting_reconciliation_statements_dates_chk$;
DO $ensure_accounting_reconciliation_statements_file_hash_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_file_hash_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_file_hash_chk" CHECK (((import_sha256 IS NULL) OR (import_sha256 ~ '^[0-9a-fA-F]{64}$'::text)));
    END IF;
END;
$ensure_accounting_reconciliation_statements_file_hash_chk$;
DO $ensure_accounting_reconciliation_statements_file_name_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_file_name_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_file_name_chk" CHECK (((import_file_name IS NULL) OR (length(import_file_name) <= 255)));
    END IF;
END;
$ensure_accounting_reconciliation_statements_file_name_chk$;
DO $ensure_accounting_reconciliation_statements_number_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_number_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_number_chk" CHECK (((length(btrim(statement_number)) >= 1) AND (length(btrim(statement_number)) <= 120)));
    END IF;
END;
$ensure_accounting_reconciliation_statements_number_chk$;
DO $ensure_accounting_reconciliation_statements_status_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_status_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_status_chk" CHECK ((status = ANY (ARRAY['imported'::text, 'reconciled'::text, 'voided'::text])));
    END IF;
END;
$ensure_accounting_reconciliation_statements_status_chk$;
DO $ensure_accounting_reconciliation_statements_type_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_type_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_type_chk" CHECK ((statement_type = ANY (ARRAY['bank_statement'::text, 'mobile_money_statement'::text, 'cash_count'::text])));
    END IF;
END;
$ensure_accounting_reconciliation_statements_type_chk$;
DO $ensure_accounting_reconciliations_approval_separation_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_approval_separation_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_approval_separation_chk" CHECK (((approved_by IS NULL) OR (approved_by <> prepared_by)));
    END IF;
END;
$ensure_accounting_reconciliations_approval_separation_chk$;
DO $ensure_accounting_reconciliations_approved_state_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_approved_state_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_approved_state_chk" CHECK (((status <> ALL (ARRAY['approved'::text, 'completed'::text])) OR ((approved_at IS NOT NULL) AND (approved_by IS NOT NULL))));
    END IF;
END;
$ensure_accounting_reconciliations_approved_state_chk$;
DO $ensure_accounting_reconciliations_completed_state_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_completed_state_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_completed_state_chk" CHECK (((status <> 'completed'::text) OR ((completed_at IS NOT NULL) AND (completed_by IS NOT NULL))));
    END IF;
END;
$ensure_accounting_reconciliations_completed_state_chk$;
DO $ensure_accounting_reconciliations_functional_close_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_functional_close_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_functional_close_finite_chk" CHECK (((functional_ledger_closing_balance IS NULL) OR ((functional_ledger_closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_functional_close_finite_chk$;
DO $ensure_accounting_reconciliations_functional_open_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_functional_open_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_functional_open_finite_chk" CHECK (((functional_ledger_opening_balance IS NULL) OR ((functional_ledger_opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_functional_open_finite_chk$;
DO $ensure_accounting_reconciliations_ledger_closing_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_ledger_closing_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_ledger_closing_finite_chk" CHECK (((ledger_closing_balance IS NULL) OR ((ledger_closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_ledger_closing_finite_chk$;
DO $ensure_accounting_reconciliations_ledger_opening_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_ledger_opening_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_ledger_opening_finite_chk" CHECK (((ledger_opening_balance IS NULL) OR ((ledger_opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_ledger_opening_finite_chk$;
DO $ensure_accounting_reconciliations_notes_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_notes_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_notes_chk" CHECK (((notes IS NULL) OR (length(notes) <= 2000)));
    END IF;
END;
$ensure_accounting_reconciliations_notes_chk$;
DO $ensure_accounting_reconciliations_reason_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_reason_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_reason_chk" CHECK (((return_reason IS NULL) OR ((length(btrim(return_reason)) >= 10) AND (length(btrim(return_reason)) <= 500))));
    END IF;
END;
$ensure_accounting_reconciliations_reason_chk$;
DO $ensure_accounting_reconciliations_statement_balances_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_statement_balances_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_statement_balances_finite_chk" CHECK ((((statement_opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((statement_closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_statement_balances_finite_chk$;
DO $ensure_accounting_reconciliations_status_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_status_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_status_chk" CHECK ((status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'approved'::text, 'completed'::text, 'cancelled'::text])));
    END IF;
END;
$ensure_accounting_reconciliations_status_chk$;
DO $ensure_accounting_reconciliations_submitted_state_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_submitted_state_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_submitted_state_chk" CHECK (((status <> ALL (ARRAY['submitted'::text, 'approved'::text, 'completed'::text])) OR (submitted_at IS NOT NULL)));
    END IF;
END;
$ensure_accounting_reconciliations_submitted_state_chk$;


DO $ensure_accounting_event_ticket_accounting_snapshots_mapping_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_accounting_snapshots_mapping_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_accounting_snapshots_mapping_id_fkey" FOREIGN KEY (mapping_id) REFERENCES accounting_event_ticket_mappings(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_accounting_snapshots_mapping_id_fkey$;
DO $ensure_accounting_event_ticket_snapshots_church_order_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_church_order_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_church_order_fk" FOREIGN KEY (church_id, order_id) REFERENCES event_ticket_orders(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_church_order_fk$;
DO $ensure_accounting_event_ticket_snapshots_church_transaction_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_church_transaction_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_church_transaction_fk" FOREIGN KEY (church_id, transaction_id) REFERENCES transactions(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_church_transaction_fk$;
DO $ensure_accounting_event_ticket_snapshots_clearing_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_clearing_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_clearing_fk" FOREIGN KEY (church_id, clearing_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_clearing_fk$;
DO $ensure_accounting_event_ticket_snapshots_deferred_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_deferred_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_deferred_fk" FOREIGN KEY (church_id, deferred_revenue_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_deferred_fk$;
DO $ensure_accounting_event_ticket_snapshots_department_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_department_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_department_fk" FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_department_fk$;
-- Deferred until the native multicurrency migration creates accounting_exchange_rates.
DO $ensure_accounting_event_ticket_snapshots_fund_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_fund_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_fund_fk$;
DO $ensure_accounting_event_ticket_snapshots_income_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_income_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_income_fk" FOREIGN KEY (church_id, ticket_income_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_income_fk$;
DO $ensure_accounting_event_ticket_snapshots_source_currency_catalog_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_source_currency_catalog_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_currency_catalog_fk" FOREIGN KEY (source_currency) REFERENCES accounting_currency_catalog(currency_code) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_source_currency_catalog_fk$;
DO $ensure_accounting_event_ticket_snapshots_source_event_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_source_event_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_event_fk" FOREIGN KEY (church_id, payment_source_event_id) REFERENCES accounting_source_events(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_source_event_fk$;
DO $ensure_accounting_event_ticket_mapping_audit_actor_user_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_actor_user_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_actor_user_id_fkey" FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_actor_user_id_fkey$;
DO $ensure_accounting_event_ticket_mapping_audit_church_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_church_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_church_id_fkey" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_church_id_fkey$;
DO $ensure_accounting_event_ticket_mapping_audit_mapping_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_mapping_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_mapping_id_fkey" FOREIGN KEY (mapping_id) REFERENCES accounting_event_ticket_mappings(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_mapping_id_fkey$;
DO $ensure_accounting_event_ticket_mappings_church_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_church_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_church_id_fkey" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_church_id_fkey$;
DO $ensure_accounting_event_ticket_mappings_clearing_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_clearing_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_clearing_fk" FOREIGN KEY (church_id, clearing_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_clearing_fk$;
DO $ensure_accounting_event_ticket_mappings_created_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_created_by_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_created_by_fkey" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_created_by_fkey$;
DO $ensure_accounting_event_ticket_mappings_deferred_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_deferred_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_deferred_fk" FOREIGN KEY (church_id, deferred_revenue_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_deferred_fk$;
DO $ensure_accounting_event_ticket_mappings_department_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_department_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_department_fk" FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_department_fk$;
DO $ensure_accounting_event_ticket_mappings_fund_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_fund_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_fund_fk$;
DO $ensure_accounting_event_ticket_mappings_income_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_income_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_income_fk" FOREIGN KEY (church_id, ticket_income_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_income_fk$;
DO $ensure_accounting_event_ticket_mappings_updated_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_updated_by_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_updated_by_fkey" FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_updated_by_fkey$;
DO $ensure_accounting_fiscal_year_close_items_account_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_account_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_account_fk" FOREIGN KEY (church_id, account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_account_fk$;
DO $ensure_accounting_fiscal_year_close_items_fund_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_fund_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_fund_fk$;
DO $ensure_accounting_fiscal_year_close_items_run_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_run_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_run_fk" FOREIGN KEY (church_id, close_run_id) REFERENCES accounting_fiscal_year_close_runs(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_run_fk$;
DO $ensure_accounting_fiscal_year_close_runs_church_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_church_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_church_fk$;
DO $ensure_accounting_fiscal_year_close_runs_closed_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_closed_by_fkey') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_closed_by_fkey" FOREIGN KEY (closed_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_closed_by_fkey$;
DO $ensure_accounting_fiscal_year_close_runs_journal_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_journal_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_journal_fk" FOREIGN KEY (church_id, journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_journal_fk$;
DO $ensure_accounting_fiscal_year_close_runs_period_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_period_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_period_fk" FOREIGN KEY (church_id, final_period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_period_fk$;
DO $ensure_accounting_fiscal_year_close_runs_prepared_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_prepared_by_fkey') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_prepared_by_fkey" FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_prepared_by_fkey$;
DO $ensure_accounting_fund_net_asset_mappings_account_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_account_fk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_account_fk" FOREIGN KEY (church_id, net_asset_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_account_fk$;
DO $ensure_accounting_fund_net_asset_mappings_church_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_church_fk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_church_fk$;
DO $ensure_accounting_fund_net_asset_mappings_created_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_created_by_fkey') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_created_by_fkey" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_created_by_fkey$;
DO $ensure_accounting_fund_net_asset_mappings_fund_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_fund_fk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_fund_fk$;
DO $ensure_accounting_fund_net_asset_mappings_updated_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_updated_by_fkey') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_updated_by_fkey" FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_updated_by_fkey$;
DO $ensure_accounting_reconciliation_accounts_church_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_church_fk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_accounts_church_fk$;
DO $ensure_accounting_reconciliation_accounts_created_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_created_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_created_by_fkey" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_accounts_created_by_fkey$;
-- Deferred until the native multicurrency migration adds accounting_accounts.currency_code.
DO $ensure_accounting_reconciliation_accounts_ledger_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_ledger_fk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_ledger_fk" FOREIGN KEY (church_id, ledger_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_accounts_ledger_fk$;
DO $ensure_accounting_reconciliation_matches_journal_line_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_journal_line_fk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_journal_line_fk" FOREIGN KEY (church_id, journal_line_id) REFERENCES accounting_journal_lines(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_journal_line_fk$;
DO $ensure_accounting_reconciliation_matches_matched_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_matched_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_matched_by_fkey" FOREIGN KEY (matched_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_matched_by_fkey$;
DO $ensure_accounting_reconciliation_matches_reconciliation_currency_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_reconciliation_currency_fk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_reconciliation_currency_fk" FOREIGN KEY (church_id, reconciliation_id, currency) REFERENCES accounting_reconciliations(church_id, id, currency) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_reconciliation_currency_fk$;
DO $ensure_accounting_reconciliation_matches_reconciliation_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_reconciliation_fk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_reconciliation_fk" FOREIGN KEY (church_id, reconciliation_id) REFERENCES accounting_reconciliations(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_reconciliation_fk$;
DO $ensure_accounting_reconciliation_matches_statement_line_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_statement_line_fk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_statement_line_fk" FOREIGN KEY (church_id, statement_line_id) REFERENCES accounting_reconciliation_statement_lines(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_statement_line_fk$;
DO $ensure_accounting_reconciliation_statement_lines_statement_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_statement_fk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_statement_fk" FOREIGN KEY (church_id, statement_id) REFERENCES accounting_reconciliation_statements(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_statement_fk$;
DO $ensure_accounting_reconciliation_statements_account_currency_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_account_currency_fk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_account_currency_fk" FOREIGN KEY (church_id, reconciliation_account_id, currency) REFERENCES accounting_reconciliation_accounts(church_id, id, currency) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_statements_account_currency_fk$;
DO $ensure_accounting_reconciliation_statements_account_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_account_fk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_account_fk" FOREIGN KEY (church_id, reconciliation_account_id) REFERENCES accounting_reconciliation_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_statements_account_fk$;
DO $ensure_accounting_reconciliation_statements_imported_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_imported_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_imported_by_fkey" FOREIGN KEY (imported_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_statements_imported_by_fkey$;
DO $ensure_accounting_reconciliations_account_currency_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_account_currency_fk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_account_currency_fk" FOREIGN KEY (church_id, reconciliation_account_id, currency) REFERENCES accounting_reconciliation_accounts(church_id, id, currency) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_account_currency_fk$;
DO $ensure_accounting_reconciliations_account_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_account_fk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_account_fk" FOREIGN KEY (church_id, reconciliation_account_id) REFERENCES accounting_reconciliation_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_account_fk$;
DO $ensure_accounting_reconciliations_approved_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_approved_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_approved_by_fkey" FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE SET NULL;
    END IF;
END;
$ensure_accounting_reconciliations_approved_by_fkey$;
DO $ensure_accounting_reconciliations_completed_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_completed_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_completed_by_fkey" FOREIGN KEY (completed_by) REFERENCES auth.users(id) ON DELETE SET NULL;
    END IF;
END;
$ensure_accounting_reconciliations_completed_by_fkey$;
DO $ensure_accounting_reconciliations_period_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_period_fk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_period_fk" FOREIGN KEY (church_id, period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_period_fk$;
DO $ensure_accounting_reconciliations_prepared_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_prepared_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_prepared_by_fkey" FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_prepared_by_fkey$;
DO $ensure_accounting_reconciliations_statement_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_statement_fk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_statement_fk" FOREIGN KEY (church_id, statement_id) REFERENCES accounting_reconciliation_statements(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_statement_fk$;
DO $ensure_accounting_reconciliations_submitted_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_submitted_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_submitted_by_fkey" FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE SET NULL;
    END IF;
END;
$ensure_accounting_reconciliations_submitted_by_fkey$;

ALTER TABLE public.accounting_event_ticket_accounting_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots FORCE ROW LEVEL SECURITY;

CREATE TRIGGER accounting_event_ticket_snapshot_currency_precision_guard_trg BEFORE INSERT ON accounting_event_ticket_accounting_snapshots FOR EACH ROW EXECUTE FUNCTION accounting_event_ticket_snapshot_currency_precision_guard();


REVOKE ALL ON TABLE public.accounting_event_ticket_accounting_snapshots FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_accounting_snapshots TO authenticated;
GRANT SELECT ON TABLE public.accounting_event_ticket_accounting_snapshots TO service_role;

ALTER TABLE public.accounting_event_ticket_mapping_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_mapping_audit FORCE ROW LEVEL SECURITY;



REVOKE ALL ON TABLE public.accounting_event_ticket_mapping_audit FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_mapping_audit TO authenticated;
GRANT SELECT ON TABLE public.accounting_event_ticket_mapping_audit TO service_role;

ALTER TABLE public.accounting_event_ticket_mappings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_mappings FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.accounting_event_ticket_mappings FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_mappings TO authenticated;
GRANT SELECT ON TABLE public.accounting_event_ticket_mappings TO service_role;

CREATE INDEX accounting_fiscal_year_close_items_run_idx ON public.accounting_fiscal_year_close_items USING btree (church_id, close_run_id, line_number);
ALTER TABLE public.accounting_fiscal_year_close_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY "accounting_fiscal_year_close_items_financial_read" ON public.accounting_fiscal_year_close_items AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.fiscal_year.read'::text));
REVOKE ALL ON TABLE public.accounting_fiscal_year_close_items FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fiscal_year_close_items TO authenticated;

CREATE INDEX accounting_fiscal_year_close_runs_church_year_idx ON public.accounting_fiscal_year_close_runs USING btree (church_id, fiscal_year_start, fiscal_year_end, status);
CREATE UNIQUE INDEX accounting_fiscal_year_close_runs_journal_uk ON public.accounting_fiscal_year_close_runs USING btree (church_id, journal_id) WHERE (journal_id IS NOT NULL);
ALTER TABLE public.accounting_fiscal_year_close_runs ENABLE ROW LEVEL SECURITY;
CREATE POLICY "accounting_fiscal_year_close_runs_financial_read" ON public.accounting_fiscal_year_close_runs AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.fiscal_year.read'::text));
REVOKE ALL ON TABLE public.accounting_fiscal_year_close_runs FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fiscal_year_close_runs TO authenticated;

CREATE INDEX accounting_fund_net_asset_mappings_account_idx ON public.accounting_fund_net_asset_mappings USING btree (church_id, net_asset_account_id);
ALTER TABLE public.accounting_fund_net_asset_mappings ENABLE ROW LEVEL SECURITY;
CREATE POLICY "accounting_fund_net_asset_mappings_financial_read" ON public.accounting_fund_net_asset_mappings AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.fiscal_year.read'::text));
REVOKE ALL ON TABLE public.accounting_fund_net_asset_mappings FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fund_net_asset_mappings TO authenticated;

CREATE INDEX accounting_reconciliation_accounts_church_active_idx ON public.accounting_reconciliation_accounts USING btree (church_id, is_active, display_name);
ALTER TABLE public.accounting_reconciliation_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_accounts FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_accounts_financial_read" ON public.accounting_reconciliation_accounts AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_accounts FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_accounts TO authenticated;

CREATE INDEX accounting_reconciliation_matches_journal_line_idx ON public.accounting_reconciliation_matches USING btree (church_id, journal_line_id);
CREATE INDEX accounting_reconciliation_matches_native_scope_idx ON public.accounting_reconciliation_matches USING btree (church_id, currency, journal_line_id);
CREATE INDEX accounting_reconciliation_matches_reconciliation_idx ON public.accounting_reconciliation_matches USING btree (church_id, reconciliation_id);
ALTER TABLE public.accounting_reconciliation_matches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_matches FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_matches_financial_read" ON public.accounting_reconciliation_matches AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_matches FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_matches TO authenticated;

CREATE INDEX accounting_reconciliation_statement_lines_date_idx ON public.accounting_reconciliation_statement_lines USING btree (church_id, statement_id, transaction_date, line_number);
CREATE UNIQUE INDEX accounting_reconciliation_statement_lines_one_opening_balance_u ON public.accounting_reconciliation_statement_lines USING btree (church_id, statement_id) WHERE (is_opening_balance IS TRUE);
ALTER TABLE public.accounting_reconciliation_statement_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_statement_lines FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_statement_lines_financial_read" ON public.accounting_reconciliation_statement_lines AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_statement_lines FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_statement_lines TO authenticated;

CREATE INDEX accounting_reconciliation_statements_account_dates_idx ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, statement_start_date DESC, statement_end_date DESC);
CREATE UNIQUE INDEX accounting_reconciliation_statements_file_hash_uk ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, import_sha256) WHERE ((import_sha256 IS NOT NULL) AND (status <> 'voided'::text));
CREATE INDEX accounting_reconciliation_statements_native_window_idx ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, statement_start_date, statement_end_date) WHERE (status <> 'voided'::text);
CREATE UNIQUE INDEX accounting_reconciliation_statements_number_uk ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, statement_number) WHERE (status <> 'voided'::text);
ALTER TABLE public.accounting_reconciliation_statements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_statements FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_statements_financial_read" ON public.accounting_reconciliation_statements AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_statements FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_statements TO authenticated;

CREATE INDEX accounting_reconciliations_account_idx ON public.accounting_reconciliations USING btree (church_id, reconciliation_account_id, prepared_at DESC);
CREATE INDEX accounting_reconciliations_church_status_idx ON public.accounting_reconciliations USING btree (church_id, status, prepared_at DESC);
CREATE UNIQUE INDEX accounting_reconciliations_one_active_account_uk ON public.accounting_reconciliations USING btree (church_id, reconciliation_account_id) WHERE (status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'approved'::text]));
ALTER TABLE public.accounting_reconciliations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliations FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliations_financial_read" ON public.accounting_reconciliations AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliations FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliations TO authenticated;

COMMIT;
);

-- Trigger function required by the event-ticket snapshot guard.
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

;

ALTER FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard() FROM PUBLIC, anon, authenticated, service_role;

-- The recovered reconciliation-match foreign key scopes journal lines by
-- church. Add the corresponding composite candidate key explicitly; the
-- original journal line primary key is globally unique on id but PostgreSQL
-- requires a key matching the referenced (church_id,id) column list.
ALTER TABLE public.accounting_journal_lines
    ADD CONSTRAINT accounting_journal_lines_church_id_id_uk UNIQUE (church_id,id);

-- Constraints, indexes, forced RLS, scoped read policies, deny-by-default
-- table grants and immutable/audit triggers for the recovered tables.
DO $ensure_accounting_event_ticket_accounting_snapshots_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_accounting_snapshots_pkey') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_accounting_snapshots_pkey" PRIMARY KEY (transaction_id);
    END IF;
END;
$ensure_accounting_event_ticket_accounting_snapshots_pkey$;
DO $ensure_accounting_event_ticket_mapping_audit_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_pkey') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_pkey$;
DO $ensure_accounting_event_ticket_mappings_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_pkey') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_event_ticket_mappings_pkey$;
DO $ensure_accounting_fiscal_year_close_items_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_pkey') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_pkey$;
DO $ensure_accounting_fiscal_year_close_runs_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_pkey') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_pkey$;
DO $ensure_accounting_fund_net_asset_mappings_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_pkey') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_pkey$;
DO $ensure_accounting_reconciliation_accounts_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_pkey') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliation_accounts_pkey$;
DO $ensure_accounting_reconciliation_matches_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_pkey') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliation_matches_pkey$;
DO $ensure_accounting_reconciliation_statement_lines_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_pkey') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_pkey$;
DO $ensure_accounting_reconciliation_statements_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_pkey') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliation_statements_pkey$;
DO $ensure_accounting_reconciliations_pkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_pkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_pkey" PRIMARY KEY (id);
    END IF;
END;
$ensure_accounting_reconciliations_pkey$;

DO $ensure_accounting_event_ticket_accounting_snapshots_order_id_key$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_accounting_snapshots_order_id_key') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_accounting_snapshots_order_id_key" UNIQUE (order_id);
    END IF;
END;
$ensure_accounting_event_ticket_accounting_snapshots_order_id_key$;
DO $ensure_accounting_event_ticket_mappings_church_id_key$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_church_id_key') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_church_id_key" UNIQUE (church_id);
    END IF;
END;
$ensure_accounting_event_ticket_mappings_church_id_key$;
DO $ensure_accounting_fiscal_year_close_items_church_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_church_id_uk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_church_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_church_id_uk$;
DO $ensure_accounting_fiscal_year_close_items_run_line_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_run_line_uk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_run_line_uk" UNIQUE (church_id, close_run_id, line_number);
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_run_line_uk$;
DO $ensure_accounting_fiscal_year_close_runs_church_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_church_id_uk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_church_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_church_id_uk$;
DO $ensure_accounting_fiscal_year_close_runs_year_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_year_uk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_year_uk" UNIQUE (church_id, fiscal_year_start);
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_year_uk$;
DO $ensure_accounting_fund_net_asset_mappings_church_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_church_id_uk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_church_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_church_id_uk$;
DO $ensure_accounting_fund_net_asset_mappings_fund_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_fund_uk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_fund_uk" UNIQUE (church_id, fund_id);
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_fund_uk$;
DO $ensure_accounting_reconciliation_accounts_church_id_id_currency_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_church_id_id_currency_uk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_church_id_id_currency_uk" UNIQUE (church_id, id, currency);
    END IF;
END;
$ensure_accounting_reconciliation_accounts_church_id_id_currency_uk$;
DO $ensure_accounting_reconciliation_accounts_church_id_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_church_id_id_uk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_church_id_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_reconciliation_accounts_church_id_id_uk$;
DO $ensure_accounting_reconciliation_accounts_ledger_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_ledger_uk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_ledger_uk" UNIQUE (church_id, ledger_account_id);
    END IF;
END;
$ensure_accounting_reconciliation_accounts_ledger_uk$;
DO $ensure_accounting_reconciliation_matches_pair_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_pair_uk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_pair_uk" UNIQUE (church_id, reconciliation_id, statement_line_id, journal_line_id);
    END IF;
END;
$ensure_accounting_reconciliation_matches_pair_uk$;
DO $ensure_accounting_reconciliation_statement_lines_church_id_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_church_id_id_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_church_id_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_church_id_id_uk$;
DO $ensure_accounting_reconciliation_statement_lines_number_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_number_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_number_uk" UNIQUE (church_id, statement_id, line_number);
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_number_uk$;
DO $ensure_accounting_reconciliation_statement_lines_source_key_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_source_key_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_source_key_uk" UNIQUE (church_id, statement_id, source_line_key);
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_source_key_uk$;
DO $ensure_accounting_reconciliation_statements_church_id_id_currency_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_church_id_id_currency_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_church_id_id_currency_uk" UNIQUE (church_id, id, currency);
    END IF;
END;
$ensure_accounting_reconciliation_statements_church_id_id_currency_uk$;
DO $ensure_accounting_reconciliation_statements_church_id_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_church_id_id_uk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_church_id_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_reconciliation_statements_church_id_id_uk$;
DO $ensure_accounting_reconciliations_church_id_id_currency_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_church_id_id_currency_uk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_church_id_id_currency_uk" UNIQUE (church_id, id, currency);
    END IF;
END;
$ensure_accounting_reconciliations_church_id_id_currency_uk$;
DO $ensure_accounting_reconciliations_church_id_id_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_church_id_id_uk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_church_id_id_uk" UNIQUE (church_id, id);
    END IF;
END;
$ensure_accounting_reconciliations_church_id_id_uk$;
DO $ensure_accounting_reconciliations_statement_uk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_statement_uk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_statement_uk" UNIQUE (church_id, statement_id);
    END IF;
END;
$ensure_accounting_reconciliations_statement_uk$;

DO $ensure_accounting_event_ticket_snapshots_functional_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_functional_amount_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_functional_amount_chk" CHECK (((functional_amount > (0)::numeric) AND ((functional_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (((functional_currency = 'UGX'::text) AND (functional_amount = trunc(functional_amount))) OR ((functional_currency = 'USD'::text) AND (functional_amount = round(functional_amount, 2))))));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_functional_amount_chk$;
DO $ensure_accounting_event_ticket_snapshots_functional_currency_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_functional_currency_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_functional_currency_chk" CHECK ((functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text])));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_functional_currency_chk$;
DO $ensure_accounting_event_ticket_snapshots_mapping_version_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_mapping_version_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_mapping_version_chk" CHECK ((mapping_version > 0));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_mapping_version_chk$;
DO $ensure_accounting_event_ticket_snapshots_rate_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_rate_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_rate_chk" CHECK (((exchange_rate > (0)::numeric) AND ((exchange_rate)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (exchange_rate = round(exchange_rate, 10)) AND (((source_currency = functional_currency) AND (exchange_rate = (1)::numeric) AND (exchange_rate_id IS NULL)) OR ((source_currency <> functional_currency) AND (exchange_rate_id IS NOT NULL)))));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_rate_chk$;
DO $ensure_accounting_event_ticket_snapshots_source_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_source_amount_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_amount_chk" CHECK (((source_amount > (0)::numeric) AND ((source_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (((source_currency_minor_unit_exponent IS NULL) AND (source_currency = ANY (ARRAY['UGX'::text, 'USD'::text])) AND (((source_currency = 'UGX'::text) AND (source_amount = trunc(source_amount))) OR ((source_currency = 'USD'::text) AND (source_amount = round(source_amount, 2))))) OR ((source_currency_minor_unit_exponent IS NOT NULL) AND ((source_currency_minor_unit_exponent >= 0) AND (source_currency_minor_unit_exponent <= 4)) AND (source_amount = round(source_amount, (source_currency_minor_unit_exponent)::integer))))));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_source_amount_chk$;
DO $ensure_accounting_event_ticket_snapshots_source_currency_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_source_currency_chk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_currency_chk" CHECK ((source_currency ~ '^[A-Z]{3}$'::text));
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_source_currency_chk$;
DO $ensure_accounting_event_ticket_mapping_audit_action_check$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_action_check') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_action_check" CHECK ((action = ANY (ARRAY['created'::text, 'updated'::text])));
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_action_check$;
DO $ensure_accounting_event_ticket_mapping_audit_snapshot_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_snapshot_chk') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_snapshot_chk" CHECK (((jsonb_typeof(new_snapshot) = 'object'::text) AND ((old_snapshot IS NULL) OR (jsonb_typeof(old_snapshot) = 'object'::text))));
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_snapshot_chk$;
DO $ensure_accounting_event_ticket_mappings_distinct_accounts_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_distinct_accounts_chk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_distinct_accounts_chk" CHECK (((clearing_account_id <> deferred_revenue_account_id) AND (clearing_account_id <> ticket_income_account_id) AND (deferred_revenue_account_id <> ticket_income_account_id)));
    END IF;
END;
$ensure_accounting_event_ticket_mappings_distinct_accounts_chk$;
DO $ensure_accounting_event_ticket_mappings_version_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_version_chk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_version_chk" CHECK ((mapping_version > 0));
    END IF;
END;
$ensure_accounting_event_ticket_mappings_version_chk$;
DO $ensure_accounting_fiscal_year_close_items_amounts_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_amounts_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_amounts_chk" CHECK (((debit_amount >= (0)::numeric) AND (credit_amount >= (0)::numeric) AND (((debit_amount > (0)::numeric) AND (credit_amount = (0)::numeric)) OR ((credit_amount > (0)::numeric) AND (debit_amount = (0)::numeric)))));
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_amounts_chk$;
DO $ensure_accounting_fiscal_year_close_items_description_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_description_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_description_chk" CHECK (((length(btrim(account_code_snapshot)) > 0) AND (length(btrim(account_name_snapshot)) > 0) AND ((length(btrim(line_description_snapshot)) >= 1) AND (length(btrim(line_description_snapshot)) <= 500))));
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_description_chk$;
DO $ensure_accounting_fiscal_year_close_items_line_kind_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_line_kind_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_line_kind_chk" CHECK ((line_kind = ANY (ARRAY['temporary_account'::text, 'net_asset_offset'::text])));
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_line_kind_chk$;
DO $ensure_accounting_fiscal_year_close_items_line_no_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_line_no_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_line_no_chk" CHECK ((line_number > 0));
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_line_no_chk$;
DO $ensure_accounting_fiscal_year_close_runs_currency_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_currency_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_currency_chk" CHECK ((functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text])));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_currency_chk$;
DO $ensure_accounting_fiscal_year_close_runs_dates_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_dates_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_dates_chk" CHECK ((fiscal_year_end >= fiscal_year_start));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_dates_chk$;
DO $ensure_accounting_fiscal_year_close_runs_reason_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_reason_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_reason_chk" CHECK (((length(btrim(reason)) >= 10) AND (length(btrim(reason)) <= 500)));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_reason_chk$;
DO $ensure_accounting_fiscal_year_close_runs_state_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_state_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_state_chk" CHECK ((((status = 'prepared'::text) AND (closed_at IS NULL) AND (closed_by IS NULL)) OR ((status = 'closed'::text) AND (closed_at IS NOT NULL) AND (closed_by IS NOT NULL))));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_state_chk$;
DO $ensure_accounting_fiscal_year_close_runs_status_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_status_chk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_status_chk" CHECK ((status = ANY (ARRAY['prepared'::text, 'closed'::text])));
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_status_chk$;
DO $ensure_accounting_fund_net_asset_mappings_reason_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_reason_chk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_reason_chk" CHECK (((length(btrim(change_reason)) >= 10) AND (length(btrim(change_reason)) <= 500)));
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_reason_chk$;
DO $ensure_accounting_reconciliation_accounts_bank_identity_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_bank_identity_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_bank_identity_chk" CHECK (((account_kind <> 'bank'::text) OR ((institution_name IS NOT NULL) AND (account_identifier_last4 IS NOT NULL))));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_bank_identity_chk$;
DO $ensure_accounting_reconciliation_accounts_institution_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_institution_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_institution_chk" CHECK (((institution_name IS NULL) OR (length(btrim(institution_name)) <= 120)));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_institution_chk$;
DO $ensure_accounting_reconciliation_accounts_kind_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_kind_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_kind_chk" CHECK ((account_kind = ANY (ARRAY['bank'::text, 'cash'::text, 'mobile_money'::text])));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_kind_chk$;
DO $ensure_accounting_reconciliation_accounts_last4_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_last4_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_last4_chk" CHECK (((account_identifier_last4 IS NULL) OR (account_identifier_last4 ~ '^[0-9]{4}$'::text)));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_last4_chk$;
DO $ensure_accounting_reconciliation_accounts_name_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_name_chk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_name_chk" CHECK (((length(btrim(display_name)) >= 1) AND (length(btrim(display_name)) <= 120)));
    END IF;
END;
$ensure_accounting_reconciliation_accounts_name_chk$;
DO $ensure_accounting_reconciliation_matches_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_amount_chk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_amount_chk" CHECK (((matched_amount > (0)::numeric) AND ((matched_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliation_matches_amount_chk$;
DO $ensure_accounting_reconciliation_matches_functional_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_functional_amount_chk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_functional_amount_chk" CHECK (((functional_matched_amount >= (0)::numeric) AND ((functional_matched_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliation_matches_functional_amount_chk$;
DO $ensure_accounting_reconciliation_statement_lines_amount_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_amount_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_amount_chk" CHECK (((amount > (0)::numeric) AND ((amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((running_balance IS NULL) OR ((running_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_amount_chk$;
DO $ensure_accounting_reconciliation_statement_lines_description_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_description_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_description_chk" CHECK (((length(btrim(description)) >= 1) AND (length(btrim(description)) <= 500)));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_description_chk$;
DO $ensure_accounting_reconciliation_statement_lines_direction_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_direction_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_direction_chk" CHECK ((direction = ANY (ARRAY['debit'::text, 'credit'::text])));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_direction_chk$;
DO $ensure_accounting_reconciliation_statement_lines_number_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_number_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_number_chk" CHECK ((line_number > 0));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_number_chk$;
DO $ensure_accounting_reconciliation_statement_lines_reference_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_reference_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_reference_chk" CHECK (((reference IS NULL) OR (length(reference) <= 160)));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_reference_chk$;
DO $ensure_accounting_reconciliation_statement_lines_source_key_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_source_key_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_source_key_chk" CHECK (((source_line_key IS NULL) OR ((length(source_line_key) >= 1) AND (length(source_line_key) <= 160))));
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_source_key_chk$;
DO $ensure_accounting_reconciliation_statements_amounts_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_amounts_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_amounts_finite_chk" CHECK ((((opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliation_statements_amounts_finite_chk$;
DO $ensure_accounting_reconciliation_statements_cash_count_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_cash_count_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_cash_count_chk" CHECK ((((statement_type = 'cash_count'::text) AND (statement_start_date = statement_end_date) AND (cash_count_details IS NOT NULL) AND (jsonb_typeof(cash_count_details) = 'object'::text)) OR ((statement_type <> 'cash_count'::text) AND (cash_count_details IS NULL))));
    END IF;
END;
$ensure_accounting_reconciliation_statements_cash_count_chk$;
DO $ensure_accounting_reconciliation_statements_dates_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_dates_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_dates_chk" CHECK ((statement_end_date >= statement_start_date));
    END IF;
END;
$ensure_accounting_reconciliation_statements_dates_chk$;
DO $ensure_accounting_reconciliation_statements_file_hash_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_file_hash_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_file_hash_chk" CHECK (((import_sha256 IS NULL) OR (import_sha256 ~ '^[0-9a-fA-F]{64}$'::text)));
    END IF;
END;
$ensure_accounting_reconciliation_statements_file_hash_chk$;
DO $ensure_accounting_reconciliation_statements_file_name_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_file_name_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_file_name_chk" CHECK (((import_file_name IS NULL) OR (length(import_file_name) <= 255)));
    END IF;
END;
$ensure_accounting_reconciliation_statements_file_name_chk$;
DO $ensure_accounting_reconciliation_statements_number_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_number_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_number_chk" CHECK (((length(btrim(statement_number)) >= 1) AND (length(btrim(statement_number)) <= 120)));
    END IF;
END;
$ensure_accounting_reconciliation_statements_number_chk$;
DO $ensure_accounting_reconciliation_statements_status_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_status_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_status_chk" CHECK ((status = ANY (ARRAY['imported'::text, 'reconciled'::text, 'voided'::text])));
    END IF;
END;
$ensure_accounting_reconciliation_statements_status_chk$;
DO $ensure_accounting_reconciliation_statements_type_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_type_chk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_type_chk" CHECK ((statement_type = ANY (ARRAY['bank_statement'::text, 'mobile_money_statement'::text, 'cash_count'::text])));
    END IF;
END;
$ensure_accounting_reconciliation_statements_type_chk$;
DO $ensure_accounting_reconciliations_approval_separation_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_approval_separation_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_approval_separation_chk" CHECK (((approved_by IS NULL) OR (approved_by <> prepared_by)));
    END IF;
END;
$ensure_accounting_reconciliations_approval_separation_chk$;
DO $ensure_accounting_reconciliations_approved_state_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_approved_state_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_approved_state_chk" CHECK (((status <> ALL (ARRAY['approved'::text, 'completed'::text])) OR ((approved_at IS NOT NULL) AND (approved_by IS NOT NULL))));
    END IF;
END;
$ensure_accounting_reconciliations_approved_state_chk$;
DO $ensure_accounting_reconciliations_completed_state_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_completed_state_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_completed_state_chk" CHECK (((status <> 'completed'::text) OR ((completed_at IS NOT NULL) AND (completed_by IS NOT NULL))));
    END IF;
END;
$ensure_accounting_reconciliations_completed_state_chk$;
DO $ensure_accounting_reconciliations_functional_close_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_functional_close_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_functional_close_finite_chk" CHECK (((functional_ledger_closing_balance IS NULL) OR ((functional_ledger_closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_functional_close_finite_chk$;
DO $ensure_accounting_reconciliations_functional_open_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_functional_open_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_functional_open_finite_chk" CHECK (((functional_ledger_opening_balance IS NULL) OR ((functional_ledger_opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_functional_open_finite_chk$;
DO $ensure_accounting_reconciliations_ledger_closing_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_ledger_closing_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_ledger_closing_finite_chk" CHECK (((ledger_closing_balance IS NULL) OR ((ledger_closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_ledger_closing_finite_chk$;
DO $ensure_accounting_reconciliations_ledger_opening_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_ledger_opening_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_ledger_opening_finite_chk" CHECK (((ledger_opening_balance IS NULL) OR ((ledger_opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_ledger_opening_finite_chk$;
DO $ensure_accounting_reconciliations_notes_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_notes_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_notes_chk" CHECK (((notes IS NULL) OR (length(notes) <= 2000)));
    END IF;
END;
$ensure_accounting_reconciliations_notes_chk$;
DO $ensure_accounting_reconciliations_reason_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_reason_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_reason_chk" CHECK (((return_reason IS NULL) OR ((length(btrim(return_reason)) >= 10) AND (length(btrim(return_reason)) <= 500))));
    END IF;
END;
$ensure_accounting_reconciliations_reason_chk$;
DO $ensure_accounting_reconciliations_statement_balances_finite_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_statement_balances_finite_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_statement_balances_finite_chk" CHECK ((((statement_opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((statement_closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
    END IF;
END;
$ensure_accounting_reconciliations_statement_balances_finite_chk$;
DO $ensure_accounting_reconciliations_status_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_status_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_status_chk" CHECK ((status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'approved'::text, 'completed'::text, 'cancelled'::text])));
    END IF;
END;
$ensure_accounting_reconciliations_status_chk$;
DO $ensure_accounting_reconciliations_submitted_state_chk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_submitted_state_chk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_submitted_state_chk" CHECK (((status <> ALL (ARRAY['submitted'::text, 'approved'::text, 'completed'::text])) OR (submitted_at IS NOT NULL)));
    END IF;
END;
$ensure_accounting_reconciliations_submitted_state_chk$;


DO $ensure_accounting_event_ticket_accounting_snapshots_mapping_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_accounting_snapshots_mapping_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_accounting_snapshots_mapping_id_fkey" FOREIGN KEY (mapping_id) REFERENCES accounting_event_ticket_mappings(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_accounting_snapshots_mapping_id_fkey$;
DO $ensure_accounting_event_ticket_snapshots_church_order_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_church_order_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_church_order_fk" FOREIGN KEY (church_id, order_id) REFERENCES event_ticket_orders(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_church_order_fk$;
DO $ensure_accounting_event_ticket_snapshots_church_transaction_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_church_transaction_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_church_transaction_fk" FOREIGN KEY (church_id, transaction_id) REFERENCES transactions(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_church_transaction_fk$;
DO $ensure_accounting_event_ticket_snapshots_clearing_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_clearing_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_clearing_fk" FOREIGN KEY (church_id, clearing_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_clearing_fk$;
DO $ensure_accounting_event_ticket_snapshots_deferred_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_deferred_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_deferred_fk" FOREIGN KEY (church_id, deferred_revenue_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_deferred_fk$;
DO $ensure_accounting_event_ticket_snapshots_department_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_department_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_department_fk" FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_department_fk$;
-- Deferred until the native multicurrency migration creates accounting_exchange_rates.
DO $ensure_accounting_event_ticket_snapshots_fund_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_fund_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_fund_fk$;
DO $ensure_accounting_event_ticket_snapshots_income_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_income_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_income_fk" FOREIGN KEY (church_id, ticket_income_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_income_fk$;
DO $ensure_accounting_event_ticket_snapshots_source_currency_catalog_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_source_currency_catalog_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_currency_catalog_fk" FOREIGN KEY (source_currency) REFERENCES accounting_currency_catalog(currency_code) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_source_currency_catalog_fk$;
DO $ensure_accounting_event_ticket_snapshots_source_event_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_accounting_snapshots'::regclass AND conname='accounting_event_ticket_snapshots_source_event_fk') THEN
        ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_event_fk" FOREIGN KEY (church_id, payment_source_event_id) REFERENCES accounting_source_events(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_snapshots_source_event_fk$;
DO $ensure_accounting_event_ticket_mapping_audit_actor_user_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_actor_user_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_actor_user_id_fkey" FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_actor_user_id_fkey$;
DO $ensure_accounting_event_ticket_mapping_audit_church_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_church_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_church_id_fkey" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_church_id_fkey$;
DO $ensure_accounting_event_ticket_mapping_audit_mapping_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mapping_audit'::regclass AND conname='accounting_event_ticket_mapping_audit_mapping_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_mapping_id_fkey" FOREIGN KEY (mapping_id) REFERENCES accounting_event_ticket_mappings(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mapping_audit_mapping_id_fkey$;
DO $ensure_accounting_event_ticket_mappings_church_id_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_church_id_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_church_id_fkey" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_church_id_fkey$;
DO $ensure_accounting_event_ticket_mappings_clearing_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_clearing_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_clearing_fk" FOREIGN KEY (church_id, clearing_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_clearing_fk$;
DO $ensure_accounting_event_ticket_mappings_created_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_created_by_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_created_by_fkey" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_created_by_fkey$;
DO $ensure_accounting_event_ticket_mappings_deferred_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_deferred_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_deferred_fk" FOREIGN KEY (church_id, deferred_revenue_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_deferred_fk$;
DO $ensure_accounting_event_ticket_mappings_department_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_department_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_department_fk" FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_department_fk$;
DO $ensure_accounting_event_ticket_mappings_fund_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_fund_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_fund_fk$;
DO $ensure_accounting_event_ticket_mappings_income_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_income_fk') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_income_fk" FOREIGN KEY (church_id, ticket_income_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_income_fk$;
DO $ensure_accounting_event_ticket_mappings_updated_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_event_ticket_mappings'::regclass AND conname='accounting_event_ticket_mappings_updated_by_fkey') THEN
        ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_updated_by_fkey" FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_event_ticket_mappings_updated_by_fkey$;
DO $ensure_accounting_fiscal_year_close_items_account_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_account_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_account_fk" FOREIGN KEY (church_id, account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_account_fk$;
DO $ensure_accounting_fiscal_year_close_items_fund_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_fund_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_fund_fk$;
DO $ensure_accounting_fiscal_year_close_items_run_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_items'::regclass AND conname='accounting_fiscal_year_close_items_run_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_run_fk" FOREIGN KEY (church_id, close_run_id) REFERENCES accounting_fiscal_year_close_runs(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_items_run_fk$;
DO $ensure_accounting_fiscal_year_close_runs_church_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_church_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_church_fk$;
DO $ensure_accounting_fiscal_year_close_runs_closed_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_closed_by_fkey') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_closed_by_fkey" FOREIGN KEY (closed_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_closed_by_fkey$;
DO $ensure_accounting_fiscal_year_close_runs_journal_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_journal_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_journal_fk" FOREIGN KEY (church_id, journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_journal_fk$;
DO $ensure_accounting_fiscal_year_close_runs_period_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_period_fk') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_period_fk" FOREIGN KEY (church_id, final_period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_period_fk$;
DO $ensure_accounting_fiscal_year_close_runs_prepared_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fiscal_year_close_runs'::regclass AND conname='accounting_fiscal_year_close_runs_prepared_by_fkey') THEN
        ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_prepared_by_fkey" FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fiscal_year_close_runs_prepared_by_fkey$;
DO $ensure_accounting_fund_net_asset_mappings_account_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_account_fk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_account_fk" FOREIGN KEY (church_id, net_asset_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_account_fk$;
DO $ensure_accounting_fund_net_asset_mappings_church_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_church_fk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_church_fk$;
DO $ensure_accounting_fund_net_asset_mappings_created_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_created_by_fkey') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_created_by_fkey" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_created_by_fkey$;
DO $ensure_accounting_fund_net_asset_mappings_fund_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_fund_fk') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_fund_fk$;
DO $ensure_accounting_fund_net_asset_mappings_updated_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_fund_net_asset_mappings'::regclass AND conname='accounting_fund_net_asset_mappings_updated_by_fkey') THEN
        ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_updated_by_fkey" FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_fund_net_asset_mappings_updated_by_fkey$;
DO $ensure_accounting_reconciliation_accounts_church_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_church_fk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_accounts_church_fk$;
DO $ensure_accounting_reconciliation_accounts_created_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_created_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_created_by_fkey" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_accounts_created_by_fkey$;
-- Deferred until the native multicurrency migration adds accounting_accounts.currency_code.
DO $ensure_accounting_reconciliation_accounts_ledger_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_accounts'::regclass AND conname='accounting_reconciliation_accounts_ledger_fk') THEN
        ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_ledger_fk" FOREIGN KEY (church_id, ledger_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_accounts_ledger_fk$;
DO $ensure_accounting_reconciliation_matches_journal_line_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_journal_line_fk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_journal_line_fk" FOREIGN KEY (church_id, journal_line_id) REFERENCES accounting_journal_lines(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_journal_line_fk$;
DO $ensure_accounting_reconciliation_matches_matched_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_matched_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_matched_by_fkey" FOREIGN KEY (matched_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_matched_by_fkey$;
DO $ensure_accounting_reconciliation_matches_reconciliation_currency_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_reconciliation_currency_fk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_reconciliation_currency_fk" FOREIGN KEY (church_id, reconciliation_id, currency) REFERENCES accounting_reconciliations(church_id, id, currency) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_reconciliation_currency_fk$;
DO $ensure_accounting_reconciliation_matches_reconciliation_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_reconciliation_fk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_reconciliation_fk" FOREIGN KEY (church_id, reconciliation_id) REFERENCES accounting_reconciliations(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_reconciliation_fk$;
DO $ensure_accounting_reconciliation_matches_statement_line_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_matches'::regclass AND conname='accounting_reconciliation_matches_statement_line_fk') THEN
        ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_statement_line_fk" FOREIGN KEY (church_id, statement_line_id) REFERENCES accounting_reconciliation_statement_lines(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_matches_statement_line_fk$;
DO $ensure_accounting_reconciliation_statement_lines_statement_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statement_lines'::regclass AND conname='accounting_reconciliation_statement_lines_statement_fk') THEN
        ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_statement_fk" FOREIGN KEY (church_id, statement_id) REFERENCES accounting_reconciliation_statements(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_statement_lines_statement_fk$;
DO $ensure_accounting_reconciliation_statements_account_currency_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_account_currency_fk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_account_currency_fk" FOREIGN KEY (church_id, reconciliation_account_id, currency) REFERENCES accounting_reconciliation_accounts(church_id, id, currency) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_statements_account_currency_fk$;
DO $ensure_accounting_reconciliation_statements_account_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_account_fk') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_account_fk" FOREIGN KEY (church_id, reconciliation_account_id) REFERENCES accounting_reconciliation_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_statements_account_fk$;
DO $ensure_accounting_reconciliation_statements_imported_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliation_statements'::regclass AND conname='accounting_reconciliation_statements_imported_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_imported_by_fkey" FOREIGN KEY (imported_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliation_statements_imported_by_fkey$;
DO $ensure_accounting_reconciliations_account_currency_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_account_currency_fk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_account_currency_fk" FOREIGN KEY (church_id, reconciliation_account_id, currency) REFERENCES accounting_reconciliation_accounts(church_id, id, currency) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_account_currency_fk$;
DO $ensure_accounting_reconciliations_account_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_account_fk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_account_fk" FOREIGN KEY (church_id, reconciliation_account_id) REFERENCES accounting_reconciliation_accounts(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_account_fk$;
DO $ensure_accounting_reconciliations_approved_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_approved_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_approved_by_fkey" FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE SET NULL;
    END IF;
END;
$ensure_accounting_reconciliations_approved_by_fkey$;
DO $ensure_accounting_reconciliations_completed_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_completed_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_completed_by_fkey" FOREIGN KEY (completed_by) REFERENCES auth.users(id) ON DELETE SET NULL;
    END IF;
END;
$ensure_accounting_reconciliations_completed_by_fkey$;
DO $ensure_accounting_reconciliations_period_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_period_fk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_period_fk" FOREIGN KEY (church_id, period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_period_fk$;
DO $ensure_accounting_reconciliations_prepared_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_prepared_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_prepared_by_fkey" FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_prepared_by_fkey$;
DO $ensure_accounting_reconciliations_statement_fk$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_statement_fk') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_statement_fk" FOREIGN KEY (church_id, statement_id) REFERENCES accounting_reconciliation_statements(church_id, id) ON DELETE RESTRICT;
    END IF;
END;
$ensure_accounting_reconciliations_statement_fk$;
DO $ensure_accounting_reconciliations_submitted_by_fkey$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.accounting_reconciliations'::regclass AND conname='accounting_reconciliations_submitted_by_fkey') THEN
        ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_submitted_by_fkey" FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE SET NULL;
    END IF;
END;
$ensure_accounting_reconciliations_submitted_by_fkey$;

ALTER TABLE public.accounting_event_ticket_accounting_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_event_ticket_snapshots_financial_read" ON public.accounting_event_ticket_accounting_snapshots AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.journals.read'::text));
CREATE TRIGGER accounting_event_ticket_snapshot_currency_precision_guard_trg BEFORE INSERT ON accounting_event_ticket_accounting_snapshots FOR EACH ROW EXECUTE FUNCTION accounting_event_ticket_snapshot_currency_precision_guard();
CREATE TRIGGER accounting_event_ticket_snapshots_immutable_trg BEFORE DELETE OR UPDATE ON accounting_event_ticket_accounting_snapshots FOR EACH ROW EXECUTE FUNCTION accounting_prevent_audit_mutation();
CREATE TRIGGER accounting_event_ticket_snapshots_no_truncate_trg BEFORE TRUNCATE ON accounting_event_ticket_accounting_snapshots FOR EACH STATEMENT EXECUTE FUNCTION accounting_prevent_ledger_truncate();
REVOKE ALL ON TABLE public.accounting_event_ticket_accounting_snapshots FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_accounting_snapshots TO authenticated;
GRANT SELECT ON TABLE public.accounting_event_ticket_accounting_snapshots TO service_role;

ALTER TABLE public.accounting_event_ticket_mapping_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_mapping_audit FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_event_ticket_mapping_audit_financial_read" ON public.accounting_event_ticket_mapping_audit AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.journals.read'::text));
CREATE TRIGGER accounting_event_ticket_mapping_audit_immutable_trg BEFORE DELETE OR UPDATE ON accounting_event_ticket_mapping_audit FOR EACH ROW EXECUTE FUNCTION accounting_prevent_audit_mutation();
CREATE TRIGGER accounting_event_ticket_mapping_audit_no_truncate_trg BEFORE TRUNCATE ON accounting_event_ticket_mapping_audit FOR EACH STATEMENT EXECUTE FUNCTION accounting_prevent_ledger_truncate();
REVOKE ALL ON TABLE public.accounting_event_ticket_mapping_audit FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_mapping_audit TO authenticated;
GRANT SELECT ON TABLE public.accounting_event_ticket_mapping_audit TO service_role;

ALTER TABLE public.accounting_event_ticket_mappings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_mappings FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_event_ticket_mappings_financial_read" ON public.accounting_event_ticket_mappings AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.journals.read'::text));
REVOKE ALL ON TABLE public.accounting_event_ticket_mappings FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_mappings TO authenticated;
GRANT SELECT ON TABLE public.accounting_event_ticket_mappings TO service_role;

CREATE INDEX accounting_fiscal_year_close_items_run_idx ON public.accounting_fiscal_year_close_items USING btree (church_id, close_run_id, line_number);
ALTER TABLE public.accounting_fiscal_year_close_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY "accounting_fiscal_year_close_items_financial_read" ON public.accounting_fiscal_year_close_items AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.fiscal_year.read'::text));
REVOKE ALL ON TABLE public.accounting_fiscal_year_close_items FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fiscal_year_close_items TO authenticated;

CREATE INDEX accounting_fiscal_year_close_runs_church_year_idx ON public.accounting_fiscal_year_close_runs USING btree (church_id, fiscal_year_start, fiscal_year_end, status);
CREATE UNIQUE INDEX accounting_fiscal_year_close_runs_journal_uk ON public.accounting_fiscal_year_close_runs USING btree (church_id, journal_id) WHERE (journal_id IS NOT NULL);
ALTER TABLE public.accounting_fiscal_year_close_runs ENABLE ROW LEVEL SECURITY;
CREATE POLICY "accounting_fiscal_year_close_runs_financial_read" ON public.accounting_fiscal_year_close_runs AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.fiscal_year.read'::text));
REVOKE ALL ON TABLE public.accounting_fiscal_year_close_runs FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fiscal_year_close_runs TO authenticated;

CREATE INDEX accounting_fund_net_asset_mappings_account_idx ON public.accounting_fund_net_asset_mappings USING btree (church_id, net_asset_account_id);
ALTER TABLE public.accounting_fund_net_asset_mappings ENABLE ROW LEVEL SECURITY;
CREATE POLICY "accounting_fund_net_asset_mappings_financial_read" ON public.accounting_fund_net_asset_mappings AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.fiscal_year.read'::text));
REVOKE ALL ON TABLE public.accounting_fund_net_asset_mappings FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fund_net_asset_mappings TO authenticated;

CREATE INDEX accounting_reconciliation_accounts_church_active_idx ON public.accounting_reconciliation_accounts USING btree (church_id, is_active, display_name);
ALTER TABLE public.accounting_reconciliation_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_accounts FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_accounts_financial_read" ON public.accounting_reconciliation_accounts AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_accounts FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_accounts TO authenticated;

CREATE INDEX accounting_reconciliation_matches_journal_line_idx ON public.accounting_reconciliation_matches USING btree (church_id, journal_line_id);
CREATE INDEX accounting_reconciliation_matches_native_scope_idx ON public.accounting_reconciliation_matches USING btree (church_id, currency, journal_line_id);
CREATE INDEX accounting_reconciliation_matches_reconciliation_idx ON public.accounting_reconciliation_matches USING btree (church_id, reconciliation_id);
ALTER TABLE public.accounting_reconciliation_matches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_matches FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_matches_financial_read" ON public.accounting_reconciliation_matches AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_matches FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_matches TO authenticated;

CREATE INDEX accounting_reconciliation_statement_lines_date_idx ON public.accounting_reconciliation_statement_lines USING btree (church_id, statement_id, transaction_date, line_number);
CREATE UNIQUE INDEX accounting_reconciliation_statement_lines_one_opening_balance_u ON public.accounting_reconciliation_statement_lines USING btree (church_id, statement_id) WHERE (is_opening_balance IS TRUE);
ALTER TABLE public.accounting_reconciliation_statement_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_statement_lines FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_statement_lines_financial_read" ON public.accounting_reconciliation_statement_lines AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_statement_lines FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_statement_lines TO authenticated;

CREATE INDEX accounting_reconciliation_statements_account_dates_idx ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, statement_start_date DESC, statement_end_date DESC);
CREATE UNIQUE INDEX accounting_reconciliation_statements_file_hash_uk ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, import_sha256) WHERE ((import_sha256 IS NOT NULL) AND (status <> 'voided'::text));
CREATE INDEX accounting_reconciliation_statements_native_window_idx ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, statement_start_date, statement_end_date) WHERE (status <> 'voided'::text);
CREATE UNIQUE INDEX accounting_reconciliation_statements_number_uk ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, statement_number) WHERE (status <> 'voided'::text);
ALTER TABLE public.accounting_reconciliation_statements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_statements FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_statements_financial_read" ON public.accounting_reconciliation_statements AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_statements FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_statements TO authenticated;

CREATE INDEX accounting_reconciliations_account_idx ON public.accounting_reconciliations USING btree (church_id, reconciliation_account_id, prepared_at DESC);
CREATE INDEX accounting_reconciliations_church_status_idx ON public.accounting_reconciliations USING btree (church_id, status, prepared_at DESC);
CREATE UNIQUE INDEX accounting_reconciliations_one_active_account_uk ON public.accounting_reconciliations USING btree (church_id, reconciliation_account_id) WHERE (status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'approved'::text]));
ALTER TABLE public.accounting_reconciliations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliations FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliations_financial_read" ON public.accounting_reconciliations AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliations FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliations TO authenticated;

COMMIT;
