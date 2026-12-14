-- Live Staging constraints/indexes/RLS/policies/triggers/grants for 11 additional Accounting tables.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- Constraint dependency ordering: PK/UNIQUE first, CHECK second, FOREIGN KEY third.

-- Constraint class p: PRIMARY KEY
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_accounting_snapshots_pkey" PRIMARY KEY (transaction_id);
ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_pkey" PRIMARY KEY (id);
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_pkey" PRIMARY KEY (id);
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_pkey" PRIMARY KEY (id);
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_pkey" PRIMARY KEY (id);
ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_pkey" PRIMARY KEY (id);
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_pkey" PRIMARY KEY (id);
ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_pkey" PRIMARY KEY (id);
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_pkey" PRIMARY KEY (id);
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_pkey" PRIMARY KEY (id);
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_pkey" PRIMARY KEY (id);

-- Constraint class u: UNIQUE
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_accounting_snapshots_order_id_key" UNIQUE (order_id);
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_church_id_key" UNIQUE (church_id);
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_church_id_uk" UNIQUE (church_id, id);
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_run_line_uk" UNIQUE (church_id, close_run_id, line_number);
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_church_id_uk" UNIQUE (church_id, id);
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_year_uk" UNIQUE (church_id, fiscal_year_start);
ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_church_id_uk" UNIQUE (church_id, id);
ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_fund_uk" UNIQUE (church_id, fund_id);
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_church_id_id_currency_uk" UNIQUE (church_id, id, currency);
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_church_id_id_uk" UNIQUE (church_id, id);
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_ledger_uk" UNIQUE (church_id, ledger_account_id);
ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_pair_uk" UNIQUE (church_id, reconciliation_id, statement_line_id, journal_line_id);
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_church_id_id_uk" UNIQUE (church_id, id);
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_number_uk" UNIQUE (church_id, statement_id, line_number);
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_source_key_uk" UNIQUE (church_id, statement_id, source_line_key);
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_church_id_id_currency_uk" UNIQUE (church_id, id, currency);
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_church_id_id_uk" UNIQUE (church_id, id);
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_church_id_id_currency_uk" UNIQUE (church_id, id, currency);
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_church_id_id_uk" UNIQUE (church_id, id);
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_statement_uk" UNIQUE (church_id, statement_id);

