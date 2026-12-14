-- Live Staging DDL snapshot for 11 Accounting tables missing from tracked migration history.
-- Captured 2026-12-14. REFERENCE ONLY; do not apply to Staging/Production.
-- This file contains table column structures only. Constraints, indexes, triggers, policies, and grants are in separate references.

CREATE TABLE public.accounting_event_ticket_accounting_snapshots (
transaction_id uuid NOT NULL,
church_id uuid NOT NULL,
order_id uuid NOT NULL,
payment_source_event_id uuid NOT NULL,
mapping_id uuid NOT NULL,
mapping_version integer NOT NULL,
clearing_account_id uuid NOT NULL,
deferred_revenue_account_id uuid NOT NULL,
ticket_income_account_id uuid NOT NULL,
fund_id uuid NOT NULL,
department_id uuid,
source_amount numeric(20,4) NOT NULL,
source_currency text NOT NULL,
functional_currency text NOT NULL,
exchange_rate numeric(20,10) NOT NULL,
exchange_rate_id uuid,
functional_amount numeric(20,4) NOT NULL,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
source_currency_minor_unit_exponent smallint
);

CREATE TABLE public.accounting_event_ticket_mapping_audit (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
mapping_id uuid NOT NULL,
actor_user_id uuid NOT NULL,
action text NOT NULL,
old_snapshot jsonb,
new_snapshot jsonb NOT NULL,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);

CREATE TABLE public.accounting_event_ticket_mappings (
id uuid DEFAULT gen_random_uuid() NOT NULL,
church_id uuid NOT NULL,
mapping_version integer DEFAULT 1 NOT NULL,
clearing_account_id uuid NOT NULL,
deferred_revenue_account_id uuid NOT NULL,
ticket_income_account_id uuid NOT NULL,
fund_id uuid NOT NULL,
department_id uuid,
is_active boolean DEFAULT true NOT NULL,
created_by uuid,
updated_by uuid,
created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);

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
