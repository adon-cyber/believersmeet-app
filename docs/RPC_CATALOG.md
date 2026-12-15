# BelieversMeet — PostgreSQL Function and RPC Catalogue

**Introspection date:** 15 December 2026  
**Target:** BelieversMeet-Staging (namosoubpvwbspuczzqj), PostgreSQL 17.  
**Method:** read-only catalogue inspection of function signatures, return types and PostgreSQL EXECUTE privileges.

## 1. Scope and counts

| Item | Count |
|---|---:|
| Functions in public and private schemas | 398 |
| public-schema functions | 375 |
| private-schema helper functions | 23 |
| public non-trigger functions with EXECUTE for anon and/or authenticated | 255 |
| Trigger-returning functions, excluded from client RPC list | 68 |

The list below is the database-side callable inventory, not a claim that every function is invoked by the current browser source. A function is an RPC candidate only when its schema is exposed and its caller has EXECUTE. Never call a function just because it appears here: read its contract, permissions and side effects first. Some functions mutate financial records, membership, moderation or payment state.

SECURITY DEFINER functions execute with the function owner's privileges. Their caller checks, fixed search_path, grants and input validation are part of the security boundary. SECURITY INVOKER functions run with caller privileges. Trigger-returning functions are not ordinary PostgREST RPCs.

**Prefix counts:** accounting: 77; add: 1; approve: 1; assign: 2; attendance: 11; can: 28; cancel: 1; create: 7; current: 1; end: 2; event: 2; expire: 1; get: 46; has: 1; important: 2; increment: 1; initialize: 1; invite: 2; is: 6; issue: 1; join: 2; list: 3; moderate: 1; publish: 2; record: 1; register: 2; reject: 1; remove: 1; request: 2; respond: 2; resubmit: 1; review: 1; revoke: 2; save: 1; search: 2; set: 5; submit: 2; super: 20; update: 10.

## 2. Public callable functions