-- Constraint class c: CHECK
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_functional_amount_chk" CHECK (((functional_amount > (0)::numeric) AND ((functional_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (((functional_currency = 'UGX'::text) AND (functional_amount = trunc(functional_amount))) OR ((functional_currency = 'USD'::text) AND (functional_amount = round(functional_amount, 2))))));
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_functional_currency_chk" CHECK ((functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text])));
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_mapping_version_chk" CHECK ((mapping_version > 0));
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_rate_chk" CHECK (((exchange_rate > (0)::numeric) AND ((exchange_rate)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (exchange_rate = round(exchange_rate, 10)) AND (((source_currency = functional_currency) AND (exchange_rate = (1)::numeric) AND (exchange_rate_id IS NULL)) OR ((source_currency <> functional_currency) AND (exchange_rate_id IS NOT NULL)))));
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_amount_chk" CHECK (((source_amount > (0)::numeric) AND ((source_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (((source_currency_minor_unit_exponent IS NULL) AND (source_currency = ANY (ARRAY['UGX'::text, 'USD'::text])) AND (((source_currency = 'UGX'::text) AND (source_amount = trunc(source_amount))) OR ((source_currency = 'USD'::text) AND (source_amount = round(source_amount, 2))))) OR ((source_currency_minor_unit_exponent IS NOT NULL) AND ((source_currency_minor_unit_exponent >= 0) AND (source_currency_minor_unit_exponent <= 4)) AND (source_amount = round(source_amount, (source_currency_minor_unit_exponent)::integer))))));
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_currency_chk" CHECK ((source_currency ~ '^[A-Z]{3}$'::text));
ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_action_check" CHECK ((action = ANY (ARRAY['created'::text, 'updated'::text])));
ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_snapshot_chk" CHECK (((jsonb_typeof(new_snapshot) = 'object'::text) AND ((old_snapshot IS NULL) OR (jsonb_typeof(old_snapshot) = 'object'::text))));
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_distinct_accounts_chk" CHECK (((clearing_account_id <> deferred_revenue_account_id) AND (clearing_account_id <> ticket_income_account_id) AND (deferred_revenue_account_id <> ticket_income_account_id)));
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_version_chk" CHECK ((mapping_version > 0));
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_amounts_chk" CHECK (((debit_amount >= (0)::numeric) AND (credit_amount >= (0)::numeric) AND (((debit_amount > (0)::numeric) AND (credit_amount = (0)::numeric)) OR ((credit_amount > (0)::numeric) AND (debit_amount = (0)::numeric)))));
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_description_chk" CHECK (((length(btrim(account_code_snapshot)) > 0) AND (length(btrim(account_name_snapshot)) > 0) AND ((length(btrim(line_description_snapshot)) >= 1) AND (length(btrim(line_description_snapshot)) <= 500))));
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_line_kind_chk" CHECK ((line_kind = ANY (ARRAY['temporary_account'::text, 'net_asset_offset'::text])));
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_line_no_chk" CHECK ((line_number > 0));
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_currency_chk" CHECK ((functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text])));
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_dates_chk" CHECK ((fiscal_year_end >= fiscal_year_start));
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_reason_chk" CHECK (((length(btrim(reason)) >= 10) AND (length(btrim(reason)) <= 500)));
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_state_chk" CHECK ((((status = 'prepared'::text) AND (closed_at IS NULL) AND (closed_by IS NULL)) OR ((status = 'closed'::text) AND (closed_at IS NOT NULL) AND (closed_by IS NOT NULL))));
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_status_chk" CHECK ((status = ANY (ARRAY['prepared'::text, 'closed'::text])));
ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_reason_chk" CHECK (((length(btrim(change_reason)) >= 10) AND (length(btrim(change_reason)) <= 500)));
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_bank_identity_chk" CHECK (((account_kind <> 'bank'::text) OR ((institution_name IS NOT NULL) AND (account_identifier_last4 IS NOT NULL))));
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_institution_chk" CHECK (((institution_name IS NULL) OR (length(btrim(institution_name)) <= 120)));
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_kind_chk" CHECK ((account_kind = ANY (ARRAY['bank'::text, 'cash'::text, 'mobile_money'::text])));
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_last4_chk" CHECK (((account_identifier_last4 IS NULL) OR (account_identifier_last4 ~ '^[0-9]{4}$'::text)));
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_name_chk" CHECK (((length(btrim(display_name)) >= 1) AND (length(btrim(display_name)) <= 120)));
ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_amount_chk" CHECK (((matched_amount > (0)::numeric) AND ((matched_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_functional_amount_chk" CHECK (((functional_matched_amount >= (0)::numeric) AND ((functional_matched_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_amount_chk" CHECK (((amount > (0)::numeric) AND ((amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((running_balance IS NULL) OR ((running_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))));
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_description_chk" CHECK (((length(btrim(description)) >= 1) AND (length(btrim(description)) <= 500)));
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_direction_chk" CHECK ((direction = ANY (ARRAY['debit'::text, 'credit'::text])));
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_number_chk" CHECK ((line_number > 0));
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_reference_chk" CHECK (((reference IS NULL) OR (length(reference) <= 160)));
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_source_key_chk" CHECK (((source_line_key IS NULL) OR ((length(source_line_key) >= 1) AND (length(source_line_key) <= 160))));
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_amounts_finite_chk" CHECK ((((opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_cash_count_chk" CHECK ((((statement_type = 'cash_count'::text) AND (statement_start_date = statement_end_date) AND (cash_count_details IS NOT NULL) AND (jsonb_typeof(cash_count_details) = 'object'::text)) OR ((statement_type <> 'cash_count'::text) AND (cash_count_details IS NULL))));
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_dates_chk" CHECK ((statement_end_date >= statement_start_date));
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_file_hash_chk" CHECK (((import_sha256 IS NULL) OR (import_sha256 ~ '^[0-9a-fA-F]{64}$'::text)));
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_file_name_chk" CHECK (((import_file_name IS NULL) OR (length(import_file_name) <= 255)));
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_number_chk" CHECK (((length(btrim(statement_number)) >= 1) AND (length(btrim(statement_number)) <= 120)));
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_status_chk" CHECK ((status = ANY (ARRAY['imported'::text, 'reconciled'::text, 'voided'::text])));
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_type_chk" CHECK ((statement_type = ANY (ARRAY['bank_statement'::text, 'mobile_money_statement'::text, 'cash_count'::text])));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_approval_separation_chk" CHECK (((approved_by IS NULL) OR (approved_by <> prepared_by)));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_approved_state_chk" CHECK (((status <> ALL (ARRAY['approved'::text, 'completed'::text])) OR ((approved_at IS NOT NULL) AND (approved_by IS NOT NULL))));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_completed_state_chk" CHECK (((status <> 'completed'::text) OR ((completed_at IS NOT NULL) AND (completed_by IS NOT NULL))));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_functional_close_finite_chk" CHECK (((functional_ledger_closing_balance IS NULL) OR ((functional_ledger_closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_functional_open_finite_chk" CHECK (((functional_ledger_opening_balance IS NULL) OR ((functional_ledger_opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_ledger_closing_finite_chk" CHECK (((ledger_closing_balance IS NULL) OR ((ledger_closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_ledger_opening_finite_chk" CHECK (((ledger_opening_balance IS NULL) OR ((ledger_opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_notes_chk" CHECK (((notes IS NULL) OR (length(notes) <= 2000)));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_reason_chk" CHECK (((return_reason IS NULL) OR ((length(btrim(return_reason)) >= 10) AND (length(btrim(return_reason)) <= 500))));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_statement_balances_finite_chk" CHECK ((((statement_opening_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((statement_closing_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_status_chk" CHECK ((status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'approved'::text, 'completed'::text, 'cancelled'::text])));
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_submitted_state_chk" CHECK (((status <> ALL (ARRAY['submitted'::text, 'approved'::text, 'completed'::text])) OR (submitted_at IS NOT NULL)));

-- Constraint class x: EXCLUDE

-- Constraint class f: FOREIGN KEY
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_accounting_snapshots_mapping_id_fkey" FOREIGN KEY (mapping_id) REFERENCES accounting_event_ticket_mappings(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_church_order_fk" FOREIGN KEY (church_id, order_id) REFERENCES event_ticket_orders(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_church_transaction_fk" FOREIGN KEY (church_id, transaction_id) REFERENCES transactions(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_clearing_fk" FOREIGN KEY (church_id, clearing_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_deferred_fk" FOREIGN KEY (church_id, deferred_revenue_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_department_fk" FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_exchange_rate_fk" FOREIGN KEY (church_id, exchange_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_income_fk" FOREIGN KEY (church_id, ticket_income_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_currency_catalog_fk" FOREIGN KEY (source_currency) REFERENCES accounting_currency_catalog(currency_code) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ADD CONSTRAINT "accounting_event_ticket_snapshots_source_event_fk" FOREIGN KEY (church_id, payment_source_event_id) REFERENCES accounting_source_events(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_actor_user_id_fkey" FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_church_id_fkey" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mapping_audit ADD CONSTRAINT "accounting_event_ticket_mapping_audit_mapping_id_fkey" FOREIGN KEY (mapping_id) REFERENCES accounting_event_ticket_mappings(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_church_id_fkey" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_clearing_fk" FOREIGN KEY (church_id, clearing_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_created_by_fkey" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_deferred_fk" FOREIGN KEY (church_id, deferred_revenue_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_department_fk" FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_income_fk" FOREIGN KEY (church_id, ticket_income_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_event_ticket_mappings ADD CONSTRAINT "accounting_event_ticket_mappings_updated_by_fkey" FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_account_fk" FOREIGN KEY (church_id, account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fiscal_year_close_items ADD CONSTRAINT "accounting_fiscal_year_close_items_run_fk" FOREIGN KEY (church_id, close_run_id) REFERENCES accounting_fiscal_year_close_runs(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_closed_by_fkey" FOREIGN KEY (closed_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_journal_fk" FOREIGN KEY (church_id, journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_period_fk" FOREIGN KEY (church_id, final_period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fiscal_year_close_runs ADD CONSTRAINT "accounting_fiscal_year_close_runs_prepared_by_fkey" FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_account_fk" FOREIGN KEY (church_id, net_asset_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_created_by_fkey" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_fund_net_asset_mappings ADD CONSTRAINT "accounting_fund_net_asset_mappings_updated_by_fkey" FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_created_by_fkey" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_ledger_currency_fk" FOREIGN KEY (church_id, ledger_account_id, currency) REFERENCES accounting_accounts(church_id, id, currency_code) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_accounts ADD CONSTRAINT "accounting_reconciliation_accounts_ledger_fk" FOREIGN KEY (church_id, ledger_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_journal_line_fk" FOREIGN KEY (church_id, journal_line_id) REFERENCES accounting_journal_lines(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_matched_by_fkey" FOREIGN KEY (matched_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_reconciliation_currency_fk" FOREIGN KEY (church_id, reconciliation_id, currency) REFERENCES accounting_reconciliations(church_id, id, currency) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_reconciliation_fk" FOREIGN KEY (church_id, reconciliation_id) REFERENCES accounting_reconciliations(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_matches ADD CONSTRAINT "accounting_reconciliation_matches_statement_line_fk" FOREIGN KEY (church_id, statement_line_id) REFERENCES accounting_reconciliation_statement_lines(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_statement_lines ADD CONSTRAINT "accounting_reconciliation_statement_lines_statement_fk" FOREIGN KEY (church_id, statement_id) REFERENCES accounting_reconciliation_statements(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_account_currency_fk" FOREIGN KEY (church_id, reconciliation_account_id, currency) REFERENCES accounting_reconciliation_accounts(church_id, id, currency) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_account_fk" FOREIGN KEY (church_id, reconciliation_account_id) REFERENCES accounting_reconciliation_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliation_statements ADD CONSTRAINT "accounting_reconciliation_statements_imported_by_fkey" FOREIGN KEY (imported_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_account_currency_fk" FOREIGN KEY (church_id, reconciliation_account_id, currency) REFERENCES accounting_reconciliation_accounts(church_id, id, currency) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_account_fk" FOREIGN KEY (church_id, reconciliation_account_id) REFERENCES accounting_reconciliation_accounts(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_approved_by_fkey" FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE SET NULL;
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_completed_by_fkey" FOREIGN KEY (completed_by) REFERENCES auth.users(id) ON DELETE SET NULL;
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_period_fk" FOREIGN KEY (church_id, period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_prepared_by_fkey" FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_statement_fk" FOREIGN KEY (church_id, statement_id) REFERENCES accounting_reconciliation_statements(church_id, id) ON DELETE RESTRICT;
ALTER TABLE public.accounting_reconciliations ADD CONSTRAINT "accounting_reconciliations_submitted_by_fkey" FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE SET NULL;

-- ===== accounting_event_ticket_accounting_snapshots; owner=postgres; RLS=true; FORCE=true =====
ALTER TABLE public.accounting_event_ticket_accounting_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_accounting_snapshots FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_event_ticket_snapshots_financial_read" ON public.accounting_event_ticket_accounting_snapshots AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.journals.read'::text));
CREATE TRIGGER accounting_event_ticket_snapshot_currency_precision_guard_trg BEFORE INSERT ON accounting_event_ticket_accounting_snapshots FOR EACH ROW EXECUTE FUNCTION accounting_event_ticket_snapshot_currency_precision_guard();
CREATE TRIGGER accounting_event_ticket_snapshots_immutable_trg BEFORE DELETE OR UPDATE ON accounting_event_ticket_accounting_snapshots FOR EACH ROW EXECUTE FUNCTION accounting_prevent_audit_mutation();
CREATE TRIGGER accounting_event_ticket_snapshots_no_truncate_trg BEFORE TRUNCATE ON accounting_event_ticket_accounting_snapshots FOR EACH STATEMENT EXECUTE FUNCTION accounting_prevent_ledger_truncate();
REVOKE ALL ON TABLE public.accounting_event_ticket_accounting_snapshots FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_accounting_snapshots TO authenticated;
GRANT SELECT ON TABLE public.accounting_event_ticket_accounting_snapshots TO service_role;

-- ===== accounting_event_ticket_mapping_audit; owner=postgres; RLS=true; FORCE=true =====
ALTER TABLE public.accounting_event_ticket_mapping_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_mapping_audit FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_event_ticket_mapping_audit_financial_read" ON public.accounting_event_ticket_mapping_audit AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.journals.read'::text));
CREATE TRIGGER accounting_event_ticket_mapping_audit_immutable_trg BEFORE DELETE OR UPDATE ON accounting_event_ticket_mapping_audit FOR EACH ROW EXECUTE FUNCTION accounting_prevent_audit_mutation();
CREATE TRIGGER accounting_event_ticket_mapping_audit_no_truncate_trg BEFORE TRUNCATE ON accounting_event_ticket_mapping_audit FOR EACH STATEMENT EXECUTE FUNCTION accounting_prevent_ledger_truncate();
REVOKE ALL ON TABLE public.accounting_event_ticket_mapping_audit FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_mapping_audit TO authenticated;
GRANT SELECT ON TABLE public.accounting_event_ticket_mapping_audit TO service_role;

-- ===== accounting_event_ticket_mappings; owner=postgres; RLS=true; FORCE=true =====
ALTER TABLE public.accounting_event_ticket_mappings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_event_ticket_mappings FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_event_ticket_mappings_financial_read" ON public.accounting_event_ticket_mappings AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.journals.read'::text));
REVOKE ALL ON TABLE public.accounting_event_ticket_mappings FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_event_ticket_mappings TO authenticated;
GRANT SELECT ON TABLE public.accounting_event_ticket_mappings TO service_role;

-- ===== accounting_fiscal_year_close_items; owner=postgres; RLS=true; FORCE=false =====
CREATE INDEX accounting_fiscal_year_close_items_run_idx ON public.accounting_fiscal_year_close_items USING btree (church_id, close_run_id, line_number);
ALTER TABLE public.accounting_fiscal_year_close_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY "accounting_fiscal_year_close_items_financial_read" ON public.accounting_fiscal_year_close_items AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.fiscal_year.read'::text));
REVOKE ALL ON TABLE public.accounting_fiscal_year_close_items FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fiscal_year_close_items TO authenticated;

-- ===== accounting_fiscal_year_close_runs; owner=postgres; RLS=true; FORCE=false =====
CREATE INDEX accounting_fiscal_year_close_runs_church_year_idx ON public.accounting_fiscal_year_close_runs USING btree (church_id, fiscal_year_start, fiscal_year_end, status);
CREATE UNIQUE INDEX accounting_fiscal_year_close_runs_journal_uk ON public.accounting_fiscal_year_close_runs USING btree (church_id, journal_id) WHERE (journal_id IS NOT NULL);
ALTER TABLE public.accounting_fiscal_year_close_runs ENABLE ROW LEVEL SECURITY;
CREATE POLICY "accounting_fiscal_year_close_runs_financial_read" ON public.accounting_fiscal_year_close_runs AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.fiscal_year.read'::text));
REVOKE ALL ON TABLE public.accounting_fiscal_year_close_runs FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fiscal_year_close_runs TO authenticated;

-- ===== accounting_fund_net_asset_mappings; owner=postgres; RLS=true; FORCE=false =====
CREATE INDEX accounting_fund_net_asset_mappings_account_idx ON public.accounting_fund_net_asset_mappings USING btree (church_id, net_asset_account_id);
ALTER TABLE public.accounting_fund_net_asset_mappings ENABLE ROW LEVEL SECURITY;
CREATE POLICY "accounting_fund_net_asset_mappings_financial_read" ON public.accounting_fund_net_asset_mappings AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.fiscal_year.read'::text));
REVOKE ALL ON TABLE public.accounting_fund_net_asset_mappings FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fund_net_asset_mappings TO authenticated;

-- ===== accounting_reconciliation_accounts; owner=postgres; RLS=true; FORCE=true =====
CREATE INDEX accounting_reconciliation_accounts_church_active_idx ON public.accounting_reconciliation_accounts USING btree (church_id, is_active, display_name);
ALTER TABLE public.accounting_reconciliation_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_accounts FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_accounts_financial_read" ON public.accounting_reconciliation_accounts AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_accounts FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_accounts TO authenticated;

-- ===== accounting_reconciliation_matches; owner=postgres; RLS=true; FORCE=true =====
CREATE INDEX accounting_reconciliation_matches_journal_line_idx ON public.accounting_reconciliation_matches USING btree (church_id, journal_line_id);
CREATE INDEX accounting_reconciliation_matches_native_scope_idx ON public.accounting_reconciliation_matches USING btree (church_id, currency, journal_line_id);
CREATE INDEX accounting_reconciliation_matches_reconciliation_idx ON public.accounting_reconciliation_matches USING btree (church_id, reconciliation_id);
ALTER TABLE public.accounting_reconciliation_matches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_matches FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_matches_financial_read" ON public.accounting_reconciliation_matches AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_matches FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_matches TO authenticated;

-- ===== accounting_reconciliation_statement_lines; owner=postgres; RLS=true; FORCE=true =====
CREATE INDEX accounting_reconciliation_statement_lines_date_idx ON public.accounting_reconciliation_statement_lines USING btree (church_id, statement_id, transaction_date, line_number);
CREATE UNIQUE INDEX accounting_reconciliation_statement_lines_one_opening_balance_u ON public.accounting_reconciliation_statement_lines USING btree (church_id, statement_id) WHERE (is_opening_balance IS TRUE);
ALTER TABLE public.accounting_reconciliation_statement_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_statement_lines FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_statement_lines_financial_read" ON public.accounting_reconciliation_statement_lines AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_statement_lines FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_statement_lines TO authenticated;

-- ===== accounting_reconciliation_statements; owner=postgres; RLS=true; FORCE=true =====
CREATE INDEX accounting_reconciliation_statements_account_dates_idx ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, statement_start_date DESC, statement_end_date DESC);
CREATE UNIQUE INDEX accounting_reconciliation_statements_file_hash_uk ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, import_sha256) WHERE ((import_sha256 IS NOT NULL) AND (status <> 'voided'::text));
CREATE INDEX accounting_reconciliation_statements_native_window_idx ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, statement_start_date, statement_end_date) WHERE (status <> 'voided'::text);
CREATE UNIQUE INDEX accounting_reconciliation_statements_number_uk ON public.accounting_reconciliation_statements USING btree (church_id, reconciliation_account_id, statement_number) WHERE (status <> 'voided'::text);
ALTER TABLE public.accounting_reconciliation_statements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliation_statements FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliation_statements_financial_read" ON public.accounting_reconciliation_statements AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliation_statements FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliation_statements TO authenticated;

-- ===== accounting_reconciliations; owner=postgres; RLS=true; FORCE=true =====
CREATE INDEX accounting_reconciliations_account_idx ON public.accounting_reconciliations USING btree (church_id, reconciliation_account_id, prepared_at DESC);
CREATE INDEX accounting_reconciliations_church_status_idx ON public.accounting_reconciliations USING btree (church_id, status, prepared_at DESC);
CREATE UNIQUE INDEX accounting_reconciliations_one_active_account_uk ON public.accounting_reconciliations USING btree (church_id, reconciliation_account_id) WHERE (status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'approved'::text]));
ALTER TABLE public.accounting_reconciliations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_reconciliations FORCE ROW LEVEL SECURITY;
CREATE POLICY "accounting_reconciliations_financial_read" ON public.accounting_reconciliations AS PERMISSIVE FOR SELECT TO authenticated USING (has_church_financial_permission(church_id, 'accounting.reconciliation.read'::text));
REVOKE ALL ON TABLE public.accounting_reconciliations FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_reconciliations TO authenticated;