### ACCOUNTING

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.accounting_approve_budget(p_budget_id uuid)` | `void` | authenticated | SECURITY DEFINER | Approves only a submitted budget from a different user; any previously approved version for the same church and fiscal year is retained as superseded. |
| `public.accounting_approve_exchange_rate(p_rate_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_approve_fx_valuation(p_run_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_approve_journal(p_journal_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_approve_reconciliation(p_reconciliation_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_approve_reconciliation_v2(p_reconciliation_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_budget_vs_actual(p_budget_id uuid, p_accounting_period_id uuid)` | `TABLE(budget_id uuid, budget_line_id uuid, line_number integer, account_id uuid, account_code text, account_name text, account_type text, fund_id uuid, fund_name text, department_id uuid, department_name text, accounting_period_id uuid, period_name text, period_start date, period_end date, budgeted_amount numeric, actual_amount numeric, variance_amount numeric)` | authenticated | SECURITY DEFINER | Returns monthly budget versus actual by account, fund, and department. Actuals include posted and reversed journals so posted reversing entries offset their reversed originals. |
| `public.accounting_calculate_fx_valuation(p_run_id uuid)` | `integer` | authenticated | SECURITY DEFINER | — |
| `public.accounting_cancel_budget(p_budget_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_cancel_fx_valuation(p_run_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_cancel_reconciliation(p_reconciliation_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_cancel_reconciliation_v2(p_reconciliation_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_close_period(p_period_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_complete_fx_valuation_no_adjustment(p_run_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_complete_reconciliation(p_reconciliation_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_complete_reconciliation_v2(p_reconciliation_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_configure_monetary_account(p_church_id uuid, p_account_id uuid, p_currency_code text, p_monetary_kind text, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_confirm_event_ticket_delivery(p_event_id uuid, p_reason text)` | `jsonb` | authenticated | SECURITY DEFINER | — |
| `public.accounting_correct_exchange_rate(p_rate_id uuid, p_corrected_rate numeric, p_rate_source text, p_source_reference text, p_reason text, p_notes text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_create_budget(p_church_id uuid, p_budget_name text, p_fiscal_year_start date)` | `uuid` | authenticated | SECURITY DEFINER | Creates a first annual church budget in the functional currency after verifying the fiscal-year definition and all 12 monthly periods. |
| `public.accounting_create_budget_revision(p_source_budget_id uuid, p_budget_name text)` | `uuid` | authenticated | SECURITY DEFINER | Creates a new retained budget revision copied from the latest approved, rejected, or cancelled version, including all monthly allocations; revision history remains linear. |
| `public.accounting_create_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_date date, p_rate_type text, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_create_fx_valuation_journal(p_run_id uuid)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_create_journal(p_church_id uuid, p_period_id uuid, p_journal_date date, p_description text, p_lines jsonb)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_create_reconciliation(p_statement_id uuid, p_period_id uuid, p_notes text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_create_reconciliation_account(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_create_reconciliation_account_v2(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_create_reconciliation_v2(p_statement_id uuid, p_period_id uuid, p_notes text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_currency_minor_unit(p_currency_code text)` | `smallint` | authenticated | invoker | — |
| `public.accounting_delete_budget_line(p_line_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_disable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_enable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_finalize_fiscal_year_close(p_close_run_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_get_native_multicurrency_readiness(p_church_id uuid)` | `jsonb` | authenticated | SECURITY DEFINER | Returns the current native-multicurrency feature state and server-calculated blockers. Requires accounting.settings.manage and exposes no user or account secrets. |
| `public.accounting_get_reconciliation_detail_v2(p_reconciliation_id uuid)` | `jsonb` | authenticated | SECURITY DEFINER | — |
| `public.accounting_import_reconciliation_statement(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_import_reconciliation_statement_v2(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_list_reconciliation_accounts_v2(p_church_id uuid)` | `TABLE(reconciliation_account_id uuid, ledger_account_id uuid, account_kind text, display_name text, institution_name text, account_identifier_last4 text, native_currency text, functional_currency text, ledger_account_code text, ledger_account_name text, is_active boolean)` | authenticated | SECURITY DEFINER | — |
| `public.accounting_list_reconciliation_candidate_lines(p_reconciliation_id uuid)` | `TABLE(journal_line_id uuid, journal_id uuid, journal_number text, journal_date date, journal_description text, line_number integer, line_description text, debit_amount numeric, credit_amount numeric, matched_amount numeric, remaining_amount numeric)` | authenticated | SECURITY DEFINER | — |
| `public.accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer, p_offset integer)` | `TABLE(journal_line_id uuid, journal_id uuid, journal_number text, journal_date date, journal_description text, line_number integer, line_description text, native_currency text, account_debit_amount numeric, account_credit_amount numeric, functional_currency text, debit_amount_functional numeric, credit_amount_functional numeric, movement_basis text, matched_amount_native numeric, remaining_amount_native numeric, candidate_total_count bigint)` | authenticated | SECURITY DEFINER | — |
| `public.accounting_list_reconciliation_statements_v2(p_church_id uuid, p_reconciliation_account_id uuid)` | `TABLE(statement_id uuid, reconciliation_account_id uuid, statement_type text, statement_number text, statement_start_date date, statement_end_date date, opening_balance_native numeric, closing_balance_native numeric, native_currency text, status text, imported_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.accounting_list_reconciliations_v2(p_church_id uuid, p_limit integer)` | `TABLE(reconciliation_id uuid, reconciliation_account_id uuid, statement_id uuid, statement_start_date date, statement_end_date date, account_display_name text, native_currency text, functional_currency text, status text, statement_opening_native numeric, statement_closing_native numeric, ledger_opening_native numeric, ledger_closing_native numeric, ledger_opening_functional numeric, ledger_closing_functional numeric, prepared_by uuid, submitted_by uuid, approved_by uuid, completed_by uuid, prepared_at timestamp with time zone, submitted_at timestamp with time zone, approved_at timestamp with time zone, completed_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.accounting_match_reconciliation_line(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_post_journal(p_journal_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_prepare_fx_valuation(p_church_id uuid, p_period_id uuid, p_reason text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_reject_budget(p_budget_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_reopen_period(p_period_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_return_budget(p_budget_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_return_journal_to_draft(p_journal_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_return_reconciliation(p_reconciliation_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_return_reconciliation_v2(p_reconciliation_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_reverse_journal(p_journal_id uuid, p_reversal_date date, p_reason text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_save_budget_line(p_budget_id uuid, p_line_id uuid, p_line_number integer, p_account_id uuid, p_fund_id uuid, p_department_id uuid, p_line_description text)` | `uuid` | authenticated | SECURITY DEFINER | Creates or updates one budget line in a draft or returned budget, validating same-church active income/expense account, fund, and optional department. |
| `public.accounting_set_budget_allocation(p_budget_line_id uuid, p_accounting_period_id uuid, p_budgeted_amount numeric)` | `uuid` | authenticated | SECURITY DEFINER | Upserts one monthly allocation in the budget functional currency with UGX integer or USD two-decimal precision. |
| `public.accounting_set_event_ticket_mapping(p_church_id uuid, p_clearing_account_id uuid, p_deferred_revenue_account_id uuid, p_ticket_income_account_id uuid, p_fund_id uuid, p_department_id uuid)` | `jsonb` | authenticated | SECURITY DEFINER | — |
| `public.accounting_set_fund_net_asset_mapping(p_church_id uuid, p_fund_id uuid, p_net_asset_account_id uuid, p_reason text)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_set_native_multicurrency_journals_enabled(p_church_id uuid, p_enabled boolean, p_reason text)` | `boolean` | authenticated | SECURITY DEFINER | Finance Administrator-only audited native multicurrency feature gate. Rechecks currency accounts, approved closing rates and fund FX mappings before enabling; blocks disabling while non-zero FX positions or unfinished valuation runs exist. |
| `public.accounting_submit_budget(p_budget_id uuid)` | `void` | authenticated | SECURITY DEFINER | Submits a complete 12-month budget for approval. Every line must have all twelve monthly allocation rows. |
| `public.accounting_submit_fx_valuation(p_run_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_submit_journal(p_journal_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_submit_reconciliation(p_reconciliation_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_submit_reconciliation_v2(p_reconciliation_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_trial_balance(p_church_id uuid, p_start_date date, p_end_date date, p_fund_id uuid)` | `TABLE(row_kind text, account_id uuid, account_code text, account_name text, account_type text, normal_balance text, is_active boolean, functional_currency text, opening_debit numeric, opening_credit numeric, period_debits numeric, period_credits numeric, closing_debit numeric, closing_credit numeric, is_balanced boolean)` | authenticated | SECURITY DEFINER | Read-only church-scoped Trial Balance in the church functional currency. Includes posted and reversed journals, supports an optional fund filter, and returns a TOTAL row with opening, period, closing, and balance-check amounts. |
| `public.accounting_unmatch_reconciliation_line(p_match_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_unmatch_reconciliation_line_v2(p_match_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_update_draft_exchange_rate(p_rate_id uuid, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_update_draft_journal(p_journal_id uuid, p_period_id uuid, p_journal_date date, p_description text, p_lines jsonb)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_update_journal_approval_threshold(p_church_id uuid, p_threshold numeric)` | `void` | authenticated | SECURITY DEFINER | Updates the non-negative journal approval threshold using the current ISO 4217 minor-unit exponent; permission-checked and append-audited. |
| `public.accounting_update_reconciliation_account_v2(p_account_id uuid, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_is_active boolean, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_upsert_fx_account_config(p_church_id uuid, p_fund_id uuid, p_realized_gain_account_id uuid, p_realized_loss_account_id uuid, p_unrealized_gain_account_id uuid, p_unrealized_loss_account_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_upsert_giving_category_mapping(p_church_id uuid, p_giving_category text, p_income_account_id uuid, p_clearing_account_id uuid, p_fund_id uuid, p_department_id uuid, p_is_active boolean)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.accounting_void_reconciliation_statement(p_statement_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_void_reconciliation_statement_v2(p_statement_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.accounting_void_unposted_reversal(p_journal_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |

### ADD

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.add_my_church_application_document(p_church_id uuid, p_storage_path text, p_original_filename text, p_document_type text, p_content_type text, p_file_size_bytes integer)` | `uuid` | authenticated | SECURITY DEFINER | — |

### APPROVE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.approve_church_application(p_church_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |

### ASSIGN

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.assign_church_financial_role(p_church_id uuid, p_user_id uuid, p_role_code text, p_reason text)` | `uuid` | authenticated | SECURITY DEFINER | Assigns a financial role through a mandatory reason and audit event. Only the active Church Admin of the same approved church may assign roles; self-assignment remains prohibited. |
| `public.assign_profile_role(p_target_profile_id uuid, p_new_role text)` | `void` | authenticated | SECURITY DEFINER | — |

### ATTENDANCE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.attendance_create_schedule(p_church_id uuid, p_group_id uuid, p_session_type text, p_title text, p_location text, p_time_zone text, p_day_of_week integer, p_local_start_time time without time zone, p_duration_minutes integer, p_recurrence_interval_weeks integer, p_starts_on date, p_ends_on date)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.attendance_expand_schedule(p_schedule_id uuid, p_days_forward integer)` | `integer` | authenticated | SECURITY DEFINER | — |
| `public.attendance_get_session_roster(p_session_id uuid)` | `TABLE(profile_id uuid, display_name text, role text, attendance_status text, checkin_method text, marked_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.attendance_issue_checkin_code(p_session_id uuid)` | `TABLE(checkin_code text, checkin_url_path text, expires_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.attendance_list_manageable_groups(p_church_id uuid)` | `TABLE(group_id uuid, group_name text, group_category text, leader_user_id uuid, group_admin_user_id uuid)` | authenticated | SECURITY DEFINER | — |
| `public.attendance_list_sessions(p_church_id uuid, p_from timestamp with time zone, p_to timestamp with time zone)` | `TABLE(session_id uuid, schedule_id uuid, church_id uuid, group_id uuid, group_name text, session_type text, title text, location text, starts_at timestamp with time zone, ends_at timestamp with time zone, status text, visitor_count integer, expected_count bigint, present_count bigint, late_count bigint, excused_count bigint, absent_count bigint)` | authenticated | SECURITY DEFINER | — |
| `public.attendance_mark_member(p_session_id uuid, p_profile_id uuid, p_status text, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.attendance_my_history(p_limit integer)` | `TABLE(session_id uuid, church_name text, group_name text, title text, session_type text, starts_at timestamp with time zone, attendance_status text, checkin_method text, marked_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.attendance_self_checkin(p_session_id uuid, p_checkin_code text)` | `jsonb` | authenticated | SECURITY DEFINER | — |
| `public.attendance_set_session_status(p_session_id uuid, p_new_status text, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.attendance_set_visitor_count(p_session_id uuid, p_visitor_count integer, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |

### CAN

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.can_access_business_church(p_church_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_access_church_finance_inbox()` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_access_community_needs(p_need_church_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_access_direct_message(p_sender_id uuid, p_receiver_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | Authorizes direct messaging between active, unblocked users of approved churches when they share a church or have an accepted cross-church connection. |
| `public.can_access_event_finance_message(p_sender_id uuid, p_receiver_id uuid, p_legacy_recipient_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_access_feed_church(p_church_id text)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_access_finance_message(p_sender_id uuid, p_receiver_id uuid, p_legacy_recipient_id uuid)` | `boolean` | authenticated, service_role | SECURITY DEFINER | — |
| `public.can_access_group_video_call(p_group_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_church_admin_view_transactions(p_church_id uuid)` | `boolean` | authenticated, service_role | SECURITY DEFINER | — |
| `public.can_create_event(p_church_id uuid, p_host_church_id uuid, p_created_by uuid, p_user_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_delete_important_document_file(p_path text)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_delete_own_business_listing(p_church_id uuid, p_user_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_end_group_video_call(p_session_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_manage_church_content(p_church_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_manage_church_financial_roles(p_church_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | Returns true only for the active, unblocked Church Admin of the specified approved church. Financial role holders and platform Super Admin status do not grant role-management authority. |
| `public.can_manage_event(p_event_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_manage_important_documents(p_church_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_manage_own_community_need(p_need_church_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_read_event_attendee_photo(p_object_name text)` | `boolean` | authenticated | SECURITY DEFINER | Allows an attendee to read their own registered event photo, or an authorised event manager to read event attendee photos. |
| `public.can_read_important_document_file(p_path text)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_rsvp_to_programme(p_programme_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_upload_event_attendee_photo(p_object_name text)` | `boolean` | authenticated | SECURITY DEFINER | Allows only an active authorised event manager to upload an attendee photo under event_id/auth_uid/file path. |
| `public.can_upload_important_document_file(p_path text)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_view_approved_church_groups(p_church_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_view_assigned_church_request(p_church_id uuid, p_request_type text, p_request_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_view_business_listing(p_church_id uuid, p_user_id uuid, p_status text, p_is_approved boolean)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.can_view_event(p_event_id uuid)` | `boolean` | anon, authenticated | SECURITY DEFINER | — |
| `public.can_view_important_document(p_document_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |

### CANCEL

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.cancel_event_registration(p_event_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |

### CREATE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.create_accounting_account(p_church_id uuid, p_account_code text, p_account_name text, p_account_type text, p_normal_balance text, p_parent_account_id uuid, p_description text, p_allow_direct_posting boolean)` | `uuid` | authenticated | SECURITY DEFINER | Creates a church-owned chart-of-accounts entry. Normal balance may be debit or credit independently of account type to support contra accounts; parent must be same-church, active, non-postable, and have the same account type. |
| `public.create_accounting_department(p_church_id uuid, p_department_code text, p_department_name text, p_description text, p_parent_department_id uuid)` | `uuid` | authenticated | SECURITY DEFINER | Creates a church-owned accounting department. Parent department must be active and belong to the same church. |
| `public.create_accounting_fund(p_church_id uuid, p_fund_code text, p_fund_name text, p_fund_type text, p_restriction_description text, p_restriction_reference text, p_designation_authority text, p_designation_date date)` | `uuid` | authenticated | SECURITY DEFINER | Creates a non-default unrestricted, donor-restricted, or board-designated fund with required restriction/designation evidence. |
| `public.create_event_secure(p_title text, p_category text, p_event_date timestamp with time zone, p_location text, p_description text, p_coupon_color text, p_image_url text, p_pricing_type text, p_ticket_price numeric, p_currency_code text)` | `uuid` | authenticated | SECURITY DEFINER | Creates a church event with mandatory Free/Paid pricing and an enabled ISO 4217 currency; church ownership is derived from the authenticated profile. |
| `public.create_group_video_call(p_group_id uuid)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.create_next_church_accounting_fiscal_year(p_church_id uuid)` | `jsonb` | authenticated | SECURITY DEFINER | Creates the next twelve monthly periods after the existing fiscal-year boundary, with church-scoped authorization and an audit event. |
| `public.create_video_call_invitation(p_recipient_id uuid)` | `uuid` | authenticated | SECURITY DEFINER | — |

### CURRENT

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.current_user_church_id()` | `uuid` | authenticated | SECURITY DEFINER | — |

### END

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.end_group_video_call(p_session_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.end_video_call_invitation(p_invitation_id uuid)` | `text` | authenticated | SECURITY DEFINER | — |

### EVENT

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.event_ticket_check_in(p_event_id uuid, p_ticket_reference text)` | `jsonb` | authenticated | SECURITY DEFINER | Atomically checks in one attendee for an event manager. Paid tickets require completed payment and issued-ticket state; free admission requires an issued coupon. |
| `public.event_ticket_create_order(p_event_id uuid)` | `jsonb` | authenticated | SECURITY DEFINER | — |

### EXPIRE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.expire_video_call_invitation(p_invitation_id uuid)` | `text` | authenticated | SECURITY DEFINER | — |

### GET

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.get_admin_church_volunteer_signups(p_church_id uuid)` | `TABLE(id uuid, slot_id uuid, user_id uuid, full_name text, user_email text, phone text, created_at timestamp with time zone, slot_title text, slot_name text)` | authenticated | SECURITY DEFINER | — |
| `public.get_admin_slot_volunteer_signups(p_slot_id uuid)` | `TABLE(id uuid, slot_id uuid, user_id uuid, full_name text, user_email text, phone text, created_at timestamp with time zone, slot_title text, slot_name text)` | authenticated | SECURITY DEFINER | — |
| `public.get_admin_volunteer_roster(p_church_id uuid)` | `TABLE(id uuid, title text, event_date date, description text, assigned_user_id uuid, created_at timestamp with time zone, event_id uuid, church_id uuid, max_capacity integer, is_active boolean)` | authenticated | SECURITY DEFINER | — |
| `public.get_assigned_church_finance_contact()` | `TABLE(id uuid, full_name text)` | authenticated | SECURITY DEFINER | — |
| `public.get_authorized_church_details(p_church_id uuid)` | `TABLE(latitude numeric, longitude numeric, trial_ends_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.get_authorized_church_join_code(p_church_id uuid)` | `TABLE(church_id uuid, church_name text, join_code text)` | authenticated | SECURITY DEFINER | — |
| `public.get_chat_contact(p_user_id uuid)` | `TABLE(id uuid, full_name text, church_id uuid, is_verified boolean, avatar_url text, connection_id uuid, connection_status text, connection_requester_id uuid)` | authenticated | SECURITY DEFINER | — |
| `public.get_chat_directory(p_same_church boolean)` | `TABLE(id uuid, full_name text, church_id uuid, is_verified boolean, avatar_url text, connection_id uuid, connection_status text, connection_requester_id uuid)` | authenticated | SECURITY DEFINER | Returns a limited directory projection. Members of the same approved church are automatically marked connected; cross-church connections use explicit accepted requests. |
| `public.get_church_financial_role_management_data(p_church_id uuid)` | `TABLE(profile_id uuid, full_name text, profile_role text, assignment_id uuid, financial_role_code text, financial_role_name text, financial_role_description text, granted_by uuid, granted_at timestamp with time zone, grant_reason text)` | authenticated | SECURITY DEFINER | Returns active, unblocked members and their active financial role assignments for the authenticated Church Admin of that approved church. |
| `public.get_church_giving_settings(p_church_id uuid)` | `TABLE(church_id uuid, bank_name text, account_name text, account_number text, branch text, momo_name text, momo_number text, airtel_name text, airtel_number text, is_published boolean)` | authenticated | SECURITY DEFINER | — |
| `public.get_church_group_members(p_church_id uuid)` | `TABLE(user_id uuid, full_name text, display_name text)` | authenticated | SECURITY DEFINER | — |
| `public.get_church_leadership_board_roster(p_church_id uuid)` | `TABLE(profile_id uuid, full_name text, role text, is_listed boolean, bio text, image_url text)` | authenticated | SECURITY DEFINER | — |
| `public.get_church_members_for_admin()` | `TABLE(profile_id uuid, full_name text, role text)` | authenticated | SECURITY DEFINER | — |
| `public.get_church_pending_prayer_notifications()` | `TABLE(id uuid, full_name text, created_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.get_church_prayer_moderation(p_church_id uuid)` | `TABLE(id uuid, created_at timestamp with time zone, full_name text, email text, phone text, contact_info text, content text, prayer_request text, request_text text, message text, details text, status text, is_private boolean, is_testimony boolean)` | authenticated | SECURITY DEFINER | — |
| `public.get_church_request_route_roster()` | `TABLE(profile_id uuid, full_name text, role text)` | authenticated | SECURITY DEFINER | — |
| `public.get_church_request_routes(p_church_id uuid)` | `TABLE(request_type text, recipient_profile_id uuid, full_name text, role text)` | authenticated | SECURITY DEFINER | — |
| `public.get_enabled_church_registration_currencies()` | `TABLE(currency text)` | anon, authenticated | SECURITY DEFINER | — |
| `public.get_event_finance_contact(p_event_id uuid)` | `TABLE(id uuid, full_name text)` | authenticated | SECURITY DEFINER | — |
| `public.get_event_invitable_churches(p_event_id uuid)` | `TABLE(id uuid, name text)` | authenticated | SECURITY DEFINER | — |
| `public.get_event_invitable_members(p_event_id uuid)` | `TABLE(id uuid, full_name text)` | authenticated | SECURITY DEFINER | — |
| `public.get_event_pricing_options()` | `TABLE(currency_code text, currency_name text, minor_unit_exponent smallint, is_functional_currency boolean)` | authenticated | SECURITY DEFINER | Returns only current, platform-supported event pricing currencies enabled for the authenticated church, or platform-supported currencies for an unassigned Super Admin. |
| `public.get_event_registration_stats(p_event_ids uuid[])` | `TABLE(event_id uuid, registration_count bigint, is_registered boolean)` | anon, authenticated | SECURITY DEFINER | — |
| `public.get_event_roster(p_event_id uuid)` | `TABLE(registration_id uuid, profile_id uuid, full_name text, email text, avatar_url text, coupon_number text, amount_paid numeric, is_free boolean, created_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.get_event_ticket_finance_contact(p_merchant_reference text)` | `TABLE(id uuid, full_name text)` | authenticated | SECURITY DEFINER | — |
| `public.get_feed_author_profiles(p_user_ids uuid[])` | `TABLE(id uuid, full_name text)` | authenticated | SECURITY DEFINER | — |
| `public.get_finance_inquiries()` | `TABLE(contact_id uuid, contact_full_name text, contact_church_id uuid, last_message text, last_created_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.get_group_member_roster(p_group_id uuid)` | `TABLE(user_id uuid, full_name text, display_name text, avatar_url text)` | authenticated | SECURITY DEFINER | — |
| `public.get_group_member_roster_v2(p_group_id uuid)` | `TABLE(user_id uuid, full_name text, display_name text, avatar_url text, chat_avatar_path text, role text)` | authenticated | SECURITY DEFINER | Returns approved members plus the group creator, appointed leader and assigned group admin. Church Admin identity in group chat is private and never replaced with the church public name/logo. |
| `public.get_managed_events(p_church_id uuid)` | `SETOF events` | authenticated | SECURITY DEFINER | — |
| `public.get_my_chat_identity()` | `jsonb` | authenticated | SECURITY DEFINER | — |
| `public.get_my_church_application_status()` | `TABLE(church_id uuid, church_name text, church_location text, church_address text, submitted_at timestamp with time zone, application_status text, admin_feedback text)` | authenticated | SECURITY DEFINER | — |
| `public.get_my_church_application_status_v2()` | `TABLE(church_id uuid, church_name text, church_location text, church_address text, submitted_at timestamp with time zone, application_status text, admin_feedback text, billing_currency text, join_code text)` | authenticated | SECURITY DEFINER | — |
| `public.get_my_church_registration_details()` | `TABLE(church_id uuid, church_name text, church_location text, church_address text, church_logo_url text, country_code text, billing_currency text, application_status text, admin_feedback text, join_code text, admin_position text)` | authenticated | SECURITY DEFINER | — |
| `public.get_my_church_subscription()` | `TABLE(id uuid, name text, subscription_status text, trial_ends_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.get_my_event_ticket_pesapal_tracking_id(p_merchant_reference text)` | `TABLE(pesapal_tracking_id text)` | authenticated | SECURITY DEFINER | Returns only the Pesapal tracking ID for the authenticated buyer own still-pending event ticket order. Does not expose the transactions table or permit checkout/payment creation. |
| `public.get_my_leadership_followup_overview()` | `TABLE(assignment_id uuid, next_follow_up_at timestamp with time zone, last_contact_at timestamp with time zone, follow_up_outcome text, contact_attempt_count bigint, last_followup_action text, last_followup_note text, last_followup_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.get_my_leadership_inbox(p_limit integer, p_offset integer, p_archive_filter text)` | `TABLE(assignment_id uuid, request_type text, request_id uuid, church_id uuid, church_name text, requester_name text, contact_detail text, request_summary text, created_at timestamp with time zone, request_status text, assignment_status text, is_private boolean, assigned_at timestamp with time zone, is_archived boolean, last_activity_at timestamp with time zone, action_history jsonb)` | authenticated | SECURITY DEFINER | Paged Leadership Inbox for active Pastors/Deacons. Returns open, archived or all requests assigned to the caller, including immutable metadata-only action history. |
| `public.get_my_leadership_inbox_counts()` | `TABLE(total_count bigint, open_count bigint, archived_count bigint)` | authenticated | SECURITY DEFINER | Returns open, archived and total counts for the active Pastor/Deacon caller, scoped to the caller own assignments. |
| `public.get_my_notification_preferences()` | `TABLE(email_mode text, push_enabled boolean, timezone_name text)` | authenticated | SECURITY DEFINER | Returns only the signed-in account notification preferences; does not expose email addresses or push subscription data. |
| `public.get_my_subscription_entitlement()` | `TABLE(has_subscription_entitlement boolean, subscription_status text, trial_ends_at timestamp with time zone, current_period_end timestamp with time zone, next_invoice_at timestamp with time zone, grace_expires_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.get_pending_group_requests(p_group_id uuid)` | `TABLE(user_id uuid, full_name text, display_name text, avatar_url text, requested_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.get_public_church_events(p_church_id uuid, p_limit integer)` | `TABLE(id uuid, title text, description text, event_date timestamp with time zone, location text, bible_link text, category text, image_url text, church_id uuid, host_church_id uuid, coupon_color text)` | anon, authenticated | SECURITY DEFINER | — |
| `public.get_super_admin_church_stats()` | `TABLE(total_churches bigint, pending_approvals bigint)` | authenticated | SECURITY DEFINER | — |
| `public.get_visible_events()` | `TABLE(id uuid, title text, description text, event_date timestamp with time zone, location text, bible_link text, category text, image_url text, church_id uuid, host_church_id uuid, coupon_color text, pricing_type text, ticket_price numeric, currency_code text)` | anon, authenticated | SECURITY DEFINER | Returns events visible to the caller, including explicit event pricing fields. |
| `public.get_volunteer_slot_summaries(p_slot_ids uuid[])` | `TABLE(slot_id uuid, signup_count bigint, is_signed_up_by_me boolean)` | authenticated | SECURITY DEFINER | — |

### HAS

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.has_church_financial_permission(p_church_id uuid, p_permission_key text)` | `boolean` | authenticated | SECURITY DEFINER | Returns true only for the authenticated active, unblocked user affiliated with the specified approved church and holding an active role mapped to the requested permission. Platform Super Admin status grants no implicit access. |

### IMPORTANT

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.important_document_picker_groups()` | `TABLE(id uuid, name text)` | authenticated | SECURITY DEFINER | — |
| `public.important_document_picker_members()` | `TABLE(id uuid, full_name text, display_name text)` | authenticated | SECURITY DEFINER | — |

### INCREMENT

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.increment_post_amen(p_post_id uuid)` | `integer` | authenticated | SECURITY DEFINER | — |

### INITIALIZE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.initialize_church_accounting(p_church_id uuid, p_functional_currency text, p_timezone_name text, p_fiscal_year_start_month smallint)` | `jsonb` | authenticated | SECURITY DEFINER | Initializes one approved church exactly once with accounting settings, a default unrestricted fund, a starter chart of accounts, and twelve monthly periods for the fiscal year containing the current local date. |

### INVITE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.invite_church_to_event(p_event_id uuid, p_target_church_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.invite_member_to_event(p_event_id uuid, p_member_id uuid)` | `uuid` | authenticated | SECURITY DEFINER | — |

### IS

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.is_approved_group_member(p_group_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.is_approved_public_church(p_church_id uuid)` | `boolean` | anon, authenticated | SECURITY DEFINER | — |
| `public.is_current_user_active()` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.is_current_user_church_admin()` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.is_current_user_finance()` | `boolean` | authenticated | SECURITY DEFINER | — |
| `public.is_super_admin()` | `boolean` | authenticated | SECURITY DEFINER | — |

### ISSUE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.issue_event_coupon(p_event_id uuid, p_attendee_email text, p_attendee_name text, p_coupon_number text, p_amount_paid numeric, p_is_free boolean, p_photo_url text)` | `uuid` | authenticated | SECURITY DEFINER | — |

### JOIN

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.join_church_by_code(p_join_code text)` | `TABLE(church_id uuid, church_name text)` | authenticated | SECURITY DEFINER | — |
| `public.join_group(p_group_id uuid)` | `text` | authenticated | SECURITY DEFINER | — |

### LIST

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.list_church_applications()` | `TABLE(application_id uuid, church_name text, church_location text, church_address text, church_description text, submitted_at timestamp with time zone, application_status text, subscription_status text, trial_ends_at timestamp with time zone, admin_feedback text, logo_url text, applicant_user_id uuid, applicant_full_name text, applicant_email text)` | authenticated | SECURITY DEFINER | — |
| `public.list_church_applications_v2()` | `TABLE(application_id uuid, church_name text, church_location text, church_address text, church_description text, registered_at timestamp with time zone, submitted_at timestamp with time zone, application_status text, subscription_status text, trial_ends_at timestamp with time zone, admin_feedback text, logo_url text, applicant_user_id uuid, applicant_full_name text, applicant_email text, applicant_phone text, applicant_profile_status text, applicant_is_verified boolean, applicant_is_blocked boolean, country_code text, billing_currency text, documents jsonb, history jsonb)` | authenticated | SECURITY DEFINER | — |
| `public.list_my_notification_push_devices()` | `TABLE(id uuid, user_agent text, created_at timestamp with time zone, last_seen_at timestamp with time zone, expires_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |

### MODERATE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.moderate_business_listing(p_business_id uuid, p_status text, p_is_approved boolean)` | `void` | authenticated | SECURITY DEFINER | — |

### PUBLISH

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.publish_important_document(p_document_id uuid)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.publish_important_document(p_document_id uuid, p_all_members boolean, p_leadership boolean, p_group_ids uuid[], p_member_ids uuid[])` | `void` | authenticated | SECURITY DEFINER | — |

### RECORD

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.record_my_leadership_followup(p_assignment_id uuid, p_action text, p_next_follow_up_at timestamp with time zone, p_contact_method text, p_outcome text, p_operational_note text)` | `jsonb` | authenticated | SECURITY DEFINER | — |

### REGISTER

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.register_for_event(p_event_id uuid)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.register_my_notification_push_device(p_endpoint text, p_p256dh_key text, p_auth_key text, p_expires_at timestamp with time zone, p_user_agent text)` | `uuid` | authenticated | SECURITY DEFINER | — |

### REJECT

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.reject_church_application(p_church_id uuid, p_feedback text)` | `void` | authenticated | SECURITY DEFINER | — |

### REMOVE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.remove_event_registration(p_registration_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |

### REQUEST

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.request_changes_church_application(p_church_id uuid, p_feedback text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.request_connection(p_recipient_id uuid)` | `jsonb` | authenticated | SECURITY DEFINER | Creates cross-church connection requests only. Members in the same approved church are automatically connected and no request row or notification is created. |

### RESPOND

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.respond_to_connection(p_connection_id uuid, p_response text)` | `jsonb` | authenticated | SECURITY DEFINER | — |
| `public.respond_to_video_call_invitation(p_invitation_id uuid, p_action text)` | `text` | authenticated | SECURITY DEFINER | — |

### RESUBMIT

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.resubmit_church_application(p_name text, p_location text, p_address text, p_logo_url text, p_admin_position text, p_country_code text, p_billing_currency text, p_admin_phone text)` | `TABLE(church_id uuid, join_code text)` | authenticated | SECURITY DEFINER | — |

### REVIEW

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.review_group_membership(p_group_id uuid, p_user_id uuid, p_decision text)` | `boolean` | authenticated | SECURITY DEFINER | — |

### REVOKE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.revoke_church_financial_role(p_assignment_id uuid, p_reason text)` | `uuid` | authenticated | SECURITY DEFINER | Revokes a financial role through a mandatory reason and audit event. Only the active Church Admin of that approved church may revoke roles. |
| `public.revoke_my_notification_push_device(p_subscription_id uuid)` | `boolean` | authenticated | SECURITY DEFINER | — |

### SAVE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.save_church_giving_settings(p_church_id uuid, p_bank_name text, p_account_name text, p_account_number text, p_branch text, p_momo_name text, p_momo_number text, p_airtel_name text, p_airtel_number text, p_is_published boolean)` | `void` | authenticated | SECURITY DEFINER | — |

### SEARCH

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.search_event_coupons(p_search text)` | `TABLE(id uuid, event_id uuid, profile_id uuid, registered_at timestamp with time zone, amount_paid numeric, coupon_number text, is_free boolean, attendee_name text, attendee_email text, photo_url text, user_id uuid, events jsonb)` | authenticated | SECURITY DEFINER | — |
| `public.search_event_invitable_members(p_event_id uuid, p_search text, p_limit integer)` | `TABLE(id uuid, full_name text, church_name text)` | authenticated | SECURITY DEFINER | Authorized, bounded member search for an event manager; active unblocked church-linked profiles only; profile approval is not required for individual invitations. |

### SET

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.set_church_document_leader(p_user_id uuid, p_assigned boolean)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.set_church_leadership_board_listing(p_church_id uuid, p_profile_id uuid, p_is_published boolean)` | `boolean` | authenticated | SECURITY DEFINER | Allows the Church Admin to publish/unpublish a public leadership card only for an active appointed Pastor/Deacon in that same church. |
| `public.set_church_live_stream(p_church_id uuid, p_live_stream_id text, p_is_live boolean)` | `void` | authenticated | SECURITY DEFINER | Updates a church live stream only when can_manage_church_content authorizes the caller. |
| `public.set_church_request_routes(p_church_id uuid, p_request_type text, p_recipient_profile_ids uuid[])` | `integer` | authenticated | SECURITY DEFINER | — |
| `public.set_global_fellowship_sharing(p_enabled boolean)` | `boolean` | authenticated | SECURITY DEFINER | — |

### SUBMIT

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.submit_church_application(p_name text, p_location text, p_address text, p_logo_url text, p_admin_position text, p_country_code text, p_billing_currency text, p_admin_phone text)` | `TABLE(church_id uuid, join_code text)` | authenticated | SECURITY DEFINER | — |
| `public.submit_counseling_appointment(p_appointment_date date, p_appointment_time time without time zone, p_reason text)` | `jsonb` | authenticated | SECURITY DEFINER | — |

### SUPER

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.super_admin_create_platform_announcement(p_title text, p_content text, p_target_type text, p_target_id uuid, p_starts_at timestamp with time zone, p_expires_at timestamp with time zone, p_pinned boolean)` | `uuid` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_delete_platform_announcement(p_announcement_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_expire_platform_announcement(p_announcement_id uuid, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_extend_church_trial(p_church_id uuid, p_new_expiry timestamp with time zone, p_reason text)` | `TABLE(event_id uuid, church_id uuid, subscription_id uuid, previous_trial_ends_at timestamp with time zone, new_trial_ends_at timestamp with time zone, previous_next_invoice_at timestamp with time zone, new_next_invoice_at timestamp with time zone, reason text, created_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_get_billing_dashboard_summary()` | `TABLE(record_type text, status text, currency text, is_internal_test boolean, record_count bigint, total_amount numeric)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_get_signup_attribution_summary(p_days integer)` | `TABLE(account_type text, referral_source text, signup_count bigint, latest_signup_at timestamp with time zone)` | authenticated | SECURITY DEFINER | Returns aggregate signup counts by account type and referral category. Does not expose user IDs or individual records. |
| `public.super_admin_list_billing_invoices(p_limit integer)` | `TABLE(invoice_id uuid, church_id uuid, church_name text, subscription_id uuid, invoice_number text, currency text, billing_interval text, billing_period_start timestamp with time zone, billing_period_end timestamp with time zone, member_count integer, included_members integer, additional_members integer, subtotal_amount numeric, discount_percentage numeric, discount_amount numeric, total_amount numeric, invoice_status text, issued_at timestamp with time zone, due_at timestamp with time zone, paid_at timestamp with time zone, grace_period_days_snapshot integer, grace_expires_at timestamp with time zone, is_internal_test boolean, created_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_list_billing_payments(p_limit integer)` | `TABLE(payment_id uuid, church_id uuid, church_name text, invoice_id uuid, invoice_number text, provider text, payment_method text, provider_status text, currency text, amount numeric, payment_status text, verified_at timestamp with time zone, created_at timestamp with time zone, updated_at timestamp with time zone, is_internal_test boolean)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_list_churches()` | `TABLE(id uuid, name text, trial_ends_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_list_moderation_audit_log(p_limit integer)` | `TABLE(audit_id uuid, action_type text, actor_user_id uuid, actor_name text, target_user_id uuid, target_name text, violation_id uuid, previous_value text, new_value text, created_at timestamp with time zone)` | authenticated | SECURITY DEFINER | Returns protected moderation action history to allowlisted Super Admins. Direct reads from the private moderation audit table remain denied. |
| `public.super_admin_list_platform_announcement_audit(p_limit integer)` | `TABLE(audit_id bigint, announcement_id uuid, announcement_title text, action text, reason text, actor_name text, created_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_list_platform_announcements(p_limit integer)` | `TABLE(announcement_id uuid, title text, content text, target_type text, target_id uuid, target_church_name text, starts_at timestamp with time zone, expires_at timestamp with time zone, pinned boolean, created_at timestamp with time zone, sender_id uuid)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_list_role_audit_log(p_limit integer)` | `TABLE(audit_id bigint, actor_id uuid, actor_name text, target_profile_id uuid, target_name text, church_id uuid, church_name text, old_role text, new_role text, action text, changed_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_list_subscription_dashboard(p_limit integer)` | `TABLE(subscription_id uuid, church_id uuid, church_name text, plan_name text, currency text, base_fee numeric, included_members integer, additional_member_fee numeric, billing_interval text, subscription_status text, trial_starts_at timestamp with time zone, trial_ends_at timestamp with time zone, current_period_start timestamp with time zone, current_period_end timestamp with time zone, next_invoice_at timestamp with time zone, grace_period_days integer, is_internal_test boolean, created_at timestamp with time zone, updated_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_list_trial_extensions(p_limit integer)` | `TABLE(event_id uuid, church_id uuid, church_name text, subscription_id uuid, reason text, actor_user_id uuid, actor_name text, previous_trial_ends_at timestamp with time zone, new_trial_ends_at timestamp with time zone, previous_next_invoice_at timestamp with time zone, new_next_invoice_at timestamp with time zone, created_at timestamp with time zone)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_list_violation_reports()` | `TABLE(id uuid, event_id uuid, reporter_id uuid, reported_user_id uuid, reason text, details text, status text, created_at timestamp with time zone, proof_url text, offender_name text, offender_email text, offender_is_blocked boolean, reporter_name text, reporter_email text)` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_set_profile_blocked(p_target_user_id uuid, p_is_blocked boolean)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_update_platform_announcement(p_announcement_id uuid, p_title text, p_content text, p_target_type text, p_target_id uuid, p_starts_at timestamp with time zone, p_expires_at timestamp with time zone, p_pinned boolean, p_reason text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_update_user_role(target_user_id uuid, new_role text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.super_admin_update_violation_status(p_violation_id uuid, p_new_status text)` | `void` | authenticated | SECURITY DEFINER | — |

### UPDATE

| Function signature | Returns | Execute role(s) | Security | Database comment |
|---|---|---|---|---|
| `public.update_church_accounting_settings(p_church_id uuid, p_functional_currency text, p_timezone_name text)` | `boolean` | authenticated | SECURITY DEFINER | Updates the timezone for an initialized church. Functional currency is fixed at initialization; changing it requires a separately reviewed currency-transition and ledger-translation process. Fiscal-year start month is immutable after setup. |
| `public.update_church_branding(p_church_id uuid, p_logo_url text)` | `boolean` | authenticated | SECURITY DEFINER | Updates only the church logo after checking the caller can manage that church. |
| `public.update_church_prayer_request_status(p_request_id uuid, p_new_status text)` | `void` | authenticated | SECURITY DEFINER | — |
| `public.update_church_profile(p_church_id uuid, p_name text, p_location text)` | `boolean` | authenticated | SECURITY DEFINER | Updates only a church name and location after verifying church-management authorization. |
| `public.update_counseling_appointment_status(p_appointment_id uuid, p_new_status text)` | `jsonb` | authenticated | SECURITY DEFINER | — |
| `public.update_my_chat_identity(p_display_name text, p_avatar_path text)` | `jsonb` | authenticated | SECURITY DEFINER | — |
| `public.update_my_church_logo(p_logo_url text)` | `boolean` | authenticated | SECURITY DEFINER | Updates the authenticated Church Admin church logo. The matching public profile identity is synchronized automatically. |
| `public.update_my_leadership_request_status(p_assignment_id uuid, p_new_status text)` | `void` | authenticated | SECURITY DEFINER | Allows an active Pastor/Deacon to mark only an open assignment contacted or closed; every transition is archived by a database trigger. |
| `public.update_my_notification_preferences(p_email_mode text, p_push_enabled boolean, p_timezone_name text)` | `TABLE(email_mode text, push_enabled boolean, timezone_name text)` | authenticated | SECURITY DEFINER | Saves the signed-in account optional email/push preferences and digest time zone. External dispatch remains opt-in and is not enabled by this function. |
| `public.update_my_profile(p_full_name text, p_home_cell text, p_favorite_scripture text, p_bio text)` | `boolean` | authenticated | SECURITY DEFINER | Updates only the authenticated active member profile fields. Role, church, email, avatar, and church-owned identity remain protected. |

## 3. Private helper functions

Private-schema functions are internal helpers, not public-schema Data API RPC endpoints. Do not expose them by changing schema exposure or grants without a security review.

| Function signature | Returns | Security |
|---|---|---|
| `private.attendance_profile_in_session(p_session_id uuid, p_profile_id uuid)` | `boolean` | SECURITY DEFINER |
| `private.can_access_chat_voice_direct_message(p_sender_id uuid, p_receiver_id uuid, p_department text)` | `boolean` | SECURITY DEFINER |
| `private.can_church_admin_manage_counseling(p_member_user_id uuid)` | `boolean` | SECURITY DEFINER |
| `private.can_manage_attendance(p_church_id uuid, p_group_id uuid, p_session_type text)` | `boolean` | SECURITY DEFINER |
| `private.can_manage_group_membership(p_group_id uuid)` | `boolean` | SECURITY DEFINER |
| `private.capture_signup_attribution()` | `trigger` | SECURITY DEFINER |
| `private.church_has_subscription_entitlement(p_church_id uuid, p_as_of timestamp with time zone)` | `boolean` | SECURITY DEFINER |
| `private.enforce_two_active_auth_sessions()` | `trigger` | SECURITY DEFINER |
| `private.enqueue_notification_deliveries()` | `trigger` | SECURITY DEFINER |
| `private.generate_attendance_sessions(p_schedule_id uuid, p_days_forward integer)` | `integer` | SECURITY DEFINER |
| `private.singles_consent_document_is_approved(p_consent_type text, p_document_version text, p_document_sha256 text)` | `boolean` | SECURITY DEFINER |
| `private.singles_disable_discovery_on_account_ineligible()` | `trigger` | SECURITY DEFINER |
| `private.singles_disable_discovery_on_consent_withdrawal()` | `trigger` | SECURITY DEFINER |
| `private.singles_disable_discovery_on_profile_inactive()` | `trigger` | SECURITY DEFINER |
| `private.singles_enforce_report_rate_limit()` | `trigger` | SECURITY DEFINER |
| `private.singles_guard_consent_approval_event_immutable()` | `trigger` | invoker |
| `private.singles_has_live_discovery_consent(p_user_id uuid)` | `boolean` | SECURITY DEFINER |
| `private.singles_is_discovery_eligible(p_user_id uuid)` | `boolean` | SECURITY DEFINER |
| `private.singles_mutual_preferences_allow(p_viewer_id uuid, p_target_id uuid)` | `boolean` | SECURITY DEFINER |
| `private.singles_pair_is_discoverable(p_viewer_id uuid, p_target_id uuid)` | `boolean` | SECURITY DEFINER |
| `private.snapshot_invoice_grace_period()` | `trigger` | SECURITY DEFINER |
| `private.validate_group_assignments()` | `trigger` | SECURITY DEFINER |
| `private.validate_message_reply_scope()` | `trigger` | SECURITY DEFINER |

## 4. Trigger-returning functions

Trigger routines are executed by database triggers, not directly by browser RPC calls.

| Function | Schema | Security |
|---|---|---|
| `capture_signup_attribution` | `private` | SECURITY DEFINER |
| `enforce_two_active_auth_sessions` | `private` | SECURITY DEFINER |
| `enqueue_notification_deliveries` | `private` | SECURITY DEFINER |
| `singles_disable_discovery_on_account_ineligible` | `private` | SECURITY DEFINER |
| `singles_disable_discovery_on_consent_withdrawal` | `private` | SECURITY DEFINER |
| `singles_disable_discovery_on_profile_inactive` | `private` | SECURITY DEFINER |
| `singles_enforce_report_rate_limit` | `private` | SECURITY DEFINER |
| `singles_guard_consent_approval_event_immutable` | `private` | invoker |
| `snapshot_invoice_grace_period` | `private` | SECURITY DEFINER |
| `validate_group_assignments` | `private` | SECURITY DEFINER |
| `validate_message_reply_scope` | `private` | SECURITY DEFINER |
| `accounting_budget_guard_period_calendar_change` | `public` | invoker |
| `accounting_budget_guard_settings_change` | `public` | invoker |
| `accounting_budget_set_updated_at` | `public` | invoker |
| `accounting_capture_pesapal_status_timestamps` | `public` | invoker |
| `accounting_event_ticket_receipt_posted_trigger` | `public` | SECURITY DEFINER |
| `accounting_event_ticket_snapshot_currency_precision_guard` | `public` | SECURITY DEFINER |
| `accounting_guard_account_currency` | `public` | SECURITY DEFINER |
| `accounting_guard_budget_review_separation` | `public` | SECURITY DEFINER |
| `accounting_guard_currency_disable_account_dependency` | `public` | SECURITY DEFINER |
| `accounting_guard_enabled_currency_settings` | `public` | SECURITY DEFINER |
| `accounting_guard_exchange_rate_mutation` | `public` | SECURITY DEFINER |
| `accounting_guard_functional_currency_settings` | `public` | invoker |
| `accounting_guard_fx_account_config` | `public` | SECURITY DEFINER |
| `accounting_guard_fx_position` | `public` | SECURITY DEFINER |
| `accounting_guard_fx_valuation_item_mutation` | `public` | SECURITY DEFINER |
| `accounting_guard_fx_valuation_run_mutation` | `public` | SECURITY DEFINER |
| `accounting_guard_journal_line_functional_compat` | `public` | SECURITY DEFINER |
| `accounting_guard_journal_line_mutation` | `public` | invoker |
| `accounting_prevent_audit_mutation` | `public` | invoker |
| `accounting_prevent_ledger_truncate` | `public` | invoker |
| `accounting_prevent_posted_journal_mutation` | `public` | invoker |
| `accounting_prevent_source_event_delete` | `public` | invoker |
| `accounting_revoke_financial_roles_on_eligibility_change` | `public` | SECURITY DEFINER |
| `accounting_seed_initial_functional_currency` | `public` | SECURITY DEFINER |
| `accounting_set_updated_at` | `public` | invoker |
| `accounting_source_event_currency_precision_guard` | `public` | SECURITY DEFINER |
| `accounting_sync_fx_valuation_journal_status` | `public` | SECURITY DEFINER |
| `accounting_validate_journal_line_native_precision` | `public` | SECURITY DEFINER |
| `audit_church_request_assignment_change` | `public` | SECURITY DEFINER |
| `audit_church_request_source_status_change` | `public` | SECURITY DEFINER |
| `capture_church_application_status_history` | `public` | SECURITY DEFINER |
| `check_event_active_before_registration` | `public` | SECURITY DEFINER |
| `create_group_message_notification` | `public` | SECURITY DEFINER |
| `create_notification_trigger` | `public` | SECURITY DEFINER |
| `enforce_admin_only_event_coupons` | `public` | SECURITY DEFINER |
| `enforce_church_application_submission_rules` | `public` | SECURITY DEFINER |
| `enforce_church_owned_profile_identity` | `public` | SECURITY DEFINER |
| `event_ticket_guard_registration_delete` | `public` | SECURITY DEFINER |
| `guard_event_ticket_order` | `public` | SECURITY DEFINER |
| `handle_new_user` | `public` | SECURITY DEFINER |
| `notify_church_request_assignment` | `public` | SECURITY DEFINER |
| `prevent_admin_role_change` | `public` | SECURITY DEFINER |
| `route_conversion_request_to_leaders` | `public` | SECURITY DEFINER |
| `route_counseling_appointment_to_pastor` | `public` | SECURITY DEFINER |
| `route_prayer_request_to_leaders` | `public` | SECURITY DEFINER |
| `set_counseling_appointment_church_scope` | `public` | SECURITY DEFINER |
| `singles_guard_consent_document_hash` | `public` | SECURITY DEFINER |
| `singles_guard_consent_document_mutation` | `public` | SECURITY DEFINER |
| `singles_guard_photo_moderation_audit` | `public` | SECURITY DEFINER |
| `singles_guard_profile_photo_insert` | `public` | SECURITY DEFINER |
| `singles_guard_profile_write` | `public` | SECURITY DEFINER |
| `singles_guard_report_moderation_audit` | `public` | SECURITY DEFINER |
| `singles_touch_updated_at` | `public` | SECURITY DEFINER |
| `sync_church_admin_public_identity` | `public` | SECURITY DEFINER |
| `sync_church_leadership_profile_eligibility` | `public` | SECURITY DEFINER |
| `sync_church_owned_profile_identity` | `public` | SECURITY DEFINER |
| `update_updated_at_column` | `public` | invoker |

## 5. Operational guidance

- Treat auth.uid()-dependent routines as user-context operations. A server route must pass the verified user's JWT when the business operation expects caller identity.
- Service-role database clients bypass normal RLS and must not be substituted for a user-context client when caller identity or church permission is needed.
- Review EXECUTE grants separately from table privileges. A table with no direct client grant can still be safely accessed through a narrow RPC, but the RPC must enforce the correct owner/church/role.
- Do not call financial posting, reversal, approval, moderation, church approval or payment-fulfilment functions manually from an ad-hoc console.
- Signatures are a snapshot. If overloads exist, argument lists distinguish them.
