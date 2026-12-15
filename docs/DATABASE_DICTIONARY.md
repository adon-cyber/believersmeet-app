# BelieversMeet — Live Staging Database Dictionary

**Introspection date:** 15 December 2026  
**Target:** BelieversMeet-Staging (namosoubpvwbspuczzqj), PostgreSQL 17, region eu-west-1.  
**Method:** read-only PostgreSQL catalogue queries. No application records, user rows, donor details, payment values or secrets are reproduced.

## 1. Snapshot summary

| Measure | Live Staging observation |
|---|---:|
| Physical tables in public/private | **142** |
| public tables | **119** |
| private tables | **23** |
| Tables with RLS enabled | **142 / 142** |
| Tables with FORCE ROW LEVEL SECURITY | **37** |
| RLS-enabled tables with no explicit policy | **52** |
| public views/materialized views found | **3** |
| SQL functions in public/private | **398** |

This is the live Staging database at the time of inspection. It is not identical to the SQL files tracked in the 12 December Git Staging source snapshot. Some current objects—especially private attendance, notification-delivery and checkout-idempotency structures—must be reconciled to their exact migration/source history before anyone generates or replays migrations.

## 2. How to read each table entry

- NULL means the column permits null; NOT NULL means it is required at the database layer.
- Default is the PostgreSQL default expression, not an application default.
- PK, FK, UQ, CHECK and EXCLUDE are primary-key, foreign-key, unique, check and exclusion constraints.
- RLS is the table-level row-security switch. Policy names and roles are listed; this dictionary does not replace reviewing each policy predicate and the grants of the functions/views that access the table.
- Table and column comments are quoted from PostgreSQL metadata. Where there is no meaningful comment, this dictionary says so rather than inventing a business definition.
- No live row data, member identity, financial amounts or secrets are included.

## 3. Security observations requiring careful interpretation

All 142 catalogued public/private tables had RLS enabled in this snapshot; 37 also use FORCE ROW LEVEL SECURITY. 52 RLS-enabled tables had no explicit policy: 29 in public and 23 in private.

The read-only privilege check found no direct anon or authenticated table-level SELECT/INSERT/UPDATE/DELETE grant on those no-policy tables. This does not prove every access route is safe: service-role clients, SECURITY DEFINER RPCs, views, Storage policies, triggers and grants must be inspected together. It also does not mean no-policy tables should automatically receive broad policies. Many are intentionally reached only through narrow server/database operations.

The complete list of public tables with RLS but no explicit policy in this snapshot:
- public.accounting_currency_catalog_imports
- public.accounting_fx_account_fund_positions
- public.business_proposals
- public.chat_messages
- public.church_invoices
- public.church_join_requests
- public.church_payments
- public.church_profiles
- public.church_request_action_history
- public.church_subscriptions
- public.donations
- public.event_attendees
- public.event_invitations
- public.event_rsvps
- public.giving_settings
- public.join_church_requests
- public.join_requests
- public.likes
- public.ministry_requests
- public.music_tracks
- public.post_reactions
- public.prayer_supports
- public.prayers
- public.public_church_requests
- public.role_audit_log
- public.subscription_events
- public.subscription_price_catalog
- public.testimonies
- public.testimony_replies

## 4. Table-by-table dictionary

### Accounting, budgeting and finance permissions

#### `public.accounting_accounts`

Church-specific chart of accounts using asset, liability, net_assets, income and expense account types. Secure RPCs must prevent hierarchy cycles and direct posting to non-postable parent accounts.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `account_code` | `text` | NOT NULL | — | — |
| `account_name` | `text` | NOT NULL | — | — |
| `account_type` | `text` | NOT NULL | — | — |
| `normal_balance` | `text` | NOT NULL | — | — |
| `parent_account_id` | `uuid` | NULL | — | — |
| `description` | `text` | NULL | — | — |
| `allow_direct_posting` | `boolean` | NOT NULL | `true` | — |
| `is_system_account` | `boolean` | NOT NULL | `false` | — |
| `is_active` | `boolean` | NOT NULL | `true` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `currency_code` | `text` | NOT NULL | — | Native denomination of this ledger account. Foreign denomination is allowed only for explicitly configured monetary cash, bank or mobile-money assets. |
| `is_monetary_account` | `boolean` | NOT NULL | `false` | Explicit Phase 1 monetary-asset classification; it is not inferred from an account code prefix. |
| `monetary_account_kind` | `text` | NULL | — | Controlled cash, bank or mobile_money classification for a monetary asset account. |

**Constraints**

- CHECK `accounting_accounts_code_chk`: `CHECK (length(btrim(account_code)) > 0)`
- CHECK `accounting_accounts_monetary_asset_chk`: `CHECK (NOT is_monetary_account OR account_type = 'asset'::text AND normal_balance = 'debit'::text AND allow_direct_posting IS TRUE)`
- CHECK `accounting_accounts_monetary_kind_chk`: `CHECK (is_monetary_account IS TRUE AND monetary_account_kind IS NOT NULL AND (monetary_account_kind = ANY (ARRAY['cash'::text, 'bank'::text, 'mobile_money'::text])) OR is_monetary_account IS FALSE AND monetary_account_kind IS NULL)`
- CHECK `accounting_accounts_name_chk`: `CHECK (length(btrim(account_name)) > 0)`
- CHECK `accounting_accounts_no_self_parent_chk`: `CHECK (parent_account_id IS NULL OR parent_account_id <> id)`
- CHECK `accounting_accounts_normal_balance_chk`: `CHECK (normal_balance = ANY (ARRAY['debit'::text, 'credit'::text]))`
- CHECK `accounting_accounts_type_chk`: `CHECK (account_type = ANY (ARRAY['asset'::text, 'liability'::text, 'net_assets'::text, 'income'::text, 'expense'::text]))`
- FK `accounting_accounts_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_accounts_currency_enabled_fk`: `FOREIGN KEY (church_id, currency_code) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT`
- FK `accounting_accounts_parent_fk`: `FOREIGN KEY (church_id, parent_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- PK `accounting_accounts_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_accounts_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_accounts_currency_id_uq`: `UNIQUE (church_id, id, currency_code)`

**RLS policies**

- `accounting_accounts_financial_read` — SELECT; roles: authenticated

#### `public.accounting_audit_log`

Append-only church-scoped audit trail for accounting configuration, ledger activity, and budgeting actions. Reads require accounting.audit.read; writes are performed only through secure RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `actor_user_id` | `uuid` | NULL | — | Historical Auth user UUID retained without a foreign key so append-only audit rows are not mutated by user deletion. |
| `action` | `text` | NOT NULL | — | — |
| `entity_type` | `text` | NOT NULL | — | — |
| `entity_id` | `uuid` | NULL | — | — |
| `description` | `text` | NOT NULL | — | — |
| `metadata` | `jsonb` | NOT NULL | `'{}'::jsonb` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_audit_log_action_chk`: `CHECK (action = ANY (ARRAY['initialized'::text, 'settings_updated'::text, 'department_created'::text, 'fund_created'::text, 'account_created'::text, 'fiscal_year_created'::text, 'journal_created'::text, 'journal_updated'::text, 'journal_submitted'::text, 'journal_approved'::text, 'journal_posted'::text, 'journal_reversal_requested'::text, 'journal_reversal_posted'::text, 'journal_voided'::text, 'giving_mapping_updated'::text, 'journal_approval_threshold_updated'::text, 'payment_event_recorded'::text, 'payment_event_review_required'::text, 'payment_event_no_journal_to_reverse'::text, 'journal_returned_to_draft'::text, 'budget_created'::text, 'budget_revision_created'::text, 'budget_line_created'::text, 'budget_line_updated'::text, 'budget_line_deleted'::text, 'budget_allocation_updated'::text, 'budget_submitted'::text, 'budget_returned'::text, 'budget_rejected'::text, 'budget_approved'::text, 'budget_superseded'::text, 'budget_cancelled'::text, 'currency_enabled'::text, 'currency_disabled'::text, 'reporting_currency_updated'::text, 'exchange_rate_created'::text, 'exchange_rate_updated'::text, 'exchange_rate_approved'::text, 'exchange_rate_corrected'::text, 'monetary_account_configured'::text, 'fx_account_mapping_updated'::text, 'reconciliation_account_created'::text, 'reconciliation_account_updated'::text, 'reconciliation_account_deactivated'::text, 'reconciliation_statement_imported'::text, 'reconciliation_statement_voided'::text, 'reconciliation_created'::text, 'reconciliation_match_created'::text, 'reconciliation_match_removed'::text, 'reconciliation_submitted'::text, 'reconciliation_approved'::text, 'reconciliation_returned'::text, 'reconciliation_completed'::text, 'reconciliation_cancelled'::text, 'fx_valuation_prepared'::text, 'fx_valuation_calculated'::text, 'fx_valuation_submitted'::text, 'fx_valuation_approved'::text, 'fx_valuation_journal_created'::text, 'fx_valuation_posted'::text, 'fx_valuation_no_adjustment'::text, 'fx_valuation_cancelled'::text, 'fx_valuation_reversed'::text, 'fx_valuation_superseded'::text, 'accounting_period_closed'::text, 'accounting_period_reopened'::text, 'fund_net_asset_mapping_updated'::text, 'fiscal_year_close_prepared'::text, 'fiscal_year_closed'::text, 'native_multicurrency_journals_enabled'::text, 'native_multicurrency_journals_disabled'::text]))`
- CHECK `accounting_audit_log_description_chk`: `CHECK (length(btrim(description)) > 0)`
- CHECK `accounting_audit_log_entity_chk`: `CHECK (entity_type = ANY (ARRAY['church_setup'::text, 'accounting_settings'::text, 'department'::text, 'fund'::text, 'accounting_period'::text, 'account'::text, 'journal'::text, 'giving_category_mapping'::text, 'source_event'::text, 'budget'::text, 'budget_line'::text, 'budget_allocation'::text, 'church_currency'::text, 'exchange_rate'::text, 'fx_account_config'::text, 'reconciliation_account'::text, 'reconciliation_statement'::text, 'reconciliation_statement_line'::text, 'reconciliation'::text, 'reconciliation_match'::text, 'fx_valuation_run'::text, 'fx_valuation_item'::text, 'fund_net_asset_mapping'::text, 'fiscal_year_close'::text]))`
- CHECK `accounting_audit_log_metadata_chk`: `CHECK (jsonb_typeof(metadata) = 'object'::text)`
- FK `accounting_audit_log_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- PK `accounting_audit_log_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `accounting_audit_log_financial_read` — SELECT; roles: authenticated

#### `public.accounting_budget_allocations`

Monthly budget amounts tied to existing same-church monthly accounting periods. Annual line totals are calculated from monthly allocations.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `budget_id` | `uuid` | NOT NULL | — | — |
| `budget_line_id` | `uuid` | NOT NULL | — | — |
| `accounting_period_id` | `uuid` | NOT NULL | — | — |
| `budgeted_amount` | `numeric(20,4)` | NOT NULL | `0` | Nonnegative monthly amount in the parent budget functional currency. UGX integer precision and USD two-decimal precision are validated by secure RPCs. |
| `created_by` | `uuid` | NULL | — | — |
| `updated_by` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_budget_allocations_amount_chk`: `CHECK (budgeted_amount >= 0::numeric)`
- CHECK `accounting_budget_allocations_finite_amount_chk`: `CHECK (budgeted_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))`
- FK `accounting_budget_allocations_created_by_fk`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `accounting_budget_allocations_line_fk`: `FOREIGN KEY (church_id, budget_id, budget_line_id) REFERENCES accounting_budget_lines(church_id, budget_id, id) ON DELETE RESTRICT`
- FK `accounting_budget_allocations_period_fk`: `FOREIGN KEY (church_id, accounting_period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT`
- FK `accounting_budget_allocations_updated_by_fk`: `FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `accounting_budget_allocations_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_budget_allocations_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_budget_allocations_line_period_uk`: `UNIQUE (church_id, budget_line_id, accounting_period_id)`

**RLS policies**

- `accounting_budget_allocations_financial_read` — SELECT; roles: authenticated

#### `public.accounting_budget_approvals`

Append-only workflow decision history for budget submission, return, rejection, approval, supersession, and cancellation. Visible to users with accounting.budgets.read.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `budget_id` | `uuid` | NOT NULL | — | — |
| `actor_user_id` | `uuid` | NULL | — | — |
| `action` | `text` | NOT NULL | — | — |
| `from_status` | `text` | NULL | — | — |
| `to_status` | `text` | NOT NULL | — | — |
| `reason` | `text` | NULL | — | — |
| `metadata` | `jsonb` | NOT NULL | `'{}'::jsonb` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_budget_approvals_action_chk`: `CHECK (action = ANY (ARRAY['submitted'::text, 'returned'::text, 'rejected'::text, 'approved'::text, 'superseded'::text, 'cancelled'::text]))`
- CHECK `accounting_budget_approvals_from_status_chk`: `CHECK (from_status IS NULL OR (from_status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'rejected'::text, 'approved'::text, 'superseded'::text, 'cancelled'::text])))`
- CHECK `accounting_budget_approvals_metadata_chk`: `CHECK (jsonb_typeof(metadata) = 'object'::text)`
- CHECK `accounting_budget_approvals_reason_chk`: `CHECK (reason IS NULL OR length(btrim(reason)) >= 1 AND length(btrim(reason)) <= 500)`
- CHECK `accounting_budget_approvals_reason_required_chk`: `CHECK ((action <> ALL (ARRAY['returned'::text, 'rejected'::text, 'cancelled'::text])) OR length(btrim(COALESCE(reason, ''::text))) >= 10 AND length(btrim(COALESCE(reason, ''::text))) <= 500)`
- CHECK `accounting_budget_approvals_to_status_chk`: `CHECK (to_status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'rejected'::text, 'approved'::text, 'superseded'::text, 'cancelled'::text]))`
- FK `accounting_budget_approvals_budget_fk`: `FOREIGN KEY (church_id, budget_id) REFERENCES accounting_budgets(church_id, id) ON DELETE RESTRICT`
- PK `accounting_budget_approvals_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_budget_approvals_church_id_id_uk`: `UNIQUE (church_id, id)`

**RLS policies**

- `accounting_budget_approvals_financial_read` — SELECT; roles: authenticated

#### `public.accounting_budget_lines`

Budget lines tied to same-church income or expense accounts, funds, and optional departments. Account type, activity, and direct-posting eligibility are validated by secure RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `budget_id` | `uuid` | NOT NULL | — | — |
| `line_number` | `integer` | NOT NULL | — | — |
| `account_id` | `uuid` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `department_id` | `uuid` | NULL | — | — |
| `line_description` | `text` | NOT NULL | — | — |
| `created_by` | `uuid` | NULL | — | — |
| `updated_by` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_budget_lines_department_sentinel_chk`: `CHECK (department_id IS NULL OR department_id <> '00000000-0000-0000-0000-000000000000'::uuid)`
- CHECK `accounting_budget_lines_description_chk`: `CHECK (length(btrim(line_description)) >= 1 AND length(btrim(line_description)) <= 300)`
- CHECK `accounting_budget_lines_number_chk`: `CHECK (line_number > 0)`
- FK `accounting_budget_lines_account_fk`: `FOREIGN KEY (church_id, account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_budget_lines_budget_fk`: `FOREIGN KEY (church_id, budget_id) REFERENCES accounting_budgets(church_id, id) ON DELETE RESTRICT`
- FK `accounting_budget_lines_created_by_fk`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `accounting_budget_lines_department_fk`: `FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT`
- FK `accounting_budget_lines_fund_fk`: `FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT`
- FK `accounting_budget_lines_updated_by_fk`: `FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `accounting_budget_lines_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_budget_lines_church_budget_id_uk`: `UNIQUE (church_id, budget_id, id)`
- UQ `accounting_budget_lines_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_budget_lines_number_uk`: `UNIQUE (church_id, budget_id, line_number)`

**RLS policies**

- `accounting_budget_lines_financial_read` — SELECT; roles: authenticated

#### `public.accounting_budgets`

Church-scoped annual operating budgets. Each version is retained; one approved version is current for a church/fiscal year. Fiscal dates and functional currency are snapshots validated by secure RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `budget_code` | `text` | NOT NULL | — | — |
| `budget_name` | `text` | NOT NULL | — | — |
| `fiscal_year_start` | `date` | NOT NULL | — | — |
| `fiscal_year_end` | `date` | NOT NULL | — | — |
| `functional_currency` | `text` | NOT NULL | — | — |
| `revision_number` | `integer` | NOT NULL | `1` | — |
| `parent_budget_id` | `uuid` | NULL | — | Previous version in the same church and fiscal year. New versions are created through a secure revision RPC; previous approved versions are retained as superseded. |
| `status` | `text` | NOT NULL | `'draft'::text` | — |
| `created_by` | `uuid` | NULL | — | — |
| `submitted_by` | `uuid` | NULL | — | — |
| `approved_by` | `uuid` | NULL | — | — |
| `submitted_at` | `timestamp with time zone` | NULL | — | — |
| `approved_at` | `timestamp with time zone` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_budgets_approved_state_chk`: `CHECK ((status <> ALL (ARRAY['approved'::text, 'superseded'::text])) OR approved_at IS NOT NULL)`
- CHECK `accounting_budgets_code_chk`: `CHECK (length(btrim(budget_code)) >= 1 AND length(btrim(budget_code)) <= 64)`
- CHECK `accounting_budgets_currency_chk`: `CHECK (functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text]))`
- CHECK `accounting_budgets_fiscal_dates_chk`: `CHECK (date_part('day'::text, fiscal_year_start)::integer = 1 AND fiscal_year_end = ((fiscal_year_start + '1 year'::interval)::date - 1))`
- CHECK `accounting_budgets_name_chk`: `CHECK (length(btrim(budget_name)) >= 1 AND length(btrim(budget_name)) <= 150)`
- CHECK `accounting_budgets_no_self_parent_chk`: `CHECK (parent_budget_id IS NULL OR parent_budget_id <> id)`
- CHECK `accounting_budgets_parent_revision_chk`: `CHECK (revision_number = 1 AND parent_budget_id IS NULL OR revision_number > 1 AND parent_budget_id IS NOT NULL)`
- CHECK `accounting_budgets_revision_number_chk`: `CHECK (revision_number >= 1)`
- CHECK `accounting_budgets_status_chk`: `CHECK (status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'rejected'::text, 'approved'::text, 'superseded'::text, 'cancelled'::text]))`
- CHECK `accounting_budgets_submitted_state_chk`: `CHECK ((status <> ALL (ARRAY['submitted'::text, 'returned'::text, 'rejected'::text, 'approved'::text, 'superseded'::text])) OR submitted_at IS NOT NULL)`
- FK `accounting_budgets_approved_by_fk`: `FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `accounting_budgets_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_budgets_created_by_fk`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `accounting_budgets_parent_fk`: `FOREIGN KEY (church_id, fiscal_year_start, parent_budget_id) REFERENCES accounting_budgets(church_id, fiscal_year_start, id) ON DELETE RESTRICT`
- FK `accounting_budgets_submitted_by_fk`: `FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `accounting_budgets_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_budgets_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_budgets_church_year_id_uk`: `UNIQUE (church_id, fiscal_year_start, id)`
- UQ `accounting_budgets_code_uk`: `UNIQUE (church_id, budget_code)`
- UQ `accounting_budgets_revision_uk`: `UNIQUE (church_id, fiscal_year_start, revision_number)`

**RLS policies**

- `accounting_budgets_financial_read` — SELECT; roles: authenticated

#### `public.accounting_church_currencies`

Church-enabled subset of the global ISO currency catalogue. Functional currency is auto-enabled during accounting initialization; client writes are RPC-only.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `church_id` | `uuid` | NOT NULL | — | — |
| `currency_code` | `text` | NOT NULL | — | — |
| `is_enabled` | `boolean` | NOT NULL | `true` | — |
| `enabled_by` | `uuid` | NULL | — | — |
| `enabled_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `disabled_by` | `uuid` | NULL | — | — |
| `disabled_at` | `timestamp with time zone` | NULL | — | — |
| `disabled_reason` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_church_currencies_state_chk`: `CHECK (is_enabled IS TRUE AND disabled_by IS NULL AND disabled_at IS NULL AND disabled_reason IS NULL OR is_enabled IS FALSE AND disabled_at IS NOT NULL AND length(btrim(COALESCE(disabled_reason, ''::text))) >= 10 AND length(btrim(COALESCE(disabled_reason, ''::text))) <= 500)`
- FK `accounting_church_currencies_catalog_fk`: `FOREIGN KEY (currency_code) REFERENCES accounting_currency_catalog(currency_code) ON DELETE RESTRICT`
- FK `accounting_church_currencies_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_church_currencies_disabled_by_fk`: `FOREIGN KEY (disabled_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `accounting_church_currencies_enabled_by_fk`: `FOREIGN KEY (enabled_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `accounting_church_currencies_pk`: `PRIMARY KEY (church_id, currency_code)`

**RLS policies**

- `accounting_church_currencies_financial_read` — SELECT; roles: authenticated

#### `public.accounting_currency_catalog`

ISO 4217 reference catalogue. ISO classification and BelieversMeet platform support are stored separately; numeric codes retain leading zeroes.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `currency_code` | `text` | NOT NULL | — | — |
| `iso_numeric_code` | `text` | NOT NULL | — | — |
| `currency_name` | `text` | NOT NULL | — | — |
| `minor_unit_exponent` | `smallint` | NULL | — | ISO minor-unit exponent. NULL represents the source value N.A.; it is not zero. |
| `iso_item_type` | `text` | NOT NULL | — | — |
| `is_fund` | `boolean` | NOT NULL | `false` | — |
| `is_current` | `boolean` | NOT NULL | `true` | — |
| `valid_from` | `date` | NULL | — | — |
| `valid_to` | `date` | NULL | — | — |
| `is_platform_supported` | `boolean` | NOT NULL | `false` | BelieversMeet product policy. TRUE only for currently supported ordinary currency rows; does not imply any payment-provider capability. |
| `source_list` | `text` | NOT NULL | — | — |
| `source_published_on` | `date` | NOT NULL | — | — |
| `source_snapshot_sha256` | `text` | NOT NULL | — | — |
| `source_import_id` | `uuid` | NOT NULL | — | — |
| `imported_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_currency_catalog_code_chk`: `CHECK (currency_code ~ '^[A-Z]{3}$'::text)`
- CHECK `accounting_currency_catalog_fund_chk`: `CHECK (is_fund = (iso_item_type = 'fund'::text))`
- CHECK `accounting_currency_catalog_list_chk`: `CHECK (source_list = ANY (ARRAY['list_one'::text, 'list_three'::text]))`
- CHECK `accounting_currency_catalog_minor_chk`: `CHECK (minor_unit_exponent IS NULL OR minor_unit_exponent >= 0 AND minor_unit_exponent <= 9)`
- CHECK `accounting_currency_catalog_name_chk`: `CHECK (length(btrim(currency_name)) >= 1 AND length(btrim(currency_name)) <= 120)`
- CHECK `accounting_currency_catalog_numeric_chk`: `CHECK (iso_numeric_code ~ '^[0-9]{3}$'::text)`
- CHECK `accounting_currency_catalog_source_hash_chk`: `CHECK (source_snapshot_sha256 ~ '^[0-9a-f]{64}$'::text)`
- CHECK `accounting_currency_catalog_supported_chk`: `CHECK (NOT is_platform_supported OR is_current IS TRUE AND iso_item_type = 'currency'::text AND is_fund IS FALSE AND minor_unit_exponent IS NOT NULL AND minor_unit_exponent >= 0 AND minor_unit_exponent <= 4)`
- CHECK `accounting_currency_catalog_type_chk`: `CHECK (iso_item_type = ANY (ARRAY['currency'::text, 'fund'::text, 'precious_metal'::text, 'bond_market_unit'::text, 'special_drawing_right'::text, 'special_purpose_unit'::text, 'testing'::text, 'no_currency'::text]))`
- CHECK `accounting_currency_catalog_validity_chk`: `CHECK (valid_from IS NULL OR valid_to IS NULL OR valid_to >= valid_from)`
- FK `accounting_currency_catalog_import_fk`: `FOREIGN KEY (source_import_id) REFERENCES accounting_currency_catalog_imports(id) ON DELETE RESTRICT`
- PK `accounting_currency_catalog_pkey`: `PRIMARY KEY (currency_code)`
- UQ `accounting_currency_catalog_numeric_uq`: `UNIQUE (iso_numeric_code)`

**RLS policies**

- `accounting_currency_catalog_supported_read` — SELECT; roles: authenticated

#### `public.accounting_currency_catalog_imports`

Immutable provenance for imported SIX List One/List Three source snapshots.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `source_authority` | `text` | NOT NULL | — | — |
| `source_url` | `text` | NOT NULL | — | — |
| `source_list` | `text` | NOT NULL | — | — |
| `source_published_on` | `date` | NOT NULL | — | — |
| `retrieved_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `source_sha256` | `text` | NOT NULL | — | — |
| `source_row_count` | `integer` | NOT NULL | — | — |
| `current_code_count` | `integer` | NOT NULL | — | — |
| `platform_supported_count` | `integer` | NOT NULL | — | — |
| `excluded_code_count` | `integer` | NOT NULL | — | — |
| `imported_by` | `uuid` | NULL | — | — |
| `review_status` | `text` | NOT NULL | `'pending'::text` | — |
| `notes` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_currency_catalog_imports_counts_chk`: `CHECK (source_row_count > 0 AND current_code_count >= 0 AND platform_supported_count >= 0 AND excluded_code_count >= 0 AND (platform_supported_count + excluded_code_count) = current_code_count)`
- CHECK `accounting_currency_catalog_imports_hash_chk`: `CHECK (source_sha256 ~ '^[0-9a-f]{64}$'::text)`
- CHECK `accounting_currency_catalog_imports_source_list_chk`: `CHECK (source_list = ANY (ARRAY['list_one'::text, 'list_three'::text]))`
- CHECK `accounting_currency_catalog_imports_status_chk`: `CHECK (review_status = ANY (ARRAY['pending'::text, 'source_verified'::text, 'approved'::text, 'rejected'::text]))`
- FK `accounting_currency_catalog_imports_imported_by_fkey`: `FOREIGN KEY (imported_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- PK `accounting_currency_catalog_imports_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_currency_catalog_imports_source_uq`: `UNIQUE (source_list, source_published_on, source_sha256)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.accounting_currency_display`

Curated locale/display metadata. Symbols are not represented as canonical fields from ISO 4217.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `currency_code` | `text` | NOT NULL | — | — |
| `locale_tag` | `text` | NOT NULL | — | — |
| `display_symbol` | `text` | NOT NULL | — | — |
| `display_name` | `text` | NULL | — | — |
| `metadata_source` | `text` | NOT NULL | — | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_currency_display_locale_chk`: `CHECK (length(btrim(locale_tag)) >= 2 AND length(btrim(locale_tag)) <= 35)`
- CHECK `accounting_currency_display_symbol_chk`: `CHECK (length(btrim(display_symbol)) >= 1 AND length(btrim(display_symbol)) <= 16)`
- FK `accounting_currency_display_currency_fk`: `FOREIGN KEY (currency_code) REFERENCES accounting_currency_catalog(currency_code) ON DELETE RESTRICT`
- PK `accounting_currency_display_pkey`: `PRIMARY KEY (currency_code, locale_tag)`

**RLS policies**

- `accounting_currency_display_read` — SELECT; roles: authenticated

#### `public.accounting_departments`

Church-owned departments and ministry units. Composite parent relationship prevents cross-church links; cycle prevention must be enforced by secure hierarchy-management RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `department_code` | `text` | NULL | — | — |
| `department_name` | `text` | NOT NULL | — | — |
| `description` | `text` | NULL | — | — |
| `parent_department_id` | `uuid` | NULL | — | — |
| `is_active` | `boolean` | NOT NULL | `true` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `accounting_departments_code_chk`: `CHECK (department_code IS NULL OR length(btrim(department_code)) > 0)`
- CHECK `accounting_departments_name_chk`: `CHECK (length(btrim(department_name)) > 0)`
- CHECK `accounting_departments_no_self_parent_chk`: `CHECK (parent_department_id IS NULL OR parent_department_id <> id)`
- FK `accounting_departments_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_departments_parent_fk`: `FOREIGN KEY (church_id, parent_department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT`
- PK `accounting_departments_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_departments_church_id_id_uk`: `UNIQUE (church_id, id)`

**RLS policies**

- `accounting_departments_financial_read` — SELECT; roles: authenticated

#### `public.accounting_event_ticket_accounting_snapshots`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `transaction_id` | `uuid` | NOT NULL | — | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `order_id` | `uuid` | NOT NULL | — | — |
| `payment_source_event_id` | `uuid` | NOT NULL | — | — |
| `mapping_id` | `uuid` | NOT NULL | — | — |
| `mapping_version` | `integer` | NOT NULL | — | — |
| `clearing_account_id` | `uuid` | NOT NULL | — | — |
| `deferred_revenue_account_id` | `uuid` | NOT NULL | — | — |
| `ticket_income_account_id` | `uuid` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `department_id` | `uuid` | NULL | — | — |
| `source_amount` | `numeric(20,4)` | NOT NULL | — | — |
| `source_currency` | `text` | NOT NULL | — | — |
| `functional_currency` | `text` | NOT NULL | — | — |
| `exchange_rate` | `numeric(20,10)` | NOT NULL | — | — |
| `exchange_rate_id` | `uuid` | NULL | — | — |
| `functional_amount` | `numeric(20,4)` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `source_currency_minor_unit_exponent` | `smallint` | NULL | — | — |

**Constraints**

- CHECK `accounting_event_ticket_snapshots_functional_amount_chk`: `CHECK (functional_amount > 0::numeric AND (functional_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (functional_currency = 'UGX'::text AND functional_amount = trunc(functional_amount) OR functional_currency = 'USD'::text AND functional_amount = round(functional_amount, 2)))`
- CHECK `accounting_event_ticket_snapshots_functional_currency_chk`: `CHECK (functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text]))`
- CHECK `accounting_event_ticket_snapshots_mapping_version_chk`: `CHECK (mapping_version > 0)`
- CHECK `accounting_event_ticket_snapshots_rate_chk`: `CHECK (exchange_rate > 0::numeric AND (exchange_rate::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND exchange_rate = round(exchange_rate, 10) AND (source_currency = functional_currency AND exchange_rate = 1::numeric AND exchange_rate_id IS NULL OR source_currency <> functional_currency AND exchange_rate_id IS NOT NULL))`
- CHECK `accounting_event_ticket_snapshots_source_amount_chk`: `CHECK (source_amount > 0::numeric AND (source_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (source_currency_minor_unit_exponent IS NULL AND (source_currency = ANY (ARRAY['UGX'::text, 'USD'::text])) AND (source_currency = 'UGX'::text AND source_amount = trunc(source_amount) OR source_currency = 'USD'::text AND source_amount = round(source_amount, 2)) OR source_currency_minor_unit_exponent IS NOT NULL AND source_currency_minor_unit_exponent >= 0 AND source_currency_minor_unit_exponent <= 4 AND source_amount = round(source_amount, source_currency_minor_unit_exponent::integer)))`
- CHECK `accounting_event_ticket_snapshots_source_currency_chk`: `CHECK (source_currency ~ '^[A-Z]{3}$'::text)`
- FK `accounting_event_ticket_accounting_snapshots_mapping_id_fkey`: `FOREIGN KEY (mapping_id) REFERENCES accounting_event_ticket_mappings(id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_church_order_fk`: `FOREIGN KEY (church_id, order_id) REFERENCES event_ticket_orders(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_church_transaction_fk`: `FOREIGN KEY (church_id, transaction_id) REFERENCES transactions(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_clearing_fk`: `FOREIGN KEY (church_id, clearing_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_deferred_fk`: `FOREIGN KEY (church_id, deferred_revenue_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_department_fk`: `FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_exchange_rate_fk`: `FOREIGN KEY (church_id, exchange_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_fund_fk`: `FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_income_fk`: `FOREIGN KEY (church_id, ticket_income_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_source_currency_catalog_fk`: `FOREIGN KEY (source_currency) REFERENCES accounting_currency_catalog(currency_code) ON DELETE RESTRICT`
- FK `accounting_event_ticket_snapshots_source_event_fk`: `FOREIGN KEY (church_id, payment_source_event_id) REFERENCES accounting_source_events(church_id, id) ON DELETE RESTRICT`
- PK `accounting_event_ticket_accounting_snapshots_pkey`: `PRIMARY KEY (transaction_id)`
- UQ `accounting_event_ticket_accounting_snapshots_order_id_key`: `UNIQUE (order_id)`

**RLS policies**

- `accounting_event_ticket_snapshots_financial_read` — SELECT; roles: authenticated

#### `public.accounting_event_ticket_mapping_audit`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `mapping_id` | `uuid` | NOT NULL | — | — |
| `actor_user_id` | `uuid` | NOT NULL | — | — |
| `action` | `text` | NOT NULL | — | — |
| `old_snapshot` | `jsonb` | NULL | — | — |
| `new_snapshot` | `jsonb` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_event_ticket_mapping_audit_action_check`: `CHECK (action = ANY (ARRAY['created'::text, 'updated'::text]))`
- CHECK `accounting_event_ticket_mapping_audit_snapshot_chk`: `CHECK (jsonb_typeof(new_snapshot) = 'object'::text AND (old_snapshot IS NULL OR jsonb_typeof(old_snapshot) = 'object'::text))`
- FK `accounting_event_ticket_mapping_audit_actor_user_id_fkey`: `FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_mapping_audit_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_mapping_audit_mapping_id_fkey`: `FOREIGN KEY (mapping_id) REFERENCES accounting_event_ticket_mappings(id) ON DELETE RESTRICT`
- PK `accounting_event_ticket_mapping_audit_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `accounting_event_ticket_mapping_audit_financial_read` — SELECT; roles: authenticated

#### `public.accounting_event_ticket_mappings`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `mapping_version` | `integer` | NOT NULL | `1` | — |
| `clearing_account_id` | `uuid` | NOT NULL | — | — |
| `deferred_revenue_account_id` | `uuid` | NOT NULL | — | — |
| `ticket_income_account_id` | `uuid` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `department_id` | `uuid` | NULL | — | — |
| `is_active` | `boolean` | NOT NULL | `true` | — |
| `created_by` | `uuid` | NULL | — | — |
| `updated_by` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_event_ticket_mappings_distinct_accounts_chk`: `CHECK (clearing_account_id <> deferred_revenue_account_id AND clearing_account_id <> ticket_income_account_id AND deferred_revenue_account_id <> ticket_income_account_id)`
- CHECK `accounting_event_ticket_mappings_version_chk`: `CHECK (mapping_version > 0)`
- FK `accounting_event_ticket_mappings_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_mappings_clearing_fk`: `FOREIGN KEY (church_id, clearing_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_mappings_created_by_fkey`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_mappings_deferred_fk`: `FOREIGN KEY (church_id, deferred_revenue_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_mappings_department_fk`: `FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_mappings_fund_fk`: `FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_mappings_income_fk`: `FOREIGN KEY (church_id, ticket_income_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_event_ticket_mappings_updated_by_fkey`: `FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- PK `accounting_event_ticket_mappings_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_event_ticket_mappings_church_id_key`: `UNIQUE (church_id)`

**RLS policies**

- `accounting_event_ticket_mappings_financial_read` — SELECT; roles: authenticated

#### `public.accounting_exchange_rates`

Append-only maker/checker exchange-rate revisions. rate_value means quote units for one base unit; no automatic inverse conversion.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `base_currency` | `text` | NOT NULL | — | — |
| `quote_currency` | `text` | NOT NULL | — | — |
| `effective_date` | `date` | NOT NULL | — | — |
| `rate_type` | `text` | NOT NULL | — | — |
| `rate_value` | `numeric(28,12)` | NOT NULL | — | Quote currency units per one base currency unit. Store at 12 decimal places; converted monetary values are rounded at the recognition boundary. |
| `rate_source` | `text` | NOT NULL | — | — |
| `source_reference` | `text` | NULL | — | — |
| `notes` | `text` | NULL | — | — |
| `revision_no` | `integer` | NOT NULL | `1` | — |
| `supersedes_rate_id` | `uuid` | NULL | — | Single-parent correction chain. Approved rows remain immutable; corrected values are appended as child revisions. |
| `change_reason` | `text` | NULL | — | — |
| `status` | `text` | NOT NULL | `'draft'::text` | — |
| `created_by` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `approved_by` | `uuid` | NULL | — | — |
| `approved_at` | `timestamp with time zone` | NULL | — | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_exchange_rates_approval_chk`: `CHECK (status = 'draft'::text AND approved_by IS NULL AND approved_at IS NULL OR status = 'approved'::text AND approved_by IS NOT NULL AND approved_at IS NOT NULL AND approved_by IS DISTINCT FROM created_by)`
- CHECK `accounting_exchange_rates_notes_chk`: `CHECK (notes IS NULL OR length(notes) <= 2000)`
- CHECK `accounting_exchange_rates_pair_chk`: `CHECK (base_currency <> quote_currency)`
- CHECK `accounting_exchange_rates_reason_chk`: `CHECK (change_reason IS NULL OR length(btrim(change_reason)) >= 10 AND length(btrim(change_reason)) <= 500)`
- CHECK `accounting_exchange_rates_reference_chk`: `CHECK (source_reference IS NULL OR length(source_reference) <= 500)`
- CHECK `accounting_exchange_rates_revision_chk`: `CHECK (supersedes_rate_id IS NULL AND revision_no = 1 OR supersedes_rate_id IS NOT NULL AND revision_no > 1)`
- CHECK `accounting_exchange_rates_source_chk`: `CHECK (length(btrim(rate_source)) >= 2 AND length(btrim(rate_source)) <= 100)`
- CHECK `accounting_exchange_rates_status_chk`: `CHECK (status = ANY (ARRAY['draft'::text, 'approved'::text]))`
- CHECK `accounting_exchange_rates_type_chk`: `CHECK (rate_type = ANY (ARRAY['spot'::text, 'closing'::text, 'historical'::text]))`
- CHECK `accounting_exchange_rates_value_chk`: `CHECK (rate_value > 0::numeric AND (rate_value::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- FK `accounting_exchange_rates_approved_by_fk`: `FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_exchange_rates_base_enabled_fk`: `FOREIGN KEY (church_id, base_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT`
- FK `accounting_exchange_rates_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_exchange_rates_created_by_fk`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_exchange_rates_parent_fk`: `FOREIGN KEY (church_id, supersedes_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT`
- FK `accounting_exchange_rates_quote_enabled_fk`: `FOREIGN KEY (church_id, quote_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT`
- PK `accounting_exchange_rates_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_exchange_rates_church_id_uq`: `UNIQUE (church_id, id)`
- UQ `accounting_exchange_rates_revision_uq`: `UNIQUE (church_id, base_currency, quote_currency, effective_date, rate_type, revision_no)`

**RLS policies**

- `accounting_exchange_rates_financial_read` — SELECT; roles: authenticated

#### `public.accounting_fiscal_year_close_items`

Immutable-by-permission snapshot of fiscal-year income/expense clearing lines and per-fund net-asset offsets.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `close_run_id` | `uuid` | NOT NULL | — | — |
| `line_number` | `integer` | NOT NULL | — | — |
| `line_kind` | `text` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `account_id` | `uuid` | NOT NULL | — | — |
| `department_id` | `uuid` | NULL | — | — |
| `account_code_snapshot` | `text` | NOT NULL | — | — |
| `account_name_snapshot` | `text` | NOT NULL | — | — |
| `line_description_snapshot` | `text` | NOT NULL | — | — |
| `signed_balance_snapshot` | `numeric(20,4)` | NOT NULL | — | — |
| `debit_amount` | `numeric(20,4)` | NOT NULL | `0` | — |
| `credit_amount` | `numeric(20,4)` | NOT NULL | `0` | — |
| `journal_line_id` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_fiscal_year_close_items_amounts_chk`: `CHECK (debit_amount >= 0::numeric AND credit_amount >= 0::numeric AND (debit_amount > 0::numeric AND credit_amount = 0::numeric OR credit_amount > 0::numeric AND debit_amount = 0::numeric))`
- CHECK `accounting_fiscal_year_close_items_description_chk`: `CHECK (length(btrim(account_code_snapshot)) > 0 AND length(btrim(account_name_snapshot)) > 0 AND length(btrim(line_description_snapshot)) >= 1 AND length(btrim(line_description_snapshot)) <= 500)`
- CHECK `accounting_fiscal_year_close_items_line_kind_chk`: `CHECK (line_kind = ANY (ARRAY['temporary_account'::text, 'net_asset_offset'::text]))`
- CHECK `accounting_fiscal_year_close_items_line_no_chk`: `CHECK (line_number > 0)`
- FK `accounting_fiscal_year_close_items_account_fk`: `FOREIGN KEY (church_id, account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fiscal_year_close_items_fund_fk`: `FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fiscal_year_close_items_run_fk`: `FOREIGN KEY (church_id, close_run_id) REFERENCES accounting_fiscal_year_close_runs(church_id, id) ON DELETE RESTRICT`
- PK `accounting_fiscal_year_close_items_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_fiscal_year_close_items_church_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_fiscal_year_close_items_run_line_uk`: `UNIQUE (church_id, close_run_id, line_number)`

**RLS policies**

- `accounting_fiscal_year_close_items_financial_read` — SELECT; roles: authenticated

#### `public.accounting_fiscal_year_close_runs`

Audited fiscal-year close workflow. Closing journals are generated as standard manual drafts and must pass ordinary submit, independent approval and posting controls.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `fiscal_year_start` | `date` | NOT NULL | — | — |
| `fiscal_year_end` | `date` | NOT NULL | — | — |
| `final_period_id` | `uuid` | NOT NULL | — | — |
| `functional_currency` | `text` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'prepared'::text` | — |
| `reason` | `text` | NOT NULL | — | — |
| `journal_id` | `uuid` | NULL | — | — |
| `prepared_by` | `uuid` | NOT NULL | — | — |
| `prepared_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `closed_by` | `uuid` | NULL | — | — |
| `closed_at` | `timestamp with time zone` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_fiscal_year_close_runs_currency_chk`: `CHECK (functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text]))`
- CHECK `accounting_fiscal_year_close_runs_dates_chk`: `CHECK (fiscal_year_end >= fiscal_year_start)`
- CHECK `accounting_fiscal_year_close_runs_reason_chk`: `CHECK (length(btrim(reason)) >= 10 AND length(btrim(reason)) <= 500)`
- CHECK `accounting_fiscal_year_close_runs_state_chk`: `CHECK (status = 'prepared'::text AND closed_at IS NULL AND closed_by IS NULL OR status = 'closed'::text AND closed_at IS NOT NULL AND closed_by IS NOT NULL)`
- CHECK `accounting_fiscal_year_close_runs_status_chk`: `CHECK (status = ANY (ARRAY['prepared'::text, 'closed'::text]))`
- FK `accounting_fiscal_year_close_runs_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_fiscal_year_close_runs_closed_by_fkey`: `FOREIGN KEY (closed_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_fiscal_year_close_runs_journal_fk`: `FOREIGN KEY (church_id, journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fiscal_year_close_runs_period_fk`: `FOREIGN KEY (church_id, final_period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fiscal_year_close_runs_prepared_by_fkey`: `FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- PK `accounting_fiscal_year_close_runs_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_fiscal_year_close_runs_church_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_fiscal_year_close_runs_year_uk`: `UNIQUE (church_id, fiscal_year_start)`

**RLS policies**

- `accounting_fiscal_year_close_runs_financial_read` — SELECT; roles: authenticated

#### `public.accounting_fund_net_asset_mappings`

Explicit per-fund mapping to a functional-currency net-assets posting account used by year-end closing.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `net_asset_account_id` | `uuid` | NOT NULL | — | — |
| `change_reason` | `text` | NOT NULL | — | — |
| `created_by` | `uuid` | NOT NULL | — | — |
| `updated_by` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_fund_net_asset_mappings_reason_chk`: `CHECK (length(btrim(change_reason)) >= 10 AND length(btrim(change_reason)) <= 500)`
- FK `accounting_fund_net_asset_mappings_account_fk`: `FOREIGN KEY (church_id, net_asset_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fund_net_asset_mappings_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_fund_net_asset_mappings_created_by_fkey`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_fund_net_asset_mappings_fund_fk`: `FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fund_net_asset_mappings_updated_by_fkey`: `FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- PK `accounting_fund_net_asset_mappings_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_fund_net_asset_mappings_church_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_fund_net_asset_mappings_fund_uk`: `UNIQUE (church_id, fund_id)`

**RLS policies**

- `accounting_fund_net_asset_mappings_financial_read` — SELECT; roles: authenticated

#### `public.accounting_funds`

Church-owned funds. Donor-restricted funds are distinguished from internal board-designated funds.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `fund_code` | `text` | NOT NULL | — | — |
| `fund_name` | `text` | NOT NULL | — | — |
| `fund_type` | `text` | NOT NULL | — | — |
| `restriction_description` | `text` | NULL | — | — |
| `restriction_reference` | `text` | NULL | — | — |
| `designation_authority` | `text` | NULL | — | — |
| `designation_date` | `date` | NULL | — | — |
| `is_default` | `boolean` | NOT NULL | `false` | — |
| `is_active` | `boolean` | NOT NULL | `true` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `accounting_funds_code_chk`: `CHECK (length(btrim(fund_code)) > 0)`
- CHECK `accounting_funds_default_type_chk`: `CHECK (NOT is_default OR fund_type = 'unrestricted'::text)`
- CHECK `accounting_funds_designation_chk`: `CHECK (fund_type <> 'board_designated'::text OR length(btrim(COALESCE(designation_authority, ''::text))) > 0 AND designation_date IS NOT NULL)`
- CHECK `accounting_funds_name_chk`: `CHECK (length(btrim(fund_name)) > 0)`
- CHECK `accounting_funds_restriction_chk`: `CHECK (fund_type <> 'donor_restricted'::text OR length(btrim(COALESCE(restriction_description, ''::text))) > 0)`
- CHECK `accounting_funds_type_chk`: `CHECK (fund_type = ANY (ARRAY['unrestricted'::text, 'donor_restricted'::text, 'board_designated'::text]))`
- FK `accounting_funds_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- PK `accounting_funds_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_funds_church_id_id_uk`: `UNIQUE (church_id, id)`

**RLS policies**

- `accounting_funds_financial_read` — SELECT; roles: authenticated

#### `public.accounting_fx_account_config`

Fund-specific mapping to functional-currency realized/unrealized FX gain/loss accounts. No standard account codes are assumed.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `church_id` | `uuid` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `realized_gain_account_id` | `uuid` | NOT NULL | — | — |
| `realized_loss_account_id` | `uuid` | NOT NULL | — | — |
| `unrealized_gain_account_id` | `uuid` | NOT NULL | — | — |
| `unrealized_loss_account_id` | `uuid` | NOT NULL | — | — |
| `configured_by` | `uuid` | NOT NULL | — | — |
| `configured_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_fx_account_config_distinct_chk`: `CHECK (realized_gain_account_id <> realized_loss_account_id AND realized_gain_account_id <> unrealized_gain_account_id AND realized_gain_account_id <> unrealized_loss_account_id AND realized_loss_account_id <> unrealized_gain_account_id AND realized_loss_account_id <> unrealized_loss_account_id AND unrealized_gain_account_id <> unrealized_loss_account_id)`
- FK `accounting_fx_account_config_configured_by_fk`: `FOREIGN KEY (configured_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_fx_account_config_fund_fk`: `FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_account_config_realized_gain_fk`: `FOREIGN KEY (church_id, realized_gain_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_account_config_realized_loss_fk`: `FOREIGN KEY (church_id, realized_loss_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_account_config_unrealized_gain_fk`: `FOREIGN KEY (church_id, unrealized_gain_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_account_config_unrealized_loss_fk`: `FOREIGN KEY (church_id, unrealized_loss_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- PK `accounting_fx_account_config_pk`: `PRIMARY KEY (church_id, fund_id)`

**RLS policies**

- `accounting_fx_account_config_financial_read` — SELECT; roles: authenticated

#### `public.accounting_fx_account_fund_positions`

Locked mutable control balance for each foreign monetary GL account/fund position. Written only by the complete journal posting workflow; journal lines preserve their own immutable snapshots.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `ledger_account_id` | `uuid` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `currency_code` | `text` | NOT NULL | — | — |
| `native_balance` | `numeric(20,4)` | NOT NULL | `0` | — |
| `functional_carrying_amount` | `numeric(20,4)` | NOT NULL | `0` | — |
| `position_version` | `bigint` | NOT NULL | `0` | Monotonically increasing position version used to detect stale draft/submitted/approved foreign outflows before posting. |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_fx_positions_carrying_finite_chk`: `CHECK (functional_carrying_amount >= 0::numeric AND (functional_carrying_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_fx_positions_native_finite_chk`: `CHECK (native_balance >= 0::numeric AND (native_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_fx_positions_version_chk`: `CHECK (position_version >= 0)`
- FK `accounting_fx_positions_account_currency_fk`: `FOREIGN KEY (church_id, ledger_account_id, currency_code) REFERENCES accounting_accounts(church_id, id, currency_code) ON DELETE RESTRICT`
- FK `accounting_fx_positions_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_fx_positions_currency_enabled_fk`: `FOREIGN KEY (church_id, currency_code) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT`
- FK `accounting_fx_positions_fund_fk`: `FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT`
- PK `accounting_fx_account_fund_positions_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_fx_positions_account_fund_currency_uq`: `UNIQUE (church_id, ledger_account_id, fund_id, currency_code)`
- UQ `accounting_fx_positions_church_id_uq`: `UNIQUE (church_id, id)`
- UQ `accounting_fx_positions_line_identity_uq`: `UNIQUE (church_id, id, ledger_account_id, fund_id, currency_code)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.accounting_fx_valuation_items`

Immutable per-account/fund valuation calculation snapshots containing period-end native balance, carrying amount, selected approved closing rate, target functional amount and adjustment.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `valuation_run_id` | `uuid` | NOT NULL | — | — |
| `position_id` | `uuid` | NOT NULL | — | — |
| `position_version_snapshot` | `bigint` | NOT NULL | — | — |
| `ledger_account_id` | `uuid` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `currency_code` | `text` | NOT NULL | — | — |
| `native_balance` | `numeric(20,4)` | NOT NULL | — | — |
| `functional_carrying_amount` | `numeric(20,4)` | NOT NULL | — | — |
| `unrealized_gain_account_id` | `uuid` | NOT NULL | — | — |
| `unrealized_loss_account_id` | `uuid` | NOT NULL | — | — |
| `closing_rate_id` | `uuid` | NOT NULL | — | — |
| `closing_rate_snapshot` | `numeric(28,12)` | NOT NULL | — | — |
| `closing_rate_effective_date` | `date` | NOT NULL | — | — |
| `target_functional_amount` | `numeric(20,4)` | NOT NULL | — | — |
| `adjustment_amount` | `numeric(20,4)` | NOT NULL | — | — |
| `generated_journal_line_id` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_fx_valuation_items_amounts_chk`: `CHECK (target_functional_amount >= 0::numeric AND (target_functional_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (adjustment_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_fx_valuation_items_carrying_chk`: `CHECK (functional_carrying_amount >= 0::numeric AND (functional_carrying_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_fx_valuation_items_native_chk`: `CHECK (native_balance > 0::numeric AND (native_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_fx_valuation_items_rate_chk`: `CHECK (closing_rate_snapshot > 0::numeric AND (closing_rate_snapshot::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_fx_valuation_items_version_chk`: `CHECK (position_version_snapshot >= 0)`
- FK `accounting_fx_valuation_items_generated_line_fk`: `FOREIGN KEY (church_id, generated_journal_line_id) REFERENCES accounting_journal_lines(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_items_position_fk`: `FOREIGN KEY (church_id, position_id, ledger_account_id, fund_id, currency_code) REFERENCES accounting_fx_account_fund_positions(church_id, id, ledger_account_id, fund_id, currency_code) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_items_rate_fk`: `FOREIGN KEY (church_id, closing_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_items_run_fk`: `FOREIGN KEY (church_id, valuation_run_id) REFERENCES accounting_fx_valuation_runs(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_items_unrealized_gain_fk`: `FOREIGN KEY (church_id, unrealized_gain_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_items_unrealized_loss_fk`: `FOREIGN KEY (church_id, unrealized_loss_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- PK `accounting_fx_valuation_items_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_fx_valuation_items_church_id_uq`: `UNIQUE (church_id, id)`
- UQ `accounting_fx_valuation_items_revision_dimension_uq`: `UNIQUE (church_id, valuation_run_id, position_id)`

**RLS policies**

- `accounting_fx_valuation_items_financial_read` — SELECT; roles: authenticated

#### `public.accounting_fx_valuation_runs`

Append-only state machine for period-end foreign monetary asset valuations. Posted revisions remain in history; later posted revisions create adjustment journals and supersede the prior run record without rewriting its journal.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `accounting_period_id` | `uuid` | NOT NULL | — | — |
| `valuation_date` | `date` | NOT NULL | — | — |
| `functional_currency` | `text` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'draft'::text` | — |
| `revision` | `integer` | NOT NULL | — | — |
| `prepared_by` | `uuid` | NOT NULL | — | — |
| `submitted_by` | `uuid` | NULL | — | — |
| `approved_by` | `uuid` | NULL | — | — |
| `generated_journal_id` | `uuid` | NULL | — | — |
| `reversal_journal_id` | `uuid` | NULL | — | — |
| `supersedes_run_id` | `uuid` | NULL | — | — |
| `superseded_by_run_id` | `uuid` | NULL | — | — |
| `reason` | `text` | NOT NULL | — | — |
| `calculated_at` | `timestamp with time zone` | NULL | — | — |
| `calculated_by` | `uuid` | NULL | — | — |
| `submitted_at` | `timestamp with time zone` | NULL | — | — |
| `approved_at` | `timestamp with time zone` | NULL | — | — |
| `posted_at` | `timestamp with time zone` | NULL | — | — |
| `cancelled_at` | `timestamp with time zone` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_fx_valuation_runs_reason_chk`: `CHECK (length(btrim(reason)) >= 10 AND length(btrim(reason)) <= 500)`
- CHECK `accounting_fx_valuation_runs_revision_chk`: `CHECK (revision > 0)`
- CHECK `accounting_fx_valuation_runs_state_timestamps_chk`: `CHECK (((status <> ALL (ARRAY['calculated'::text, 'submitted'::text, 'approved'::text, 'journal_created'::text, 'posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text])) OR calculated_at IS NOT NULL) AND ((status <> ALL (ARRAY['submitted'::text, 'approved'::text, 'journal_created'::text, 'posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text])) OR submitted_at IS NOT NULL AND submitted_by IS NOT NULL) AND ((status <> ALL (ARRAY['approved'::text, 'journal_created'::text, 'posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text])) OR approved_at IS NOT NULL AND approved_by IS NOT NULL AND approved_by <> prepared_by AND approved_by <> submitted_by) AND ((status <> ALL (ARRAY['posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text])) OR posted_at IS NOT NULL) AND (status <> 'cancelled'::text OR cancelled_at IS NOT NULL) AND (status <> 'reversed'::text OR reversal_journal_id IS NOT NULL) AND (status <> 'superseded'::text OR superseded_by_run_id IS NOT NULL))`
- CHECK `accounting_fx_valuation_runs_status_chk`: `CHECK (status = ANY (ARRAY['draft'::text, 'calculated'::text, 'submitted'::text, 'approved'::text, 'journal_created'::text, 'posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text, 'cancelled'::text]))`
- FK `accounting_fx_valuation_runs_approved_by_fk`: `FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_runs_calculated_by_fk`: `FOREIGN KEY (calculated_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_runs_currency_fk`: `FOREIGN KEY (church_id, functional_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_runs_generated_journal_fk`: `FOREIGN KEY (church_id, generated_journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_runs_period_fk`: `FOREIGN KEY (church_id, accounting_period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_runs_prepared_by_fk`: `FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_runs_reversal_journal_fk`: `FOREIGN KEY (church_id, reversal_journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_runs_submitted_by_fk`: `FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_runs_superseded_by_fk`: `FOREIGN KEY (church_id, superseded_by_run_id) REFERENCES accounting_fx_valuation_runs(church_id, id) ON DELETE RESTRICT`
- FK `accounting_fx_valuation_runs_supersedes_fk`: `FOREIGN KEY (church_id, supersedes_run_id) REFERENCES accounting_fx_valuation_runs(church_id, id) ON DELETE RESTRICT`
- PK `accounting_fx_valuation_runs_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_fx_valuation_runs_church_id_uq`: `UNIQUE (church_id, id)`
- UQ `accounting_fx_valuation_runs_revision_uq`: `UNIQUE (church_id, accounting_period_id, revision)`

**RLS policies**

- `accounting_fx_valuation_runs_financial_read` — SELECT; roles: authenticated

#### `public.accounting_giving_category_mappings`

Church-configurable mappings from the five supported BelieversMeet giving categories to income, Pesapal clearing, fund, and optional department dimensions.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `giving_category` | `text` | NOT NULL | — | — |
| `income_account_id` | `uuid` | NOT NULL | — | — |
| `clearing_account_id` | `uuid` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `department_id` | `uuid` | NULL | — | — |
| `is_active` | `boolean` | NOT NULL | `true` | — |
| `created_by` | `uuid` | NULL | — | — |
| `updated_by` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_giving_category_mappings_category_chk`: `CHECK (giving_category = ANY (ARRAY['Tithes'::text, 'Offerings'::text, 'Building Fund'::text, 'Missions & Outreach'::text, 'Special Seed'::text]))`
- FK `accounting_giving_category_mappings_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_giving_category_mappings_clearing_account_fk`: `FOREIGN KEY (church_id, clearing_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_giving_category_mappings_department_fk`: `FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT`
- FK `accounting_giving_category_mappings_fund_fk`: `FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT`
- FK `accounting_giving_category_mappings_income_account_fk`: `FOREIGN KEY (church_id, income_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- PK `accounting_giving_category_mappings_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_giving_category_mappings_category_uk`: `UNIQUE (church_id, giving_category)`
- UQ `accounting_giving_category_mappings_church_id_id_uk`: `UNIQUE (church_id, id)`

**RLS policies**

- `accounting_giving_mappings_financial_read` — SELECT; roles: authenticated

#### `public.accounting_journal_lines`

Church-scoped debit and credit lines. Every line requires an active fund, each fund must balance independently within a journal, accounts must allow direct posting, and department is optional.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `journal_id` | `uuid` | NOT NULL | — | — |
| `line_number` | `integer` | NOT NULL | — | — |
| `account_id` | `uuid` | NOT NULL | — | — |
| `fund_id` | `uuid` | NOT NULL | — | — |
| `department_id` | `uuid` | NULL | — | — |
| `line_description` | `text` | NULL | — | — |
| `debit_amount` | `numeric(20,4)` | NOT NULL | `0` | Existing meaning preserved: functional-currency debit amount. |
| `credit_amount` | `numeric(20,4)` | NOT NULL | `0` | Existing meaning preserved: functional-currency credit amount. |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `account_currency` | `text` | NOT NULL | — | — |
| `account_debit_amount` | `numeric(20,4)` | NOT NULL | — | Native ledger-account currency debit movement; historical rows are backfilled as identity functional-currency movements. |
| `account_credit_amount` | `numeric(20,4)` | NOT NULL | — | Native ledger-account currency credit movement; foreign-currency posting remains blocked until the full journal RPC tranche. |
| `account_movement_basis` | `text` | NOT NULL | — | — |
| `account_rate_basis` | `text` | NOT NULL | — | — |
| `account_rate_to_functional` | `numeric(28,12)` | NOT NULL | — | Snapshot conversion rate for native account currency into church functional currency; quote units per one account-currency unit. |
| `account_exchange_rate_id` | `uuid` | NULL | — | — |
| `account_rate_effective_date` | `date` | NOT NULL | — | — |
| `transaction_currency` | `text` | NULL | — | Optional source-document currency, separate from ledger-account denomination; payload remains disabled until full journal workflow integration. |
| `transaction_debit_amount` | `numeric(20,4)` | NULL | — | — |
| `transaction_credit_amount` | `numeric(20,4)` | NULL | — | — |
| `transaction_rate_to_functional` | `numeric(28,12)` | NULL | — | — |
| `transaction_exchange_rate_id` | `uuid` | NULL | — | — |
| `transaction_rate_effective_date` | `date` | NULL | — | — |
| `transaction_reference` | `text` | NULL | — | — |
| `account_position_id` | `uuid` | NULL | — | — |
| `account_position_version_snapshot` | `bigint` | NULL | — | Position version against which a foreign outflow was calculated. Posting must reject stale snapshots and require draft refresh plus reapproval. |
| `account_position_native_balance_snapshot` | `numeric(20,4)` | NULL | — | — |
| `account_position_functional_carrying_snapshot` | `numeric(20,4)` | NULL | — | — |
| `generated_fx_from_line_id` | `uuid` | NULL | — | Original foreign monetary movement line that caused this system-generated realized FX gain/loss line. |
| `reversal_of_line_id` | `uuid` | NULL | — | — |
| `fx_valuation_item_id` | `uuid` | NULL | — | Links a zero-native-movement functional carrying adjustment line to the immutable FX valuation item that generated it. |

**Constraints**

- CHECK `accounting_journal_lines_account_movement_basis_chk`: `CHECK (account_movement_basis = ANY (ARRAY['functional_identity'::text, 'foreign_inflow_spot'::text, 'foreign_outflow_moving_average'::text, 'fx_revaluation'::text, 'reversal_snapshot'::text]))`
- CHECK `accounting_journal_lines_account_native_amount_chk`: `CHECK (account_movement_basis = 'fx_revaluation'::text AND account_debit_amount = 0::numeric AND account_credit_amount = 0::numeric OR account_movement_basis <> 'fx_revaluation'::text AND (account_debit_amount > 0::numeric AND account_credit_amount = 0::numeric OR account_credit_amount > 0::numeric AND account_debit_amount = 0::numeric OR account_movement_basis = 'reversal_snapshot'::text AND account_debit_amount = 0::numeric AND account_credit_amount = 0::numeric AND reversal_of_line_id IS NOT NULL))`
- CHECK `accounting_journal_lines_account_rate_basis_chk`: `CHECK (account_rate_basis = ANY (ARRAY['identity'::text, 'spot'::text, 'moving_average'::text, 'closing'::text, 'reversal_snapshot'::text]))`
- CHECK `accounting_journal_lines_account_rate_chk`: `CHECK (account_rate_to_functional > 0::numeric AND (account_rate_to_functional::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_journal_lines_amount_chk`: `CHECK (debit_amount >= 0::numeric AND credit_amount >= 0::numeric AND (debit_amount > 0::numeric AND credit_amount = 0::numeric OR credit_amount > 0::numeric AND debit_amount = 0::numeric))`
- CHECK `accounting_journal_lines_description_chk`: `CHECK (line_description IS NULL OR length(line_description) <= 500)`
- CHECK `accounting_journal_lines_finite_amounts_chk`: `CHECK ((debit_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (credit_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_journal_lines_number_chk`: `CHECK (line_number > 0)`
- CHECK `accounting_journal_lines_position_snapshot_chk`: `CHECK (account_position_id IS NULL AND account_position_version_snapshot IS NULL AND account_position_native_balance_snapshot IS NULL AND account_position_functional_carrying_snapshot IS NULL OR account_position_id IS NOT NULL AND account_position_version_snapshot IS NOT NULL AND account_position_version_snapshot >= 0 AND account_position_native_balance_snapshot IS NOT NULL AND account_position_native_balance_snapshot >= 0::numeric AND (account_position_native_balance_snapshot::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND account_position_functional_carrying_snapshot IS NOT NULL AND account_position_functional_carrying_snapshot >= 0::numeric AND (account_position_functional_carrying_snapshot::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_journal_lines_transaction_fields_chk`: `CHECK (transaction_currency IS NULL AND transaction_debit_amount IS NULL AND transaction_credit_amount IS NULL AND transaction_rate_to_functional IS NULL AND transaction_exchange_rate_id IS NULL AND transaction_rate_effective_date IS NULL AND transaction_reference IS NULL OR transaction_currency IS NOT NULL AND transaction_debit_amount IS NOT NULL AND transaction_credit_amount IS NOT NULL AND transaction_rate_to_functional IS NOT NULL AND transaction_rate_effective_date IS NOT NULL AND transaction_rate_to_functional > 0::numeric AND (transaction_rate_to_functional::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (transaction_debit_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (transaction_credit_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (transaction_debit_amount > 0::numeric AND transaction_credit_amount = 0::numeric OR transaction_credit_amount > 0::numeric AND transaction_debit_amount = 0::numeric))`
- CHECK `accounting_journal_lines_transaction_reference_chk`: `CHECK (transaction_reference IS NULL OR length(transaction_reference) <= 500)`
- FK `accounting_journal_lines_account_currency_fk`: `FOREIGN KEY (church_id, account_id, account_currency) REFERENCES accounting_accounts(church_id, id, currency_code) ON DELETE RESTRICT`
- FK `accounting_journal_lines_account_enabled_currency_fk`: `FOREIGN KEY (church_id, account_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT`
- FK `accounting_journal_lines_account_fk`: `FOREIGN KEY (church_id, account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journal_lines_account_rate_fk`: `FOREIGN KEY (church_id, account_exchange_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journal_lines_department_fk`: `FOREIGN KEY (church_id, department_id) REFERENCES accounting_departments(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journal_lines_fund_fk`: `FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journal_lines_fx_valuation_item_fk`: `FOREIGN KEY (church_id, fx_valuation_item_id) REFERENCES accounting_fx_valuation_items(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journal_lines_journal_fk`: `FOREIGN KEY (church_id, journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journal_lines_position_fk`: `FOREIGN KEY (church_id, account_position_id, account_id, fund_id, account_currency) REFERENCES accounting_fx_account_fund_positions(church_id, id, ledger_account_id, fund_id, currency_code) ON DELETE RESTRICT`
- FK `accounting_journal_lines_reversal_of_line_fk`: `FOREIGN KEY (church_id, reversal_of_line_id) REFERENCES accounting_journal_lines(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journal_lines_transaction_currency_fk`: `FOREIGN KEY (church_id, transaction_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT`
- FK `accounting_journal_lines_transaction_rate_fk`: `FOREIGN KEY (church_id, transaction_exchange_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT`
- PK `accounting_journal_lines_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_journal_lines_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_journal_lines_number_uk`: `UNIQUE (church_id, journal_id, line_number)`
- UQ `accounting_journal_lines_one_reversal_per_original_line_uq`: `UNIQUE (church_id, journal_id, reversal_of_line_id)`

**RLS policies**

- `accounting_journal_lines_financial_read` — SELECT; roles: authenticated

#### `public.accounting_journals`

Church-scoped double-entry journal headers. Drafts are editable; submitted and approved journals are workflow-controlled; posted journals are immutable and corrected only by reversing journals. Ledger reports MUST include both posted and reversed statuses: a reversed original remains in the immutable ledger alongside its posted reversing journal.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `journal_number` | `text` | NOT NULL | — | — |
| `period_id` | `uuid` | NOT NULL | — | — |
| `journal_date` | `date` | NOT NULL | — | — |
| `description` | `text` | NOT NULL | — | — |
| `functional_currency` | `text` | NOT NULL | — | — |
| `source_type` | `text` | NOT NULL | `'manual'::text` | — |
| `source_event_id` | `uuid` | NULL | — | — |
| `reversal_of_journal_id` | `uuid` | NULL | — | — |
| `status` | `text` | NOT NULL | `'draft'::text` | reversed means a posted original has a separately posted reversing journal; the original lines remain in the ledger and must still be included in financial reports. |
| `total_debits` | `numeric(20,4)` | NOT NULL | `0` | — |
| `total_credits` | `numeric(20,4)` | NOT NULL | `0` | — |
| `approval_required` | `boolean` | NOT NULL | `true` | — |
| `created_by` | `uuid` | NULL | — | — |
| `submitted_by` | `uuid` | NULL | — | — |
| `approved_by` | `uuid` | NULL | — | — |
| `posted_by` | `uuid` | NULL | — | — |
| `reversed_by` | `uuid` | NULL | — | — |
| `voided_by` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `submitted_at` | `timestamp with time zone` | NULL | — | — |
| `approved_at` | `timestamp with time zone` | NULL | — | — |
| `posted_at` | `timestamp with time zone` | NULL | — | — |
| `reversed_at` | `timestamp with time zone` | NULL | — | — |
| `voided_at` | `timestamp with time zone` | NULL | — | — |
| `void_reason` | `text` | NULL | — | — |
| `fx_valuation_run_id` | `uuid` | NULL | — | Links a system-generated period-end FX valuation journal to its independently approved valuation run. |

**Constraints**

- CHECK `accounting_journals_currency_chk`: `CHECK (functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text]))`
- CHECK `accounting_journals_description_chk`: `CHECK (length(btrim(description)) >= 1 AND length(btrim(description)) <= 500)`
- CHECK `accounting_journals_event_ticket_source_type_chk`: `CHECK (source_type = ANY (ARRAY['manual'::text, 'pesapal_payment'::text, 'pesapal_reversal'::text, 'manual_reversal'::text, 'fx_valuation'::text, 'event_ticket_payment'::text, 'event_ticket_revenue'::text]))`
- CHECK `accounting_journals_finite_totals_chk`: `CHECK ((total_debits::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (total_credits::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_journals_no_self_reversal_chk`: `CHECK (reversal_of_journal_id IS NULL OR reversal_of_journal_id <> id)`
- CHECK `accounting_journals_number_chk`: `CHECK (length(btrim(journal_number)) >= 1 AND length(btrim(journal_number)) <= 64)`
- CHECK `accounting_journals_posted_state_chk`: `CHECK ((status <> ALL (ARRAY['posted'::text, 'reversed'::text])) OR posted_at IS NOT NULL)`
- CHECK `accounting_journals_reversed_state_chk`: `CHECK (status <> 'reversed'::text OR reversed_at IS NOT NULL)`
- CHECK `accounting_journals_status_chk`: `CHECK (status = ANY (ARRAY['draft'::text, 'submitted'::text, 'approved'::text, 'posted'::text, 'reversed'::text, 'voided'::text]))`
- CHECK `accounting_journals_totals_chk`: `CHECK (total_debits >= 0::numeric AND total_credits >= 0::numeric)`
- CHECK `accounting_journals_totals_currency_precision_chk`: `CHECK (functional_currency = 'UGX'::text AND total_debits = trunc(total_debits) AND total_credits = trunc(total_credits) OR functional_currency = 'USD'::text AND total_debits = round(total_debits, 2) AND total_credits = round(total_credits, 2))`
- CHECK `accounting_journals_voided_state_chk`: `CHECK (status <> 'voided'::text OR voided_at IS NOT NULL AND length(btrim(COALESCE(void_reason, ''::text))) >= 5 AND length(btrim(COALESCE(void_reason, ''::text))) <= 500)`
- FK `accounting_journals_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_journals_fx_valuation_run_fk`: `FOREIGN KEY (church_id, fx_valuation_run_id) REFERENCES accounting_fx_valuation_runs(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journals_period_fk`: `FOREIGN KEY (church_id, period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journals_reversal_fk`: `FOREIGN KEY (church_id, reversal_of_journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT`
- FK `accounting_journals_source_event_fk`: `FOREIGN KEY (church_id, source_event_id) REFERENCES accounting_source_events(church_id, id) ON DELETE RESTRICT`
- PK `accounting_journals_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_journals_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_journals_number_uk`: `UNIQUE (church_id, journal_number)`

**RLS policies**

- `accounting_journals_financial_read` — SELECT; roles: authenticated

#### `public.accounting_periods`

Church accounting periods. Period overlap, calendar semantics and posting-state transitions must be enforced by secure accounting RPCs using per-church serialization.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `period_code` | `text` | NOT NULL | — | — |
| `period_name` | `text` | NOT NULL | — | — |
| `period_type` | `text` | NOT NULL | — | — |
| `start_date` | `date` | NOT NULL | — | — |
| `end_date` | `date` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'open'::text` | — |
| `closed_at` | `timestamp with time zone` | NULL | — | — |
| `closed_by` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `accounting_periods_close_state_chk`: `CHECK (status = 'open'::text AND closed_at IS NULL AND closed_by IS NULL OR (status = ANY (ARRAY['closed'::text, 'locked'::text])) AND closed_at IS NOT NULL)`
- CHECK `accounting_periods_code_chk`: `CHECK (length(btrim(period_code)) > 0)`
- CHECK `accounting_periods_dates_chk`: `CHECK (end_date >= start_date)`
- CHECK `accounting_periods_name_chk`: `CHECK (length(btrim(period_name)) > 0)`
- CHECK `accounting_periods_status_chk`: `CHECK (status = ANY (ARRAY['open'::text, 'closed'::text, 'locked'::text]))`
- CHECK `accounting_periods_type_chk`: `CHECK (period_type = ANY (ARRAY['monthly'::text, 'quarterly'::text, 'annual'::text, 'adjustment'::text]))`
- FK `accounting_periods_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_periods_closed_by_fk`: `FOREIGN KEY (closed_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `accounting_periods_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_periods_church_id_id_uk`: `UNIQUE (church_id, id)`

**RLS policies**

- `accounting_periods_financial_read` — SELECT; roles: authenticated

#### `public.accounting_reconciliation_accounts`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `ledger_account_id` | `uuid` | NOT NULL | — | — |
| `account_kind` | `text` | NOT NULL | — | — |
| `display_name` | `text` | NOT NULL | — | — |
| `institution_name` | `text` | NULL | — | — |
| `account_identifier_last4` | `text` | NULL | — | — |
| `currency` | `text` | NOT NULL | — | — |
| `is_active` | `boolean` | NOT NULL | `true` | — |
| `created_by` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_reconciliation_accounts_bank_identity_chk`: `CHECK (account_kind <> 'bank'::text OR institution_name IS NOT NULL AND account_identifier_last4 IS NOT NULL)`
- CHECK `accounting_reconciliation_accounts_institution_chk`: `CHECK (institution_name IS NULL OR length(btrim(institution_name)) <= 120)`
- CHECK `accounting_reconciliation_accounts_kind_chk`: `CHECK (account_kind = ANY (ARRAY['bank'::text, 'cash'::text, 'mobile_money'::text]))`
- CHECK `accounting_reconciliation_accounts_last4_chk`: `CHECK (account_identifier_last4 IS NULL OR account_identifier_last4 ~ '^[0-9]{4}$'::text)`
- CHECK `accounting_reconciliation_accounts_name_chk`: `CHECK (length(btrim(display_name)) >= 1 AND length(btrim(display_name)) <= 120)`
- FK `accounting_reconciliation_accounts_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_reconciliation_accounts_created_by_fkey`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_reconciliation_accounts_ledger_currency_fk`: `FOREIGN KEY (church_id, ledger_account_id, currency) REFERENCES accounting_accounts(church_id, id, currency_code) ON DELETE RESTRICT`
- FK `accounting_reconciliation_accounts_ledger_fk`: `FOREIGN KEY (church_id, ledger_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT`
- PK `accounting_reconciliation_accounts_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_reconciliation_accounts_church_id_id_currency_uk`: `UNIQUE (church_id, id, currency)`
- UQ `accounting_reconciliation_accounts_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_reconciliation_accounts_ledger_uk`: `UNIQUE (church_id, ledger_account_id)`

**RLS policies**

- `accounting_reconciliation_accounts_financial_read` — SELECT; roles: authenticated

#### `public.accounting_reconciliation_matches`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `reconciliation_id` | `uuid` | NOT NULL | — | — |
| `statement_line_id` | `uuid` | NOT NULL | — | — |
| `journal_line_id` | `uuid` | NOT NULL | — | — |
| `matched_amount` | `numeric(20,4)` | NOT NULL | — | Statement-to-ledger match quantity in the registered reconciliation account native currency. |
| `matched_by` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `currency` | `text` | NOT NULL | — | — |
| `functional_matched_amount` | `numeric(20,4)` | NOT NULL | — | Functional-currency display snapshot allocated pro-rata from the posted journal line; informational only, not used for matching capacity. |

**Constraints**

- CHECK `accounting_reconciliation_matches_amount_chk`: `CHECK (matched_amount > 0::numeric AND (matched_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_reconciliation_matches_functional_amount_chk`: `CHECK (functional_matched_amount >= 0::numeric AND (functional_matched_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- FK `accounting_reconciliation_matches_journal_line_fk`: `FOREIGN KEY (church_id, journal_line_id) REFERENCES accounting_journal_lines(church_id, id) ON DELETE RESTRICT`
- FK `accounting_reconciliation_matches_matched_by_fkey`: `FOREIGN KEY (matched_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_reconciliation_matches_reconciliation_currency_fk`: `FOREIGN KEY (church_id, reconciliation_id, currency) REFERENCES accounting_reconciliations(church_id, id, currency) ON DELETE RESTRICT`
- FK `accounting_reconciliation_matches_reconciliation_fk`: `FOREIGN KEY (church_id, reconciliation_id) REFERENCES accounting_reconciliations(church_id, id) ON DELETE RESTRICT`
- FK `accounting_reconciliation_matches_statement_line_fk`: `FOREIGN KEY (church_id, statement_line_id) REFERENCES accounting_reconciliation_statement_lines(church_id, id) ON DELETE RESTRICT`
- PK `accounting_reconciliation_matches_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_reconciliation_matches_pair_uk`: `UNIQUE (church_id, reconciliation_id, statement_line_id, journal_line_id)`

**RLS policies**

- `accounting_reconciliation_matches_financial_read` — SELECT; roles: authenticated

#### `public.accounting_reconciliation_statement_lines`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `statement_id` | `uuid` | NOT NULL | — | — |
| `line_number` | `integer` | NOT NULL | — | — |
| `transaction_date` | `date` | NOT NULL | — | — |
| `value_date` | `date` | NULL | — | — |
| `direction` | `text` | NOT NULL | — | — |
| `description` | `text` | NOT NULL | — | — |
| `reference` | `text` | NULL | — | — |
| `amount` | `numeric(20,4)` | NOT NULL | — | — |
| `running_balance` | `numeric(20,4)` | NULL | — | — |
| `source_line_key` | `text` | NULL | — | — |
| `is_opening_balance` | `boolean` | NOT NULL | `false` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_reconciliation_statement_lines_amount_chk`: `CHECK (amount > 0::numeric AND (amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (running_balance IS NULL OR (running_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))))`
- CHECK `accounting_reconciliation_statement_lines_description_chk`: `CHECK (length(btrim(description)) >= 1 AND length(btrim(description)) <= 500)`
- CHECK `accounting_reconciliation_statement_lines_direction_chk`: `CHECK (direction = ANY (ARRAY['debit'::text, 'credit'::text]))`
- CHECK `accounting_reconciliation_statement_lines_number_chk`: `CHECK (line_number > 0)`
- CHECK `accounting_reconciliation_statement_lines_reference_chk`: `CHECK (reference IS NULL OR length(reference) <= 160)`
- CHECK `accounting_reconciliation_statement_lines_source_key_chk`: `CHECK (source_line_key IS NULL OR length(source_line_key) >= 1 AND length(source_line_key) <= 160)`
- FK `accounting_reconciliation_statement_lines_statement_fk`: `FOREIGN KEY (church_id, statement_id) REFERENCES accounting_reconciliation_statements(church_id, id) ON DELETE RESTRICT`
- PK `accounting_reconciliation_statement_lines_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_reconciliation_statement_lines_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_reconciliation_statement_lines_number_uk`: `UNIQUE (church_id, statement_id, line_number)`
- UQ `accounting_reconciliation_statement_lines_source_key_uk`: `UNIQUE (church_id, statement_id, source_line_key)`

**RLS policies**

- `accounting_reconciliation_statement_lines_financial_read` — SELECT; roles: authenticated

#### `public.accounting_reconciliation_statements`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `reconciliation_account_id` | `uuid` | NOT NULL | — | — |
| `statement_type` | `text` | NOT NULL | — | — |
| `statement_number` | `text` | NOT NULL | — | — |
| `statement_start_date` | `date` | NOT NULL | — | — |
| `statement_end_date` | `date` | NOT NULL | — | — |
| `opening_balance` | `numeric(20,4)` | NOT NULL | — | — |
| `closing_balance` | `numeric(20,4)` | NOT NULL | — | — |
| `currency` | `text` | NOT NULL | — | — |
| `import_file_name` | `text` | NULL | — | — |
| `import_sha256` | `text` | NULL | — | — |
| `cash_count_details` | `jsonb` | NULL | — | — |
| `status` | `text` | NOT NULL | `'imported'::text` | — |
| `imported_by` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `imported_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `accounting_reconciliation_statements_amounts_finite_chk`: `CHECK ((opening_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (closing_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_reconciliation_statements_cash_count_chk`: `CHECK (statement_type = 'cash_count'::text AND statement_start_date = statement_end_date AND cash_count_details IS NOT NULL AND jsonb_typeof(cash_count_details) = 'object'::text OR statement_type <> 'cash_count'::text AND cash_count_details IS NULL)`
- CHECK `accounting_reconciliation_statements_dates_chk`: `CHECK (statement_end_date >= statement_start_date)`
- CHECK `accounting_reconciliation_statements_file_hash_chk`: `CHECK (import_sha256 IS NULL OR import_sha256 ~ '^[0-9a-fA-F]{64}$'::text)`
- CHECK `accounting_reconciliation_statements_file_name_chk`: `CHECK (import_file_name IS NULL OR length(import_file_name) <= 255)`
- CHECK `accounting_reconciliation_statements_number_chk`: `CHECK (length(btrim(statement_number)) >= 1 AND length(btrim(statement_number)) <= 120)`
- CHECK `accounting_reconciliation_statements_status_chk`: `CHECK (status = ANY (ARRAY['imported'::text, 'reconciled'::text, 'voided'::text]))`
- CHECK `accounting_reconciliation_statements_type_chk`: `CHECK (statement_type = ANY (ARRAY['bank_statement'::text, 'mobile_money_statement'::text, 'cash_count'::text]))`
- FK `accounting_reconciliation_statements_account_currency_fk`: `FOREIGN KEY (church_id, reconciliation_account_id, currency) REFERENCES accounting_reconciliation_accounts(church_id, id, currency) ON DELETE RESTRICT`
- FK `accounting_reconciliation_statements_account_fk`: `FOREIGN KEY (church_id, reconciliation_account_id) REFERENCES accounting_reconciliation_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_reconciliation_statements_imported_by_fkey`: `FOREIGN KEY (imported_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- PK `accounting_reconciliation_statements_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_reconciliation_statements_church_id_id_currency_uk`: `UNIQUE (church_id, id, currency)`
- UQ `accounting_reconciliation_statements_church_id_id_uk`: `UNIQUE (church_id, id)`

**RLS policies**

- `accounting_reconciliation_statements_financial_read` — SELECT; roles: authenticated

#### `public.accounting_reconciliations`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `reconciliation_account_id` | `uuid` | NOT NULL | — | — |
| `statement_id` | `uuid` | NOT NULL | — | — |
| `period_id` | `uuid` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'draft'::text` | — |
| `statement_opening_balance` | `numeric(20,4)` | NOT NULL | — | — |
| `statement_closing_balance` | `numeric(20,4)` | NOT NULL | — | — |
| `ledger_opening_balance` | `numeric(20,4)` | NULL | — | Native-currency ledger opening balance snapshot for the reconciliation account. |
| `ledger_closing_balance` | `numeric(20,4)` | NULL | — | Native-currency ledger closing balance snapshot for the reconciliation account. |
| `prepared_by` | `uuid` | NOT NULL | — | — |
| `submitted_by` | `uuid` | NULL | — | — |
| `approved_by` | `uuid` | NULL | — | — |
| `completed_by` | `uuid` | NULL | — | — |
| `prepared_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `submitted_at` | `timestamp with time zone` | NULL | — | — |
| `approved_at` | `timestamp with time zone` | NULL | — | — |
| `completed_at` | `timestamp with time zone` | NULL | — | — |
| `return_reason` | `text` | NULL | — | — |
| `notes` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `currency` | `text` | NOT NULL | — | Immutable native currency snapshot inherited from the registered monetary ledger account. |
| `functional_ledger_opening_balance` | `numeric(20,4)` | NULL | — | Functional-currency equivalent ledger opening balance snapshot; never compared directly with native statement values. |
| `functional_ledger_closing_balance` | `numeric(20,4)` | NULL | — | Functional-currency equivalent ledger closing balance snapshot; never compared directly with native statement values. |

**Constraints**

- CHECK `accounting_reconciliations_approval_separation_chk`: `CHECK (approved_by IS NULL OR approved_by <> prepared_by)`
- CHECK `accounting_reconciliations_approved_state_chk`: `CHECK ((status <> ALL (ARRAY['approved'::text, 'completed'::text])) OR approved_at IS NOT NULL AND approved_by IS NOT NULL)`
- CHECK `accounting_reconciliations_completed_state_chk`: `CHECK (status <> 'completed'::text OR completed_at IS NOT NULL AND completed_by IS NOT NULL)`
- CHECK `accounting_reconciliations_functional_close_finite_chk`: `CHECK (functional_ledger_closing_balance IS NULL OR (functional_ledger_closing_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_reconciliations_functional_open_finite_chk`: `CHECK (functional_ledger_opening_balance IS NULL OR (functional_ledger_opening_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_reconciliations_ledger_closing_finite_chk`: `CHECK (ledger_closing_balance IS NULL OR (ledger_closing_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_reconciliations_ledger_opening_finite_chk`: `CHECK (ledger_opening_balance IS NULL OR (ledger_opening_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_reconciliations_notes_chk`: `CHECK (notes IS NULL OR length(notes) <= 2000)`
- CHECK `accounting_reconciliations_reason_chk`: `CHECK (return_reason IS NULL OR length(btrim(return_reason)) >= 10 AND length(btrim(return_reason)) <= 500)`
- CHECK `accounting_reconciliations_statement_balances_finite_chk`: `CHECK ((statement_opening_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (statement_closing_balance::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `accounting_reconciliations_status_chk`: `CHECK (status = ANY (ARRAY['draft'::text, 'submitted'::text, 'returned'::text, 'approved'::text, 'completed'::text, 'cancelled'::text]))`
- CHECK `accounting_reconciliations_submitted_state_chk`: `CHECK ((status <> ALL (ARRAY['submitted'::text, 'approved'::text, 'completed'::text])) OR submitted_at IS NOT NULL)`
- FK `accounting_reconciliations_account_currency_fk`: `FOREIGN KEY (church_id, reconciliation_account_id, currency) REFERENCES accounting_reconciliation_accounts(church_id, id, currency) ON DELETE RESTRICT`
- FK `accounting_reconciliations_account_fk`: `FOREIGN KEY (church_id, reconciliation_account_id) REFERENCES accounting_reconciliation_accounts(church_id, id) ON DELETE RESTRICT`
- FK `accounting_reconciliations_approved_by_fkey`: `FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `accounting_reconciliations_completed_by_fkey`: `FOREIGN KEY (completed_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `accounting_reconciliations_period_fk`: `FOREIGN KEY (church_id, period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT`
- FK `accounting_reconciliations_prepared_by_fkey`: `FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `accounting_reconciliations_statement_fk`: `FOREIGN KEY (church_id, statement_id) REFERENCES accounting_reconciliation_statements(church_id, id) ON DELETE RESTRICT`
- FK `accounting_reconciliations_submitted_by_fkey`: `FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `accounting_reconciliations_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_reconciliations_church_id_id_currency_uk`: `UNIQUE (church_id, id, currency)`
- UQ `accounting_reconciliations_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `accounting_reconciliations_statement_uk`: `UNIQUE (church_id, statement_id)`

**RLS policies**

- `accounting_reconciliations_financial_read` — SELECT; roles: authenticated

#### `public.accounting_settings`

Per-church accounting configuration. Currency format is constrained here; secure RPCs must validate timezone_name against pg_catalog.pg_timezone_names. Client access is intentionally closed until financial permissions and secure RPCs are installed.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `church_id` | `uuid` | NOT NULL | — | — |
| `functional_currency` | `text` | NOT NULL | `'UGX'::text` | — |
| `timezone_name` | `text` | NOT NULL | `'Africa/Kampala'::text` | — |
| `fiscal_year_start_month` | `smallint` | NOT NULL | `1` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `setup_completed_at` | `timestamp with time zone` | NULL | — | — |
| `setup_completed_by` | `uuid` | NULL | — | — |
| `journal_approval_threshold` | `numeric(20,4)` | NOT NULL | `0` | Functional-currency threshold. Journals at or above the threshold require independent approval; with the zero default, every positive-value journal requires approval. The requirement is snapshotted at submission. |
| `reporting_currency` | `text` | NULL | — | Optional presentation/reporting currency. Setting it never changes functional ledger or budget amounts. |
| `native_multicurrency_journals_enabled` | `boolean` | NOT NULL | `false` | Release gate for foreign-denominated journal posting. Tranche 4B installs the controlled engine but keeps this FALSE until frontend/native-entry and full Staging regression release approval. |

**Constraints**

- CHECK `accounting_settings_currency_chk`: `CHECK (functional_currency ~ '^[A-Z]{3}$'::text)`
- CHECK `accounting_settings_fiscal_month_chk`: `CHECK (fiscal_year_start_month >= 1 AND fiscal_year_start_month <= 12)`
- CHECK `accounting_settings_functional_currency_supported_chk`: `CHECK (functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text]))`
- CHECK `accounting_settings_journal_approval_threshold_chk`: `CHECK (journal_approval_threshold >= 0::numeric)`
- CHECK `accounting_settings_journal_approval_threshold_finite_chk`: `CHECK (journal_approval_threshold::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))`
- CHECK `accounting_settings_native_multicurrency_gate_chk`: `CHECK (native_multicurrency_journals_enabled = ANY (ARRAY[true, false]))`
- CHECK `accounting_settings_setup_state_chk`: `CHECK (setup_completed_at IS NOT NULL OR setup_completed_by IS NULL)`
- CHECK `accounting_settings_timezone_chk`: `CHECK (length(btrim(timezone_name)) > 0)`
- FK `accounting_settings_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_settings_functional_currency_enabled_fk`: `FOREIGN KEY (church_id, functional_currency) REFERENCES accounting_church_currencies(church_id, currency_code) DEFERRABLE INITIALLY DEFERRED`
- FK `accounting_settings_reporting_currency_enabled_fk`: `FOREIGN KEY (church_id, reporting_currency) REFERENCES accounting_church_currencies(church_id, currency_code) DEFERRABLE INITIALLY DEFERRED`
- FK `accounting_settings_setup_completed_by_fk`: `FOREIGN KEY (setup_completed_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `accounting_settings_pkey`: `PRIMARY KEY (church_id)`

**RLS policies**

- `accounting_settings_financial_read` — SELECT; roles: authenticated

#### `public.accounting_source_events`

Idempotent source-event records for verified Pesapal transaction completions and reversals. source_event_at captures the first server-verified status timestamp used for accounting-period assignment. Every provider-verified reversal remains requires_review until settlement/refund reconciliation is completed in a later workflow; an unposted receipt journal is voided to prevent posting, while its source events remain open for review. A manual journal reversal alone does not close the provider review. A transaction remains the canonical payment record.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `source_type` | `text` | NOT NULL | `'pesapal_transaction'::text` | — |
| `source_transaction_id` | `uuid` | NOT NULL | — | — |
| `event_type` | `text` | NOT NULL | — | — |
| `source_event_at` | `timestamp with time zone` | NULL | — | — |
| `status` | `text` | NOT NULL | `'requires_review'::text` | — |
| `source_reference` | `text` | NOT NULL | — | — |
| `source_amount` | `numeric(20,4)` | NOT NULL | — | — |
| `source_currency` | `text` | NOT NULL | — | — |
| `functional_currency` | `text` | NULL | — | — |
| `exchange_rate` | `numeric(20,10)` | NULL | — | Functional-currency units per one source-currency unit (for example, UGX per USD when functional_currency is UGX). |
| `functional_amount` | `numeric(20,4)` | NULL | — | — |
| `error_message` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `processed_at` | `timestamp with time zone` | NULL | — | — |
| `source_currency_minor_unit_exponent` | `smallint` | NOT NULL | — | — |

**Constraints**

- CHECK `accounting_source_events_amount_chk`: `CHECK (source_amount > 0::numeric)`
- CHECK `accounting_source_events_error_chk`: `CHECK (error_message IS NULL OR length(error_message) <= 1000)`
- CHECK `accounting_source_events_event_ticket_chk`: `CHECK (event_type = ANY (ARRAY['payment_completed'::text, 'payment_reversed'::text, 'ticket_payment_completed'::text, 'ticket_payment_reversed'::text, 'ticket_revenue_recognized'::text]))`
- CHECK `accounting_source_events_exchange_rate_chk`: `CHECK (exchange_rate IS NULL OR exchange_rate > 0::numeric AND exchange_rate = round(exchange_rate, 10))`
- CHECK `accounting_source_events_finite_amounts_chk`: `CHECK ((source_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (exchange_rate IS NULL OR (exchange_rate::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))) AND (functional_amount IS NULL OR (functional_amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))))`
- CHECK `accounting_source_events_functional_amount_chk`: `CHECK (functional_amount IS NULL OR functional_amount > 0::numeric AND functional_currency IS NOT NULL AND (functional_currency = 'UGX'::text AND functional_amount = trunc(functional_amount) OR functional_currency = 'USD'::text AND functional_amount = round(functional_amount, 2)))`
- CHECK `accounting_source_events_functional_currency_chk`: `CHECK (functional_currency IS NULL OR (functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text])))`
- CHECK `accounting_source_events_reference_chk`: `CHECK (length(btrim(source_reference)) >= 1 AND length(btrim(source_reference)) <= 200)`
- CHECK `accounting_source_events_source_currency_chk`: `CHECK ((event_type = ANY (ARRAY['ticket_payment_completed'::text, 'ticket_payment_reversed'::text, 'ticket_revenue_recognized'::text])) AND source_currency ~ '^[A-Z]{3}$'::text OR (event_type = ANY (ARRAY['payment_completed'::text, 'payment_reversed'::text])) AND (source_currency = ANY (ARRAY['UGX'::text, 'USD'::text])))`
- CHECK `accounting_source_events_source_precision_chk`: `CHECK (source_currency_minor_unit_exponent >= 0 AND source_currency_minor_unit_exponent <= 4 AND source_amount = round(source_amount, source_currency_minor_unit_exponent::integer))`
- CHECK `accounting_source_events_status_chk`: `CHECK (status = ANY (ARRAY['journal_created'::text, 'journal_posted'::text, 'requires_review'::text, 'voided'::text, 'no_journal_to_reverse'::text]))`
- CHECK `accounting_source_events_type_chk`: `CHECK (source_type = 'pesapal_transaction'::text)`
- FK `accounting_source_events_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `accounting_source_events_source_currency_catalog_fk`: `FOREIGN KEY (source_currency) REFERENCES accounting_currency_catalog(currency_code) ON DELETE RESTRICT`
- FK `accounting_source_events_transaction_fk`: `FOREIGN KEY (church_id, source_transaction_id) REFERENCES transactions(church_id, id) ON DELETE RESTRICT`
- PK `accounting_source_events_pkey`: `PRIMARY KEY (id)`
- UQ `accounting_source_events_church_id_id_uk`: `UNIQUE (church_id, id)`

**RLS policies**

- `accounting_source_events_financial_read` — SELECT; roles: authenticated

#### `public.church_financial_role_audit`

Audit history for financial role assignment and revocation. Client writes are prohibited.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `assignment_id` | `uuid` | NULL | — | — |
| `role_id` | `uuid` | NOT NULL | — | — |
| `target_user_id` | `uuid` | NULL | — | — |
| `actor_user_id` | `uuid` | NULL | — | — |
| `action` | `text` | NOT NULL | — | — |
| `reason` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `metadata` | `jsonb` | NOT NULL | `'{}'::jsonb` | — |

**Constraints**

- CHECK `church_financial_role_audit_action_chk`: `CHECK (action = ANY (ARRAY['assigned'::text, 'revoked'::text]))`
- CHECK `church_financial_role_audit_metadata_chk`: `CHECK (jsonb_typeof(metadata) = 'object'::text)`
- CHECK `church_financial_role_audit_reason_chk`: `CHECK (length(btrim(reason)) >= 10 AND length(btrim(reason)) <= 500)`
- FK `church_financial_role_audit_actor_fk`: `FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_financial_role_audit_assignment_fk`: `FOREIGN KEY (assignment_id) REFERENCES church_financial_user_roles(id) ON DELETE SET NULL`
- FK `church_financial_role_audit_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `church_financial_role_audit_role_fk`: `FOREIGN KEY (role_id) REFERENCES church_financial_roles(id) ON DELETE RESTRICT`
- FK `church_financial_role_audit_target_fk`: `FOREIGN KEY (target_user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `church_financial_role_audit_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `church_financial_role_audit_authorized_read` — SELECT; roles: authenticated

#### `public.church_financial_role_permissions`

Global mapping of standardized financial roles to permission keys. Changes require a reviewed database migration.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `role_id` | `uuid` | NOT NULL | — | — |
| `permission_key` | `text` | NOT NULL | — | — |
| `permission_description` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `church_financial_role_permissions_description_chk`: `CHECK (length(btrim(permission_description)) > 0)`
- CHECK `church_financial_role_permissions_key_chk`: `CHECK (permission_key ~ '^accounting\.[a-z0-9_.]+$'::text)`
- FK `church_financial_role_permissions_role_fk`: `FOREIGN KEY (role_id) REFERENCES church_financial_roles(id) ON DELETE RESTRICT`
- PK `church_financial_role_permissions_pkey`: `PRIMARY KEY (id)`
- UQ `church_financial_role_permissions_role_key_uk`: `UNIQUE (role_id, permission_key)`

**RLS policies**

- `church_financial_role_permissions_authenticated_read` — SELECT; roles: authenticated

#### `public.church_financial_roles`

Global catalogue of standardized financial roles. Church-specific membership is stored separately in church_financial_user_roles.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `role_code` | `text` | NOT NULL | — | — |
| `display_name` | `text` | NOT NULL | — | — |
| `description` | `text` | NOT NULL | — | — |
| `is_system_role` | `boolean` | NOT NULL | `true` | — |
| `is_active` | `boolean` | NOT NULL | `true` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `church_financial_roles_code_chk`: `CHECK (role_code ~ '^[a-z][a-z0-9_]*$'::text)`
- CHECK `church_financial_roles_description_chk`: `CHECK (length(btrim(description)) > 0)`
- CHECK `church_financial_roles_name_chk`: `CHECK (length(btrim(display_name)) > 0)`
- PK `church_financial_roles_pkey`: `PRIMARY KEY (id)`
- UQ `church_financial_roles_code_uk`: `UNIQUE (role_code)`

**RLS policies**

- `church_financial_roles_authenticated_read` — SELECT; roles: authenticated

#### `public.church_financial_user_roles`

Church-scoped financial role assignments. Client writes are prohibited; assign and revoke through secure RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NULL | — | — |
| `role_id` | `uuid` | NOT NULL | — | — |
| `granted_by` | `uuid` | NULL | — | — |
| `grant_reason` | `text` | NOT NULL | — | — |
| `granted_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `revoked_at` | `timestamp with time zone` | NULL | — | — |
| `revoked_by` | `uuid` | NULL | — | — |
| `revocation_reason` | `text` | NULL | — | — |

**Constraints**

- CHECK `church_financial_user_roles_active_user_chk`: `CHECK (revoked_at IS NOT NULL OR user_id IS NOT NULL)`
- CHECK `church_financial_user_roles_grant_reason_chk`: `CHECK (length(btrim(grant_reason)) >= 10 AND length(btrim(grant_reason)) <= 500)`
- CHECK `church_financial_user_roles_revocation_chk`: `CHECK (revoked_at IS NULL AND revoked_by IS NULL AND revocation_reason IS NULL OR revoked_at IS NOT NULL AND length(btrim(COALESCE(revocation_reason, ''::text))) >= 10 AND length(btrim(COALESCE(revocation_reason, ''::text))) <= 500)`
- FK `church_financial_user_roles_church_fk`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `church_financial_user_roles_granted_by_fk`: `FOREIGN KEY (granted_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_financial_user_roles_revoked_by_fk`: `FOREIGN KEY (revoked_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_financial_user_roles_role_fk`: `FOREIGN KEY (role_id) REFERENCES church_financial_roles(id) ON DELETE RESTRICT`
- FK `church_financial_user_roles_user_fk`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE SET NULL`
- PK `church_financial_user_roles_pkey`: `PRIMARY KEY (id)`
- UQ `church_financial_user_roles_church_id_id_uk`: `UNIQUE (church_id, id)`

**RLS policies**

- `church_financial_user_roles_self_or_manager_read` — SELECT; roles: authenticated

### Church attendance and service schedules

#### `private.church_attendance_audit_log`

Append-only history of attendance administration and manual corrections.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `bigint` | NOT NULL | — | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `session_id` | `uuid` | NULL | — | — |
| `record_id` | `uuid` | NULL | — | — |
| `target_profile_id` | `uuid` | NULL | — | — |
| `actor_user_id` | `uuid` | NULL | — | — |
| `action` | `text` | NOT NULL | — | — |
| `previous_value` | `jsonb` | NULL | — | — |
| `new_value` | `jsonb` | NULL | — | — |
| `reason` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `church_attendance_audit_log_action_check`: `CHECK (action = ANY (ARRAY['schedule_created'::text, 'session_opened'::text, 'session_closed'::text, 'session_cancelled'::text, 'attendance_marked'::text, 'attendance_corrected'::text, 'visitor_count_changed'::text, 'checkin_code_issued'::text]))`
- FK `church_attendance_audit_log_actor_user_id_fkey`: `FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_attendance_audit_log_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `church_attendance_audit_log_record_id_fkey`: `FOREIGN KEY (record_id) REFERENCES private.church_attendance_records(id) ON DELETE RESTRICT`
- FK `church_attendance_audit_log_session_id_fkey`: `FOREIGN KEY (session_id) REFERENCES private.church_attendance_sessions(id) ON DELETE RESTRICT`
- FK `church_attendance_audit_log_target_profile_id_fkey`: `FOREIGN KEY (target_profile_id) REFERENCES profiles(id) ON DELETE SET NULL`
- PK `church_attendance_audit_log_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.church_attendance_records`

Private member attendance records. Visitor attendance is stored as an aggregate count without collecting visitor PII.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `session_id` | `uuid` | NOT NULL | — | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `profile_id` | `uuid` | NULL | — | — |
| `attendance_status` | `text` | NOT NULL | — | — |
| `checkin_method` | `text` | NOT NULL | `'manual'::text` | — |
| `marked_by` | `uuid` | NULL | — | — |
| `marked_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `church_attendance_records_attendance_status_check`: `CHECK (attendance_status = ANY (ARRAY['present'::text, 'late'::text, 'excused'::text, 'absent'::text]))`
- CHECK `church_attendance_records_checkin_method_check`: `CHECK (checkin_method = ANY (ARRAY['manual'::text, 'qr'::text]))`
- FK `church_attendance_records_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `church_attendance_records_marked_by_fkey`: `FOREIGN KEY (marked_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_attendance_records_profile_id_fkey`: `FOREIGN KEY (profile_id) REFERENCES profiles(id) ON DELETE SET NULL`
- FK `church_attendance_records_session_id_fkey`: `FOREIGN KEY (session_id) REFERENCES private.church_attendance_sessions(id) ON DELETE RESTRICT`
- PK `church_attendance_records_pkey`: `PRIMARY KEY (id)`
- UQ `church_attendance_records_session_profile_uidx`: `UNIQUE (session_id, profile_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.church_attendance_schedules`

Recurring local-time schedules for church services and small-group meetings.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `group_id` | `uuid` | NULL | — | — |
| `session_type` | `text` | NOT NULL | — | — |
| `title` | `text` | NOT NULL | — | — |
| `location` | `text` | NULL | — | — |
| `time_zone` | `text` | NOT NULL | — | — |
| `day_of_week` | `smallint` | NOT NULL | — | — |
| `local_start_time` | `time without time zone` | NOT NULL | — | — |
| `duration_minutes` | `smallint` | NOT NULL | `120` | — |
| `recurrence_interval_weeks` | `smallint` | NOT NULL | `1` | — |
| `starts_on` | `date` | NOT NULL | — | — |
| `ends_on` | `date` | NULL | — | — |
| `is_active` | `boolean` | NOT NULL | `true` | — |
| `created_by` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `church_attendance_schedule_dates_chk`: `CHECK (ends_on IS NULL OR ends_on >= starts_on)`
- CHECK `church_attendance_schedule_type_group_chk`: `CHECK (session_type = 'church_service'::text AND group_id IS NULL OR session_type = 'small_group'::text AND group_id IS NOT NULL)`
- CHECK `church_attendance_schedules_day_of_week_check`: `CHECK (day_of_week >= 0 AND day_of_week <= 6)`
- CHECK `church_attendance_schedules_duration_minutes_check`: `CHECK (duration_minutes >= 15 AND duration_minutes <= 480)`
- CHECK `church_attendance_schedules_recurrence_interval_weeks_check`: `CHECK (recurrence_interval_weeks >= 1 AND recurrence_interval_weeks <= 4)`
- CHECK `church_attendance_schedules_session_type_check`: `CHECK (session_type = ANY (ARRAY['church_service'::text, 'small_group'::text]))`
- CHECK `church_attendance_schedules_title_check`: `CHECK (length(btrim(title)) >= 2 AND length(btrim(title)) <= 140)`
- FK `church_attendance_schedules_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- FK `church_attendance_schedules_created_by_fkey`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_attendance_schedules_group_id_fkey`: `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE`
- PK `church_attendance_schedules_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.church_attendance_sessions`

Materialized service/group meeting occurrences. Separate from public.events and event ticket admission.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `schedule_id` | `uuid` | NULL | — | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `group_id` | `uuid` | NULL | — | — |
| `session_type` | `text` | NOT NULL | — | — |
| `title` | `text` | NOT NULL | — | — |
| `location` | `text` | NULL | — | — |
| `starts_at` | `timestamp with time zone` | NOT NULL | — | — |
| `ends_at` | `timestamp with time zone` | NOT NULL | — | — |
| `checkin_opens_at` | `timestamp with time zone` | NOT NULL | — | — |
| `checkin_closes_at` | `timestamp with time zone` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'scheduled'::text` | — |
| `visitor_count` | `integer` | NOT NULL | `0` | — |
| `checkin_code_hash` | `text` | NULL | — | — |
| `checkin_code_expires_at` | `timestamp with time zone` | NULL | — | — |
| `created_by` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `church_attendance_session_times_chk`: `CHECK (ends_at > starts_at AND checkin_opens_at < checkin_closes_at AND checkin_closes_at >= ends_at)`
- CHECK `church_attendance_session_type_group_chk`: `CHECK (session_type = 'church_service'::text AND group_id IS NULL OR session_type = 'small_group'::text AND group_id IS NOT NULL)`
- CHECK `church_attendance_sessions_session_type_check`: `CHECK (session_type = ANY (ARRAY['church_service'::text, 'small_group'::text]))`
- CHECK `church_attendance_sessions_status_check`: `CHECK (status = ANY (ARRAY['scheduled'::text, 'open'::text, 'closed'::text, 'cancelled'::text]))`
- CHECK `church_attendance_sessions_title_check`: `CHECK (length(btrim(title)) >= 2 AND length(btrim(title)) <= 140)`
- CHECK `church_attendance_sessions_visitor_count_check`: `CHECK (visitor_count >= 0 AND visitor_count <= 10000)`
- FK `church_attendance_sessions_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `church_attendance_sessions_created_by_fkey`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_attendance_sessions_group_id_fkey`: `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE RESTRICT`
- FK `church_attendance_sessions_schedule_id_fkey`: `FOREIGN KEY (schedule_id) REFERENCES private.church_attendance_schedules(id) ON DELETE RESTRICT`
- PK `church_attendance_sessions_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

### Church content, media and community

#### `public.business_directory`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `business_name` | `text` | NOT NULL | — | — |
| `category` | `text` | NOT NULL | — | — |
| `description` | `text` | NULL | — | — |
| `phone` | `text` | NULL | — | — |
| `email` | `text` | NULL | — | — |
| `website_url` | `text` | NULL | — | — |
| `is_approved` | `boolean` | NULL | `false` | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `status` | `text` | NULL | `'pending'::text` | — |
| `updated_at` | `timestamp with time zone` | NULL | `now()` | — |

**Constraints**

- FK `business_directory_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `business_directory_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `business_directory_delete_own` — DELETE; roles: authenticated
- `business_directory_insert_own_pending` — INSERT; roles: authenticated
- `business_directory_select_authorized` — SELECT; roles: authenticated

#### `public.business_proposals`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NULL | — | — |
| `title` | `text` | NULL | — | — |
| `description` | `text` | NULL | — | — |
| `contact` | `text` | NULL | — | — |
| `phone` | `text` | NULL | — | — |
| `status` | `text` | NULL | `'pending'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- PK `business_proposals_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.community_needs`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `category` | `text` | NOT NULL | — | — |
| `title` | `text` | NOT NULL | — | — |
| `description` | `text` | NOT NULL | — | — |
| `contact_info` | `text` | NULL | — | — |
| `status` | `text` | NULL | `'open'::text` | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `church_id` | `uuid` | NULL | — | — |

**Constraints**

- FK `community_needs_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `community_needs_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `community_needs_insert_own_church` — INSERT; roles: authenticated
- `community_needs_select_authorized` — SELECT; roles: authenticated
- `community_needs_update_own` — UPDATE; roles: authenticated

#### `public.gallery_images`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `image_url` | `text` | NOT NULL | — | — |
| `caption` | `text` | NULL | — | — |
| `church_id` | `uuid` | NULL | — | — |
| `uploaded_by` | `uuid` | NULL | — | — |
| `uploader_name` | `text` | NULL | — | — |

**Constraints**

- PK `gallery_images_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `gallery_images_authenticated_insert_managed` — INSERT; roles: authenticated
- `gallery_images_authenticated_read_managed` — SELECT; roles: authenticated
- `gallery_images_public_read_approved` — SELECT; roles: anon, authenticated

#### `public.important_document_groups`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `document_id` | `uuid` | NOT NULL | — | — |
| `group_id` | `uuid` | NOT NULL | — | — |

**Constraints**

- FK `important_document_groups_document_id_fkey`: `FOREIGN KEY (document_id) REFERENCES important_documents(id) ON DELETE CASCADE`
- FK `important_document_groups_group_id_fkey`: `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE`
- PK `important_document_groups_pkey`: `PRIMARY KEY (document_id, group_id)`

**RLS policies**

- `important_document_groups_admin_select` — SELECT; roles: authenticated

#### `public.important_document_members`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `document_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |

**Constraints**

- FK `important_document_members_document_id_fkey`: `FOREIGN KEY (document_id) REFERENCES important_documents(id) ON DELETE CASCADE`
- FK `important_document_members_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `important_document_members_pkey`: `PRIMARY KEY (document_id, user_id)`

**RLS policies**

- `important_document_members_admin_select` — SELECT; roles: authenticated

#### `public.important_documents`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `title` | `text` | NOT NULL | — | — |
| `description` | `text` | NULL | — | — |
| `file_url` | `text` | NULL | — | — |
| `uploaded_by` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `file_path` | `text` | NOT NULL | — | — |
| `audience_all_members` | `boolean` | NOT NULL | `false` | — |
| `audience_leadership` | `boolean` | NOT NULL | `false` | — |
| `is_published` | `boolean` | NOT NULL | `false` | — |

**Constraints**

- CHECK `important_documents_file_path_scope_check`: `CHECK (file_path ~~ (((church_id::text || '/'::text) || id::text) || '/%'::text))`
- FK `important_documents_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- FK `important_documents_uploaded_by_fkey`: `FOREIGN KEY (uploaded_by) REFERENCES auth.users(id)`
- PK `important_documents_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `important_documents_delete_church_admin` — DELETE; roles: authenticated
- `important_documents_insert_church_admin` — INSERT; roles: authenticated
- `important_documents_select_eligible` — SELECT; roles: authenticated

#### `public.programmes`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 4.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NULL | — | — |
| `title` | `text` | NOT NULL | — | — |
| `programme_date` | `timestamp with time zone` | NULL | — | — |
| `description` | `text` | NULL | — | — |
| `start_time` | `time without time zone` | NULL | — | — |
| `bible_link` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `day_of_week` | `text` | NULL | `'Every Sunday'::text` | — |
| `end_time` | `text` | NULL | — | — |
| `schedule_text` | `text` | NULL | — | — |
| `location` | `text` | NULL | — | — |
| `venue` | `text` | NULL | — | — |

**Constraints**

- FK `programmes_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- PK `programmes_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `programmes_authenticated_delete_managed` — DELETE; roles: authenticated
- `programmes_authenticated_insert_managed` — INSERT; roles: authenticated
- `programmes_authenticated_read_managed` — SELECT; roles: authenticated
- `programmes_public_read_approved` — SELECT; roles: anon, authenticated

### Church identity, onboarding and leadership

#### `private.church_request_followup_log`

Private operational follow-up audit for consented new-believer and prayer-guidance connection assignments. Never store confidential prayer/counselling narratives here.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `assignment_id` | `uuid` | NOT NULL | — | — |
| `request_type` | `text` | NOT NULL | — | — |
| `request_id` | `uuid` | NOT NULL | — | — |
| `actor_profile_id` | `uuid` | NULL | — | — |
| `action_type` | `text` | NOT NULL | — | — |
| `contact_method` | `text` | NULL | — | — |
| `outcome` | `text` | NULL | — | — |
| `next_follow_up_at` | `timestamp with time zone` | NULL | — | — |
| `operational_note` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `church_request_followup_log_action_type_check`: `CHECK (action_type = ANY (ARRAY['follow_up_scheduled'::text, 'contact_attempted'::text, 'contacted'::text, 'meeting_scheduled'::text, 'referred'::text, 'completed'::text, 'declined'::text]))`
- CHECK `church_request_followup_log_contact_method_check`: `CHECK (contact_method IS NULL OR (contact_method = ANY (ARRAY['phone'::text, 'email'::text, 'in_person'::text, 'message'::text, 'other'::text])))`
- CHECK `church_request_followup_log_operational_note_check`: `CHECK (operational_note IS NULL OR length(operational_note) <= 500)`
- CHECK `church_request_followup_log_outcome_check`: `CHECK (outcome IS NULL OR (outcome = ANY (ARRAY['awaiting_contact'::text, 'attempted_no_answer'::text, 'contacted'::text, 'meeting_scheduled'::text, 'referred'::text, 'follow_up_required'::text, 'completed'::text, 'declined'::text, 'invalid_contact'::text, 'not_interested'::text])))`
- CHECK `church_request_followup_log_request_type_check`: `CHECK (request_type = ANY (ARRAY['new_believer'::text, 'prayer_guidance'::text]))`
- FK `church_request_followup_log_actor_profile_id_fkey`: `FOREIGN KEY (actor_profile_id) REFERENCES profiles(id) ON DELETE SET NULL`
- FK `church_request_followup_log_assignment_id_fkey`: `FOREIGN KEY (assignment_id) REFERENCES church_request_assignments(id) ON DELETE CASCADE`
- FK `church_request_followup_log_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- PK `church_request_followup_log_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.church_application_documents`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `applicant_user_id` | `uuid` | NULL | — | — |
| `storage_path` | `text` | NOT NULL | — | — |
| `original_filename` | `text` | NOT NULL | — | — |
| `document_type` | `text` | NOT NULL | — | — |
| `content_type` | `text` | NOT NULL | — | — |
| `file_size_bytes` | `integer` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `church_application_documents_content_type_check`: `CHECK (content_type = ANY (ARRAY['application/pdf'::text, 'image/jpeg'::text, 'image/png'::text, 'image/webp'::text]))`
- CHECK `church_application_documents_document_type_check`: `CHECK (document_type = ANY (ARRAY['registration_certificate'::text, 'authorization_letter'::text, 'other'::text]))`
- CHECK `church_application_documents_file_size_bytes_check`: `CHECK (file_size_bytes >= 1 AND file_size_bytes <= 5242880)`
- FK `church_application_documents_applicant_user_id_fkey`: `FOREIGN KEY (applicant_user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_application_documents_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- PK `church_application_documents_pkey`: `PRIMARY KEY (id)`
- UQ `church_application_documents_storage_path_key`: `UNIQUE (storage_path)`

**RLS policies**

- `church_application_documents_read_owner_or_platform_admin` — SELECT; roles: authenticated

#### `public.church_application_status_history`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `applicant_user_id` | `uuid` | NULL | — | — |
| `actor_user_id` | `uuid` | NULL | — | — |
| `event_type` | `text` | NOT NULL | — | — |
| `previous_status` | `text` | NULL | — | — |
| `new_status` | `text` | NULL | — | — |
| `previous_feedback` | `text` | NULL | — | — |
| `new_feedback` | `text` | NULL | — | — |
| `occurred_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `church_application_status_history_event_type_check`: `CHECK (event_type = ANY (ARRAY['application_submitted'::text, 'changes_requested'::text, 'application_rejected'::text, 'application_approved'::text, 'resubmitted_after_changes'::text, 'reapplied_after_rejection'::text, 'application_feedback_updated'::text, 'application_status_updated'::text]))`
- FK `church_application_status_history_actor_user_id_fkey`: `FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_application_status_history_applicant_user_id_fkey`: `FOREIGN KEY (applicant_user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_application_status_history_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- PK `church_application_status_history_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `church_application_status_history_read_own_or_platform_admin` — SELECT; roles: authenticated

#### `public.church_document_leaders`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `church_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `assigned_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `assigned_by` | `uuid` | NULL | — | — |

**Constraints**

- FK `church_document_leaders_assigned_by_fkey`: `FOREIGN KEY (assigned_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `church_document_leaders_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- FK `church_document_leaders_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `church_document_leaders_pkey`: `PRIMARY KEY (church_id, user_id)`

**RLS policies**

- `church_document_leaders_admin_select` — SELECT; roles: authenticated

#### `public.church_join_requests`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `full_name` | `text` | NULL | — | — |
| `phone` | `text` | NULL | — | — |
| `email` | `text` | NULL | — | — |
| `user_email` | `text` | NULL | — | — |
| `church_id` | `uuid` | NULL | — | — |
| `status` | `text` | NULL | `'pending'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `church_name` | `text` | NULL | — | — |
| `prayer_request` | `text` | NULL | — | — |

**Constraints**

- PK `church_join_requests_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.church_leaders`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 4.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `name` | `text` | NOT NULL | — | — |
| `role` | `text` | NOT NULL | — | — |
| `bio` | `text` | NULL | — | — |
| `image_url` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `profile_id` | `uuid` | NULL | — | Internal link to an appointed Pastor or Deacon account; not available to anonymous public queries. |

**Constraints**

- FK `church_leaders_profile_id_fkey`: `FOREIGN KEY (profile_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `church_leaders_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `church_leaders_authenticated_delete_managed` — DELETE; roles: authenticated
- `church_leaders_authenticated_insert_managed` — INSERT; roles: authenticated
- `church_leaders_authenticated_read_managed` — SELECT; roles: authenticated
- `church_leaders_public_read_approved` — SELECT; roles: anon, authenticated

#### `public.church_profiles`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `name` | `text` | NOT NULL | — | — |
| `description` | `text` | NULL | — | — |
| `logo_url` | `text` | NULL | — | — |
| `banner_url` | `text` | NULL | — | — |
| `pesapal_payment_link` | `text` | NULL | — | — |
| `bank_name` | `text` | NULL | — | — |
| `account_name` | `text` | NULL | — | — |
| `account_number` | `text` | NULL | — | — |
| `momo_provider` | `text` | NULL | — | — |
| `momo_number` | `text` | NULL | — | — |
| `momo_registered_name` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- PK `church_profiles_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.church_request_action_history`

Append-only metadata history for Pastor/Deacon church request assignments and approval decisions. It deliberately excludes request body, prayer text, counseling reasons and contact details.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `assignment_id` | `uuid` | NULL | — | — |
| `request_type` | `text` | NOT NULL | — | — |
| `request_id` | `uuid` | NOT NULL | — | — |
| `recipient_profile_id` | `uuid` | NOT NULL | — | — |
| `actor_profile_id` | `uuid` | NULL | — | — |
| `actor_role` | `text` | NULL | — | — |
| `action_type` | `text` | NOT NULL | — | — |
| `previous_assignment_status` | `text` | NULL | — | — |
| `new_assignment_status` | `text` | NULL | — | — |
| `previous_request_status` | `text` | NULL | — | — |
| `new_request_status` | `text` | NULL | — | — |
| `occurred_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `metadata` | `jsonb` | NOT NULL | `'{}'::jsonb` | Non-content event metadata only. Do not store prayer text, counseling details, requester contact data or other confidential request content here. |

**Constraints**

- CHECK `church_request_action_history_action_type_check`: `CHECK (action_type = ANY (ARRAY['assigned'::text, 'marked_contacted'::text, 'assignment_archived'::text, 'assignment_removed'::text, 'approved'::text, 'declined'::text, 'request_status_changed'::text, 'legacy_state_imported'::text]))`
- CHECK `church_request_action_history_metadata_check`: `CHECK (jsonb_typeof(metadata) = 'object'::text)`
- CHECK `church_request_action_history_request_type_check`: `CHECK (request_type = ANY (ARRAY['new_believer'::text, 'prayer_guidance'::text, 'prayer_request'::text, 'counseling'::text]))`
- FK `church_request_action_history_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- PK `church_request_action_history_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.church_request_assignments`

Snapshot of the Pastor/Deacon recipients assigned when an individual church request was created.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `request_type` | `text` | NOT NULL | — | — |
| `request_id` | `uuid` | NOT NULL | — | — |
| `recipient_profile_id` | `uuid` | NOT NULL | — | — |
| `assignment_status` | `text` | NOT NULL | `'assigned'::text` | — |
| `assigned_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `next_follow_up_at` | `timestamp with time zone` | NULL | — | — |
| `last_contact_at` | `timestamp with time zone` | NULL | — | — |
| `follow_up_outcome` | `text` | NULL | — | — |

**Constraints**

- CHECK `church_request_assignments_assignment_status_check`: `CHECK (assignment_status = ANY (ARRAY['assigned'::text, 'contacted'::text, 'closed'::text]))`
- CHECK `church_request_assignments_follow_up_outcome_check`: `CHECK (follow_up_outcome IS NULL OR (follow_up_outcome = ANY (ARRAY['awaiting_contact'::text, 'attempted_no_answer'::text, 'contacted'::text, 'meeting_scheduled'::text, 'referred'::text, 'follow_up_required'::text, 'completed'::text, 'declined'::text, 'invalid_contact'::text, 'not_interested'::text])))`
- CHECK `church_request_assignments_request_type_check`: `CHECK (request_type = ANY (ARRAY['new_believer'::text, 'prayer_guidance'::text, 'prayer_request'::text, 'counseling'::text]))`
- FK `church_request_assignments_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- FK `church_request_assignments_recipient_profile_id_fkey`: `FOREIGN KEY (recipient_profile_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `church_request_assignments_pkey`: `PRIMARY KEY (id)`
- UQ `church_request_assignments_church_id_request_type_request_i_key`: `UNIQUE (church_id, request_type, request_id, recipient_profile_id)`

**RLS policies**

- `church_request_assignments_assigned_or_admin_read` — SELECT; roles: authenticated

#### `public.church_request_route_audit`

Audit history for Church Admin changes to Pastor/Deacon request routing.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `request_type` | `text` | NOT NULL | — | — |
| `recipient_profile_id` | `uuid` | NOT NULL | — | — |
| `action` | `text` | NOT NULL | — | — |
| `actor_id` | `uuid` | NOT NULL | — | — |
| `occurred_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `church_request_route_audit_action_check`: `CHECK (action = ANY (ARRAY['assigned'::text, 'removed'::text]))`
- CHECK `church_request_route_audit_request_type_check`: `CHECK (request_type = ANY (ARRAY['new_believer'::text, 'prayer_guidance'::text, 'prayer_request'::text, 'counseling'::text]))`
- FK `church_request_route_audit_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- PK `church_request_route_audit_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `church_request_route_audit_admin_read` — SELECT; roles: authenticated

#### `public.church_request_routes`

Church Admin-managed Pastor/Deacon routing for public church connection, prayer, and counseling requests. No user role is inferred from public church_leaders cards.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `request_type` | `text` | NOT NULL | — | — |
| `recipient_profile_id` | `uuid` | NOT NULL | — | — |
| `is_active` | `boolean` | NOT NULL | `true` | — |
| `created_by` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `church_request_routes_request_type_check`: `CHECK (request_type = ANY (ARRAY['new_believer'::text, 'prayer_guidance'::text, 'prayer_request'::text, 'counseling'::text]))`
- FK `church_request_routes_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- FK `church_request_routes_created_by_fkey`: `FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE RESTRICT`
- FK `church_request_routes_recipient_profile_id_fkey`: `FOREIGN KEY (recipient_profile_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `church_request_routes_pkey`: `PRIMARY KEY (id)`
- UQ `church_request_routes_church_id_request_type_recipient_prof_key`: `UNIQUE (church_id, request_type, recipient_profile_id)`

**RLS policies**

- `church_request_routes_admin_read` — SELECT; roles: authenticated

#### `public.churches`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `name` | `text` | NOT NULL | — | — |
| `location` | `text` | NULL | — | — |
| `description` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `timezone('utc'::text, now())` | — |
| `latitude` | `numeric(9,6)` | NULL | — | — |
| `longitude` | `numeric(9,6)` | NULL | — | — |
| `join_code` | `text` | NULL | — | — |
| `address` | `text` | NULL | — | — |
| `logo_url` | `text` | NULL | — | — |
| `code` | `text` | NULL | — | — |
| `trial_ends_at` | `timestamp with time zone` | NULL | `(now() + '6 mons'::interval)` | — |
| `subscription_status` | `text` | NULL | `'trial'::text` | — |
| `pesapal_consumer_key` | `text` | NULL | — | — |
| `pesapal_consumer_secret` | `text` | NULL | — | — |
| `pesapal_ipn_id` | `text` | NULL | — | — |
| `pesapal_env` | `character varying(10)` | NULL | `'sandbox'::character varying` | — |
| `live_stream_id` | `text` | NULL | — | — |
| `is_live` | `boolean` | NULL | `false` | — |
| `status` | `text` | NULL | `'pending'::text` | — |
| `admin_feedback` | `text` | NULL | — | — |
| `applicant_user_id` | `uuid` | NULL | — | — |
| `global_fellowship_enabled` | `boolean` | NOT NULL | `false` | — |
| `country_code` | `text` | NULL | — | — |
| `billing_currency` | `text` | NOT NULL | `'UGX'::text` | — |
| `last_submitted_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `churches_billing_currency_check`: `CHECK (billing_currency = ANY (ARRAY['UGX'::text, 'KES'::text, 'TZS'::text, 'USD'::text]))`
- CHECK `churches_country_code_format_check`: `CHECK (country_code IS NULL OR country_code ~ '^[A-Z]{2}$'::text)`
- CHECK `churches_country_currency_match_check`: `CHECK (billing_currency IS NOT NULL AND
CASE
    WHEN country_code IS NULL THEN billing_currency = 'UGX'::text
    WHEN country_code = 'UG'::text THEN billing_currency = 'UGX'::text
    WHEN country_code = 'KE'::text THEN billing_currency = 'KES'::text
    WHEN country_code = 'TZ'::text THEN billing_currency = 'TZS'::text
    ELSE country_code ~ '^[A-Z]{2}$'::text AND billing_currency = 'USD'::text
END)`
- FK `churches_applicant_user_id_fkey`: `FOREIGN KEY (applicant_user_id) REFERENCES profiles(id) ON DELETE SET NULL`
- PK `churches_pkey`: `PRIMARY KEY (id)`
- UQ `churches_code_key`: `UNIQUE (code)`
- UQ `churches_join_code_key`: `UNIQUE (join_code)`

**RLS policies**

- `churches_public_directory_anon_read` — SELECT; roles: anon
- `churches_public_directory_authenticated_read` — SELECT; roles: authenticated

#### `public.join_church_requests`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `full_name` | `text` | NULL | — | — |
| `email` | `text` | NULL | — | — |
| `phone` | `text` | NULL | — | — |
| `address` | `text` | NULL | — | — |
| `notes` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- PK `join_church_requests_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.join_requests`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `name` | `text` | NOT NULL | — | — |
| `contact_info` | `text` | NULL | — | — |
| `details` | `text` | NULL | — | — |
| `status` | `text` | NOT NULL | `'pending'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- FK `join_requests_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES church_profiles(id) ON DELETE CASCADE`
- PK `join_requests_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.public_church_requests`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `full_name` | `text` | NULL | — | — |
| `name` | `text` | NULL | — | — |
| `phone` | `text` | NULL | — | — |
| `phone_number` | `text` | NULL | — | — |
| `email` | `text` | NULL | — | — |
| `church_name` | `text` | NULL | — | — |
| `status` | `text` | NULL | `'pending'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- PK `public_church_requests_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

### Events, ticket orders and admission

#### `private.event_checkins`

Private append-only record of successful event admissions. One row per event registration.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `event_id` | `uuid` | NOT NULL | — | — |
| `event_registration_id` | `uuid` | NOT NULL | — | — |
| `event_ticket_order_id` | `uuid` | NULL | — | — |
| `ticket_reference` | `text` | NOT NULL | — | — |
| `admission_type` | `text` | NOT NULL | — | — |
| `checked_in_by` | `uuid` | NOT NULL | — | — |
| `checked_in_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `event_checkins_admission_order_chk`: `CHECK (admission_type = 'paid_ticket'::text AND event_ticket_order_id IS NOT NULL OR admission_type = 'free_coupon'::text AND event_ticket_order_id IS NULL)`
- CHECK `event_checkins_admission_type_check`: `CHECK (admission_type = ANY (ARRAY['paid_ticket'::text, 'free_coupon'::text]))`
- CHECK `event_checkins_ticket_reference_check`: `CHECK (btrim(ticket_reference) <> ''::text)`
- FK `event_checkins_checked_in_by_fkey`: `FOREIGN KEY (checked_in_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `event_checkins_event_id_fkey`: `FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE RESTRICT`
- FK `event_checkins_event_registration_id_fkey`: `FOREIGN KEY (event_registration_id) REFERENCES event_registrations(id) ON DELETE RESTRICT`
- FK `event_checkins_event_ticket_order_id_fkey`: `FOREIGN KEY (event_ticket_order_id) REFERENCES event_ticket_orders(id) ON DELETE RESTRICT`
- PK `event_checkins_pkey`: `PRIMARY KEY (id)`
- UQ `event_checkins_event_registration_id_key`: `UNIQUE (event_registration_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.event_attendees`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `uuid_generate_v4()` | — |
| `event_id` | `uuid` | NULL | — | — |
| `user_id` | `uuid` | NULL | — | — |
| `user_email` | `text` | NOT NULL | — | — |
| `status` | `character varying(20)` | NULL | `'registered'::character varying` | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NULL | `now()` | — |
| `event_ticket_order_id` | `uuid` | NULL | — | Links a paid event attendee projection to its authoritative event_ticket_orders row. NULL for existing non-ticket entries. |

**Constraints**

- FK `event_attendees_event_id_fkey`: `FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE CASCADE`
- FK `event_attendees_event_ticket_order_id_fkey`: `FOREIGN KEY (event_ticket_order_id) REFERENCES event_ticket_orders(id) ON DELETE RESTRICT`
- FK `event_attendees_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `event_attendees_pkey`: `PRIMARY KEY (id)`
- UQ `event_attendees_event_id_user_id_key`: `UNIQUE (event_id, user_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.event_invitations`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `event_id` | `uuid` | NULL | — | — |
| `member_id` | `uuid` | NULL | — | — |
| `status` | `text` | NULL | `'invited'::text` | — |

**Constraints**

- FK `event_invitations_event_id_fkey`: `FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE CASCADE`
- FK `event_invitations_member_id_fkey`: `FOREIGN KEY (member_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `event_invitations_pkey`: `PRIMARY KEY (id)`
- UQ `event_invitations_event_id_member_id_key`: `UNIQUE (event_id, member_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.event_registrations`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `event_id` | `uuid` | NOT NULL | — | — |
| `profile_id` | `uuid` | NOT NULL | — | — |
| `registered_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `amount_paid` | `numeric` | NULL | `0.00` | — |
| `coupon_number` | `text` | NULL | — | — |
| `is_free` | `boolean` | NULL | `false` | — |
| `attendee_name` | `text` | NULL | — | — |
| `attendee_email` | `text` | NULL | — | — |
| `photo_url` | `text` | NULL | — | — |
| `user_id` | `uuid` | NULL | — | — |
| `event_ticket_order_id` | `uuid` | NULL | — | Links a paid event registration to its authoritative event_ticket_orders row. NULL for existing free registrations and non-ticket entries. |

**Constraints**

- FK `event_registrations_event_id_fkey`: `FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE CASCADE`
- FK `event_registrations_event_ticket_order_id_fkey`: `FOREIGN KEY (event_ticket_order_id) REFERENCES event_ticket_orders(id) ON DELETE RESTRICT`
- FK `event_registrations_profile_id_fkey`: `FOREIGN KEY (profile_id) REFERENCES profiles(id) ON DELETE CASCADE`
- FK `event_registrations_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id)`
- PK `event_registrations_pkey`: `PRIMARY KEY (id)`
- UQ `event_registrations_event_id_profile_id_key`: `UNIQUE (event_id, profile_id)`

**RLS policies**

- `event_registrations_delete_own_or_managed` — DELETE; roles: authenticated
- `event_registrations_insert_own` — INSERT; roles: authenticated
- `event_registrations_read_own_or_managed` — SELECT; roles: authenticated

#### `public.event_rsvps`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `event_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- FK `event_rsvps_event_id_fkey`: `FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE CASCADE`
- FK `event_rsvps_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `event_rsvps_pkey`: `PRIMARY KEY (id)`
- UQ `unique_user_event_rsvp`: `UNIQUE (user_id, event_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.event_ticket_delivery_confirmations`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `event_id` | `uuid` | NOT NULL | — | — |
| `confirmed_by` | `uuid` | NOT NULL | — | — |
| `confirmed_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `reason` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `event_ticket_delivery_confirmations_reason_chk`: `CHECK (length(btrim(reason)) >= 10 AND length(btrim(reason)) <= 500)`
- FK `event_ticket_delivery_confirmations_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `event_ticket_delivery_confirmations_confirmed_by_fkey`: `FOREIGN KEY (confirmed_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `event_ticket_delivery_confirmations_event_id_fkey`: `FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE RESTRICT`
- PK `event_ticket_delivery_confirmations_pkey`: `PRIMARY KEY (id)`
- UQ `event_ticket_delivery_confirmations_church_event_uk`: `UNIQUE (church_id, event_id)`
- UQ `event_ticket_delivery_confirmations_event_id_key`: `UNIQUE (event_id)`

**RLS policies**

- `event_ticket_delivery_confirmations_manager_or_finance_read` — SELECT; roles: authenticated

#### `public.event_ticket_orders`

Auditable event-ticket checkout attempts. Payment confirmation and ticket fulfillment are tracked separately.

**RLS:** Enabled; **FORCE RLS:** Yes; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `event_id` | `uuid` | NOT NULL | — | — |
| `buyer_user_id` | `uuid` | NOT NULL | — | — |
| `merchant_reference` | `text` | NOT NULL | — | — |
| `transaction_id` | `uuid` | NULL | — | Links to the corresponding transactions row once the Pesapal transaction has been created. |
| `amount` | `numeric(20,4)` | NOT NULL | — | — |
| `currency_code` | `text` | NOT NULL | — | — |
| `payment_status` | `text` | NOT NULL | `'PENDING'::text` | Payment lifecycle; COMPLETED remains completed even if subsequent ticket fulfillment fails. |
| `ticket_status` | `text` | NOT NULL | `'NOT_ISSUED'::text` | Ticket lifecycle, deliberately separate from payment_status. |
| `expires_at` | `timestamp with time zone` | NOT NULL | `(clock_timestamp() + '00:30:00'::interval)` | — |
| `payment_completed_at` | `timestamp with time zone` | NULL | — | — |
| `ticket_issued_at` | `timestamp with time zone` | NULL | — | — |
| `ticket_revoked_at` | `timestamp with time zone` | NULL | — | — |
| `payment_failure_reason` | `text` | NULL | — | — |
| `fulfillment_error` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `pesapal_redirect_url` | `text` | NULL | — | Validated HTTPS Pesapal redirect URL for resuming the same pending checkout attempt. |
| `pesapal_submission_started_at` | `timestamp with time zone` | NULL | — | Set immediately before submitting the order to Pesapal; prevents a second provider submission after an uncertain network outcome. |
| `pesapal_submitted_at` | `timestamp with time zone` | NULL | — | Timestamp when the checkout endpoint successfully received and saved a Pesapal order response. |
| `currency_minor_unit_exponent` | `smallint` | NOT NULL | — | — |

**Constraints**

- CHECK `event_ticket_orders_amount_positive_finite_chk`: `CHECK (amount > 0::numeric AND (amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))`
- CHECK `event_ticket_orders_completion_timestamp_chk`: `CHECK (payment_status <> 'COMPLETED'::text OR payment_completed_at IS NOT NULL)`
- CHECK `event_ticket_orders_currency_chk`: `CHECK (currency_code ~ '^[A-Z]{3}$'::text)`
- CHECK `event_ticket_orders_currency_precision_chk`: `CHECK (currency_minor_unit_exponent >= 0 AND currency_minor_unit_exponent <= 4 AND amount = round(amount, currency_minor_unit_exponent::integer))`
- CHECK `event_ticket_orders_issued_paid_chk`: `CHECK (ticket_status <> 'ISSUED'::text OR payment_status = 'COMPLETED'::text)`
- CHECK `event_ticket_orders_issued_timestamp_chk`: `CHECK (ticket_status <> 'ISSUED'::text OR ticket_issued_at IS NOT NULL)`
- CHECK `event_ticket_orders_merchant_reference_nonblank_chk`: `CHECK (length(btrim(merchant_reference)) >= 1 AND length(btrim(merchant_reference)) <= 120)`
- CHECK `event_ticket_orders_payment_status_chk`: `CHECK (payment_status = ANY (ARRAY['PENDING'::text, 'COMPLETED'::text, 'FAILED'::text, 'CANCELLED'::text, 'EXPIRED'::text, 'REVERSED'::text, 'REFUNDED'::text]))`
- CHECK `event_ticket_orders_pesapal_redirect_url_chk`: `CHECK (pesapal_redirect_url IS NULL OR length(pesapal_redirect_url) <= 2048 AND "left"(lower(btrim(pesapal_redirect_url)), 8) = 'https://'::text)`
- CHECK `event_ticket_orders_revoked_timestamp_chk`: `CHECK (ticket_status <> 'REVOKED'::text OR ticket_revoked_at IS NOT NULL)`
- CHECK `event_ticket_orders_ticket_status_chk`: `CHECK (ticket_status = ANY (ARRAY['NOT_ISSUED'::text, 'ISSUED'::text, 'FULFILLMENT_FAILED'::text, 'REVOKED'::text]))`
- FK `event_ticket_orders_buyer_user_id_fkey`: `FOREIGN KEY (buyer_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `event_ticket_orders_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `event_ticket_orders_currency_catalog_fk`: `FOREIGN KEY (currency_code) REFERENCES accounting_currency_catalog(currency_code) ON DELETE RESTRICT`
- FK `event_ticket_orders_event_id_fkey`: `FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE RESTRICT`
- FK `event_ticket_orders_transaction_id_fkey`: `FOREIGN KEY (transaction_id) REFERENCES transactions(id) ON DELETE RESTRICT`
- PK `event_ticket_orders_pkey`: `PRIMARY KEY (id)`
- UQ `event_ticket_orders_church_id_id_uk`: `UNIQUE (church_id, id)`
- UQ `event_ticket_orders_merchant_reference_key`: `UNIQUE (merchant_reference)`
- UQ `event_ticket_orders_transaction_id_key`: `UNIQUE (transaction_id)`

**RLS policies**

- `event_ticket_orders_select_own_or_event_manager` — SELECT; roles: authenticated

#### `public.events`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `title` | `text` | NOT NULL | — | — |
| `description` | `text` | NULL | — | — |
| `event_date` | `timestamp with time zone` | NOT NULL | — | — |
| `location` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `church_id` | `uuid` | NULL | — | — |
| `bible_link` | `text` | NULL | — | — |
| `created_by` | `uuid` | NULL | — | — |
| `category` | `text` | NULL | — | — |
| `image_url` | `text` | NULL | — | — |
| `host_church_id` | `uuid` | NULL | — | — |
| `invited_church_ids` | `uuid[]` | NULL | `'{}'::uuid[]` | — |
| `coupon_color` | `text` | NULL | `'#2563eb'::text` | — |
| `user_id` | `uuid` | NULL | `auth.uid()` | — |
| `pricing_type` | `text` | NOT NULL | — | Event admission classification: legacy_unpriced for pre-feature events, free, or paid. |
| `ticket_price` | `numeric` | NULL | — | Event admission price in currency_code; zero for free events; positive for paid events; NULL for legacy_unpriced events. |
| `currency_code` | `text` | NULL | — | ISO 4217 currency code for event ticket_price, validated against platform and church currency enablement at creation. |

**Constraints**

- CHECK `events_pricing_state_chk`: `CHECK (pricing_type = 'legacy_unpriced'::text AND ticket_price IS NULL AND currency_code IS NULL OR pricing_type = 'free'::text AND ticket_price IS NOT NULL AND ticket_price = 0::numeric AND currency_code IS NOT NULL AND currency_code ~ '^[A-Z]{3}$'::text OR pricing_type = 'paid'::text AND ticket_price IS NOT NULL AND ticket_price > 0::numeric AND currency_code IS NOT NULL AND currency_code ~ '^[A-Z]{3}$'::text)`
- CHECK `events_pricing_type_chk`: `CHECK (pricing_type = ANY (ARRAY['legacy_unpriced'::text, 'free'::text, 'paid'::text]))`
- FK `events_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id)`
- FK `events_created_by_fkey`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `events_host_church_id_fkey`: `FOREIGN KEY (host_church_id) REFERENCES churches(id)`
- FK `events_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `events_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `events_anon_read_general` — SELECT; roles: anon
- `events_authenticated_read_visible` — SELECT; roles: authenticated
- `events_insert_authorized` — INSERT; roles: authenticated

#### `public.rsvps`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `programme_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `status` | `text` | NULL | `'attending'::text` | — |

**Constraints**

- FK `rsvps_programme_id_fkey`: `FOREIGN KEY (programme_id) REFERENCES programmes(id) ON DELETE CASCADE`
- FK `rsvps_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `rsvps_pkey`: `PRIMARY KEY (id)`
- UQ `rsvps_programme_user_unique`: `UNIQUE (programme_id, user_id)`

**RLS policies**

- `rsvps_delete_own` — DELETE; roles: authenticated
- `rsvps_insert_own_approved_programme` — INSERT; roles: authenticated
- `rsvps_select_own` — SELECT; roles: authenticated

#### `public.transactions`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NULL | — | — |
| `merchant_reference` | `text` | NOT NULL | — | — |
| `pesapal_tracking_id` | `text` | NULL | — | — |
| `amount` | `numeric(14,4)` | NOT NULL | — | — |
| `currency` | `text` | NULL | `'UGX'::text` | — |
| `payment_type` | `text` | NOT NULL | `'offering'::text` | — |
| `payment_method` | `text` | NULL | — | — |
| `status` | `text` | NOT NULL | `'PENDING'::text` | — |
| `payer_name` | `text` | NULL | — | — |
| `payer_email` | `text` | NULL | — | — |
| `payer_phone` | `text` | NULL | — | — |
| `description` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NULL | `now()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `payer_country` | `text` | NULL | — | — |
| `pesapal_completed_at` | `timestamp with time zone` | NULL | — | First server-verified Pesapal COMPLETED timestamp. Legacy COMPLETED rows are stamped on their next verified update; if their first update is directly to REVERSED, the prior updated_at/created_at value is retained as an estimate and the source event requires manual review. |
| `pesapal_reversed_at` | `timestamp with time zone` | NULL | — | First post-Migration-004 server-verified Pesapal REVERSED update timestamp; legacy rows are stamped on their next verified status update. |

**Constraints**

- CHECK `transactions_amount_check`: `CHECK (amount > 0::numeric)`
- CHECK `transactions_amount_precision_by_payment_type_chk`: `CHECK (payment_type = 'event_ticket'::text OR amount = round(amount, 2))`
- CHECK `transactions_payer_country_format_check`: `CHECK (payer_country IS NULL OR payer_country ~ '^[A-Z]{2}$'::text)`
- FK `transactions_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `transactions_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `transactions_pkey`: `PRIMARY KEY (id)`
- UQ `transactions_merchant_reference_key`: `UNIQUE (merchant_reference)`

**RLS policies**

- `transactions_church_admin_read` — SELECT; roles: authenticated

### Faith, care and discipleship

#### `public.counseling_appointments`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `member_name` | `text` | NOT NULL | — | — |
| `member_email` | `text` | NULL | — | — |
| `appointment_date` | `date` | NOT NULL | — | — |
| `appointment_time` | `time without time zone` | NOT NULL | — | — |
| `reason` | `text` | NULL | — | — |
| `status` | `text` | NULL | `'Pending'::text` | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `church_id` | `uuid` | NULL | — | — |

**Constraints**

- FK `counseling_appointments_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `counseling_appointments_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id)`
- PK `counseling_appointments_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `counseling_appointments_church_admin_select` — SELECT; roles: authenticated
- `counseling_appointments_select_own` — SELECT; roles: authenticated

#### `public.music_tracks`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `title` | `text` | NOT NULL | — | — |
| `artist` | `text` | NULL | `'Unknown Artist'::text` | — |
| `audio_url` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |

**Constraints**

- PK `music_tracks_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.prayer_requests`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 4.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `uuid_generate_v4()` | — |
| `user_id` | `uuid` | NULL | — | — |
| `church_id` | `uuid` | NULL | — | — |
| `content` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `timezone('utc'::text, now())` | — |
| `prayers_count` | `integer` | NULL | `0` | — |
| `is_private` | `boolean` | NULL | `false` | — |
| `is_testimony` | `boolean` | NULL | `false` | — |
| `title` | `text` | NULL | — | — |
| `contact_info` | `text` | NULL | — | — |
| `full_name` | `text` | NULL | — | — |
| `name` | `text` | NULL | — | — |
| `email` | `text` | NULL | — | — |
| `phone` | `text` | NULL | — | — |
| `request_text` | `text` | NULL | — | — |
| `message` | `text` | NULL | — | — |
| `status` | `text` | NULL | `'pending'::text` | — |
| `prayer_request` | `text` | NULL | — | — |
| `details` | `text` | NULL | — | — |
| `prayer` | `text` | NULL | — | — |
| `description` | `text` | NULL | — | — |
| `phone_number` | `text` | NULL | — | — |
| `contact` | `text` | NULL | — | — |

**Constraints**

- FK `prayer_requests_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id)`
- FK `prayer_requests_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `prayer_requests_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `prayer_requests_anon_public_insert` — INSERT; roles: anon
- `prayer_requests_member_insert` — INSERT; roles: authenticated
- `prayer_requests_owner_mark_answered` — UPDATE; roles: authenticated
- `prayer_requests_scoped_select` — SELECT; roles: authenticated

#### `public.prayer_responses`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `prayer_request_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `response_text` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `parent_id` | `uuid` | NULL | — | — |

**Constraints**

- FK `prayer_responses_parent_id_fkey`: `FOREIGN KEY (parent_id) REFERENCES prayer_responses(id) ON DELETE CASCADE`
- FK `prayer_responses_prayer_request_id_fkey`: `FOREIGN KEY (prayer_request_id) REFERENCES prayer_requests(id) ON DELETE CASCADE`
- FK `prayer_responses_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `prayer_responses_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `prayer_responses_member_insert` — INSERT; roles: authenticated
- `prayer_responses_parent_scoped_select` — SELECT; roles: authenticated

#### `public.prayer_supports`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `request_id` | `uuid` | NULL | — | — |
| `user_id` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |

**Constraints**

- FK `prayer_supports_request_id_fkey`: `FOREIGN KEY (request_id) REFERENCES prayer_requests(id) ON DELETE CASCADE`
- FK `prayer_supports_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `prayer_supports_pkey`: `PRIMARY KEY (id)`
- UQ `prayer_supports_request_id_user_id_key`: `UNIQUE (request_id, user_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.prayers`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `request_id` | `uuid` | NULL | — | — |
| `user_id` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- FK `prayers_request_id_fkey`: `FOREIGN KEY (request_id) REFERENCES prayer_requests(id) ON DELETE CASCADE`
- FK `prayers_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `prayers_pkey`: `PRIMARY KEY (id)`
- UQ `prayers_request_id_user_id_key`: `UNIQUE (request_id, user_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.sermon_notes`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `sermon_id` | `uuid` | NULL | — | — |
| `note_text` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |

**Constraints**

- FK `sermon_notes_sermon_id_fkey`: `FOREIGN KEY (sermon_id) REFERENCES sermons(id) ON DELETE CASCADE`
- FK `sermon_notes_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `sermon_notes_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `sermon_notes_delete_own` — DELETE; roles: authenticated
- `sermon_notes_insert_own` — INSERT; roles: authenticated
- `sermon_notes_select_own` — SELECT; roles: authenticated

#### `public.sermons`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `title` | `text` | NOT NULL | — | — |
| `preacher` | `text` | NOT NULL | — | — |
| `audio_url` | `text` | NULL | — | — |
| `church_id` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `church_name` | `text` | NULL | — | — |
| `category` | `text` | NULL | — | — |
| `media_type` | `text` | NULL | — | — |
| `media_url` | `text` | NULL | — | — |
| `video_url` | `text` | NULL | — | — |
| `thumbnail_url` | `text` | NULL | — | — |
| `description` | `text` | NULL | — | — |

**Constraints**

- FK `sermons_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- PK `sermons_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `sermons_authenticated_insert_managed` — INSERT; roles: authenticated
- `sermons_authenticated_read_managed` — SELECT; roles: authenticated
- `sermons_public_read_approved` — SELECT; roles: anon, authenticated

#### `public.testimonies`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NULL | — | — |
| `author_name` | `text` | NOT NULL | — | — |
| `title` | `text` | NOT NULL | — | — |
| `content` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `is_private` | `boolean` | NULL | `false` | — |

**Constraints**

- FK `fk_testimonies_profiles`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- FK `testimonies_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `testimonies_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.testimony_replies`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `testimony_id` | `uuid` | NULL | — | — |
| `user_id` | `uuid` | NULL | — | — |
| `content` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- FK `testimony_replies_testimony_id_fkey`: `FOREIGN KEY (testimony_id) REFERENCES testimonies(id) ON DELETE CASCADE`
- FK `testimony_replies_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `testimony_replies_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.user_reflections`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `verse_reference` | `text` | NOT NULL | — | — |
| `verse_text` | `text` | NOT NULL | — | — |
| `note` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |

**Constraints**

- FK `user_reflections_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `user_reflections_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `user_reflections_insert_own` — INSERT; roles: authenticated
- `user_reflections_select_own` — SELECT; roles: authenticated

#### `public.worship_songs`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 4.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `title` | `text` | NOT NULL | — | — |
| `artist` | `text` | NULL | `'Unknown Artist'::text` | — |
| `audio_url` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `church_id` | `uuid` | NULL | — | — |

**Constraints**

- PK `worship_songs_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `Admins can delete worship songs` — DELETE; roles: authenticated
- `Admins can insert worship songs` — INSERT; roles: authenticated
- `Admins can update worship songs` — UPDATE; roles: authenticated
- `Authenticated users can view worship songs` — SELECT; roles: authenticated

### Giving, transactions and subscriptions

#### `public.church_giving_settings`

Private church-specific manual giving instructions. Public access is through the published church_giving_directory view only.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `church_id` | `uuid` | NOT NULL | — | — |
| `bank_name` | `text` | NULL | — | — |
| `account_name` | `text` | NULL | — | — |
| `account_number` | `text` | NULL | — | — |
| `branch` | `text` | NULL | — | — |
| `momo_name` | `text` | NULL | — | — |
| `momo_number` | `text` | NULL | — | — |
| `airtel_name` | `text` | NULL | — | — |
| `airtel_number` | `text` | NULL | — | — |
| `is_published` | `boolean` | NOT NULL | `false` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `church_giving_account_name_length`: `CHECK (account_name IS NULL OR char_length(account_name) <= 150)`
- CHECK `church_giving_account_number_length`: `CHECK (account_number IS NULL OR char_length(account_number) <= 100)`
- CHECK `church_giving_airtel_name_length`: `CHECK (airtel_name IS NULL OR char_length(airtel_name) <= 150)`
- CHECK `church_giving_airtel_number_length`: `CHECK (airtel_number IS NULL OR char_length(airtel_number) <= 100)`
- CHECK `church_giving_bank_name_length`: `CHECK (bank_name IS NULL OR char_length(bank_name) <= 150)`
- CHECK `church_giving_branch_length`: `CHECK (branch IS NULL OR char_length(branch) <= 150)`
- CHECK `church_giving_momo_name_length`: `CHECK (momo_name IS NULL OR char_length(momo_name) <= 150)`
- CHECK `church_giving_momo_number_length`: `CHECK (momo_number IS NULL OR char_length(momo_number) <= 100)`
- FK `church_giving_settings_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- PK `church_giving_settings_pkey`: `PRIMARY KEY (church_id)`

**RLS policies**

- `church_giving_settings_published_public_read` — SELECT; roles: anon, authenticated

#### `public.church_invoices`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `subscription_id` | `uuid` | NOT NULL | — | — |
| `invoice_number` | `text` | NOT NULL | — | — |
| `currency` | `text` | NOT NULL | `'UGX'::text` | — |
| `billing_period_start` | `timestamp with time zone` | NOT NULL | — | — |
| `billing_period_end` | `timestamp with time zone` | NOT NULL | — | — |
| `member_count` | `integer` | NOT NULL | — | — |
| `included_members` | `integer` | NOT NULL | — | — |
| `additional_members` | `integer` | NOT NULL | — | — |
| `base_fee` | `numeric(18,2)` | NOT NULL | — | — |
| `additional_member_fee` | `numeric(18,2)` | NOT NULL | — | — |
| `additional_members_amount` | `numeric(18,2)` | NOT NULL | — | — |
| `total_amount` | `numeric(18,2)` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'draft'::text` | — |
| `issued_at` | `timestamp with time zone` | NULL | — | — |
| `due_at` | `timestamp with time zone` | NULL | — | — |
| `paid_at` | `timestamp with time zone` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `billing_interval` | `text` | NOT NULL | — | — |
| `subtotal_amount` | `numeric(18,2)` | NOT NULL | — | — |
| `discount_percentage` | `numeric(5,2)` | NOT NULL | — | — |
| `discount_amount` | `numeric(18,2)` | NOT NULL | — | — |
| `grace_period_days_snapshot` | `integer` | NULL | — | — |
| `grace_expires_at` | `timestamp with time zone` | NULL | — | — |

**Constraints**

- CHECK `church_invoice_due_date_check`: `CHECK (due_at IS NULL OR issued_at IS NULL OR due_at >= issued_at)`
- CHECK `church_invoice_period_check`: `CHECK (billing_period_end > billing_period_start)`
- CHECK `church_invoice_pricing_calculation_check`: `CHECK (additional_members = GREATEST(member_count - included_members, 0) AND additional_members_amount = round(additional_members::numeric * additional_member_fee, 2) AND subtotal_amount = round(base_fee + additional_members_amount, 2) AND discount_amount =
CASE
    WHEN currency = 'UGX'::text THEN round(subtotal_amount * discount_percentage / 100.0)
    ELSE round(subtotal_amount * discount_percentage / 100.0, 2)
END AND total_amount =
CASE
    WHEN currency = 'UGX'::text THEN round(subtotal_amount - discount_amount)
    ELSE round(subtotal_amount - discount_amount, 2)
END)`
- CHECK `church_invoices_additional_member_fee_check`: `CHECK (additional_member_fee >= 0::numeric)`
- CHECK `church_invoices_additional_members_amount_check`: `CHECK (additional_members_amount >= 0::numeric)`
- CHECK `church_invoices_additional_members_check`: `CHECK (additional_members >= 0)`
- CHECK `church_invoices_base_fee_check`: `CHECK (base_fee >= 0::numeric)`
- CHECK `church_invoices_billing_interval_check`: `CHECK (billing_interval = ANY (ARRAY['monthly'::text, 'annual'::text]))`
- CHECK `church_invoices_currency_check`: `CHECK (currency = ANY (ARRAY['UGX'::text, 'KES'::text, 'TZS'::text, 'USD'::text]))`
- CHECK `church_invoices_discount_amount_check`: `CHECK (discount_amount >= 0::numeric)`
- CHECK `church_invoices_discount_percentage_check`: `CHECK (billing_interval = 'monthly'::text AND discount_percentage = 0::numeric OR billing_interval = 'annual'::text AND discount_percentage = 20::numeric)`
- CHECK `church_invoices_grace_snapshot_pair_check`: `CHECK (grace_period_days_snapshot IS NULL AND grace_expires_at IS NULL OR grace_period_days_snapshot IS NOT NULL AND grace_period_days_snapshot >= 0 AND grace_period_days_snapshot <= 30 AND grace_expires_at IS NOT NULL AND issued_at IS NOT NULL)`
- CHECK `church_invoices_included_members_check`: `CHECK (included_members >= 0)`
- CHECK `church_invoices_issued_requires_grace_snapshot_check`: `CHECK ((status <> ALL (ARRAY['issued'::text, 'overdue'::text, 'paid'::text])) OR issued_at IS NOT NULL AND due_at IS NOT NULL AND due_at = issued_at AND grace_period_days_snapshot IS NOT NULL AND grace_expires_at IS NOT NULL)`
- CHECK `church_invoices_member_count_check`: `CHECK (member_count >= 0)`
- CHECK `church_invoices_status_check`: `CHECK (status = ANY (ARRAY['draft'::text, 'issued'::text, 'paid'::text, 'overdue'::text, 'void'::text]))`
- CHECK `church_invoices_subtotal_amount_check`: `CHECK (subtotal_amount >= 0::numeric)`
- CHECK `church_invoices_total_amount_check`: `CHECK (total_amount >= 0::numeric)`
- CHECK `church_invoices_ugx_whole_amounts_check`: `CHECK (currency <> 'UGX'::text OR base_fee = trunc(base_fee) AND additional_member_fee = trunc(additional_member_fee) AND additional_members_amount = trunc(additional_members_amount) AND subtotal_amount = trunc(subtotal_amount) AND discount_amount = trunc(discount_amount) AND total_amount = trunc(total_amount))`
- FK `church_invoices_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `church_invoices_subscription_church_currency_fkey`: `FOREIGN KEY (subscription_id, church_id, currency) REFERENCES church_subscriptions(id, church_id, currency) ON DELETE RESTRICT`
- PK `church_invoices_pkey`: `PRIMARY KEY (id)`
- UQ `church_invoice_period_unique`: `UNIQUE (church_id, billing_period_start, billing_period_end)`
- UQ `church_invoices_id_church_currency_key`: `UNIQUE (id, church_id, currency)`
- UQ `church_invoices_invoice_number_key`: `UNIQUE (invoice_number)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.church_payments`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `invoice_id` | `uuid` | NOT NULL | — | — |
| `provider` | `text` | NOT NULL | `'pesapal'::text` | — |
| `provider_order_id` | `text` | NULL | — | — |
| `provider_transaction_id` | `text` | NULL | — | — |
| `amount` | `numeric(18,2)` | NOT NULL | — | — |
| `currency` | `text` | NOT NULL | `'UGX'::text` | — |
| `status` | `text` | NOT NULL | `'pending'::text` | — |
| `payment_method` | `text` | NULL | — | — |
| `provider_status` | `text` | NULL | — | — |
| `verified_at` | `timestamp with time zone` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `church_payments_amount_check`: `CHECK (amount > 0::numeric)`
- CHECK `church_payments_currency_check`: `CHECK (currency = ANY (ARRAY['UGX'::text, 'KES'::text, 'TZS'::text, 'USD'::text]))`
- CHECK `church_payments_provider_check`: `CHECK (provider = 'pesapal'::text)`
- CHECK `church_payments_status_check`: `CHECK (status = ANY (ARRAY['pending'::text, 'completed'::text, 'failed'::text, 'cancelled'::text, 'refunded'::text]))`
- CHECK `church_payments_ugx_whole_amount_check`: `CHECK (currency <> 'UGX'::text OR amount = trunc(amount))`
- FK `church_payments_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `church_payments_invoice_church_currency_fkey`: `FOREIGN KEY (invoice_id, church_id, currency) REFERENCES church_invoices(id, church_id, currency) ON DELETE RESTRICT`
- PK `church_payments_pkey`: `PRIMARY KEY (id)`
- UQ `church_payments_provider_order_id_key`: `UNIQUE (provider_order_id)`
- UQ `church_payments_provider_transaction_id_key`: `UNIQUE (provider_transaction_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.church_subscriptions`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `plan_name` | `text` | NOT NULL | `'standard'::text` | — |
| `currency` | `text` | NOT NULL | `'UGX'::text` | — |
| `base_fee` | `numeric(18,2)` | NOT NULL | `30000` | — |
| `included_members` | `integer` | NOT NULL | `100` | — |
| `additional_member_fee` | `numeric(18,2)` | NOT NULL | `150` | — |
| `billing_interval` | `text` | NOT NULL | `'monthly'::text` | — |
| `status` | `text` | NOT NULL | `'trial'::text` | — |
| `trial_starts_at` | `timestamp with time zone` | NULL | — | — |
| `trial_ends_at` | `timestamp with time zone` | NULL | — | — |
| `current_period_start` | `timestamp with time zone` | NULL | — | — |
| `current_period_end` | `timestamp with time zone` | NULL | — | — |
| `next_invoice_at` | `timestamp with time zone` | NULL | — | — |
| `grace_period_days` | `integer` | NOT NULL | `7` | — |
| `is_internal_test` | `boolean` | NOT NULL | `false` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `church_subscription_period_dates_check`: `CHECK (current_period_start IS NULL OR current_period_end IS NULL OR current_period_end > current_period_start)`
- CHECK `church_subscription_trial_dates_check`: `CHECK (trial_starts_at IS NULL OR trial_ends_at IS NULL OR trial_ends_at > trial_starts_at)`
- CHECK `church_subscriptions_additional_member_fee_check`: `CHECK (additional_member_fee >= 0::numeric)`
- CHECK `church_subscriptions_base_fee_check`: `CHECK (base_fee >= 0::numeric)`
- CHECK `church_subscriptions_billing_interval_check`: `CHECK (billing_interval = ANY (ARRAY['monthly'::text, 'annual'::text]))`
- CHECK `church_subscriptions_currency_check`: `CHECK (currency = ANY (ARRAY['UGX'::text, 'KES'::text, 'TZS'::text, 'USD'::text]))`
- CHECK `church_subscriptions_grace_period_days_check`: `CHECK (grace_period_days >= 0 AND grace_period_days <= 30)`
- CHECK `church_subscriptions_included_members_check`: `CHECK (included_members >= 0)`
- CHECK `church_subscriptions_status_check`: `CHECK (status = ANY (ARRAY['trial'::text, 'active'::text, 'past_due'::text, 'suspended'::text, 'cancelled'::text, 'exempt'::text]))`
- CHECK `church_subscriptions_ugx_whole_amounts_check`: `CHECK (currency <> 'UGX'::text OR base_fee = trunc(base_fee) AND additional_member_fee = trunc(additional_member_fee))`
- FK `church_subscriptions_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- PK `church_subscriptions_pkey`: `PRIMARY KEY (id)`
- UQ `church_subscriptions_church_id_key`: `UNIQUE (church_id)`
- UQ `church_subscriptions_id_church_currency_key`: `UNIQUE (id, church_id, currency)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.donations`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NULL | — | — |
| `amount` | `numeric(10,2)` | NOT NULL | — | — |
| `currency` | `text` | NULL | `'UGX'::text` | — |
| `status` | `text` | NULL | `'pending'::text` | — |
| `transaction_reference` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `is_recurring` | `boolean` | NULL | `false` | — |
| `payment_gateway` | `text` | NULL | `'pesapal'::text` | — |
| `pesapal_tracking_id` | `text` | NULL | — | — |

**Constraints**

- FK `donations_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id)`
- PK `donations_pkey`: `PRIMARY KEY (id)`
- UQ `donations_pesapal_tracking_id_key`: `UNIQUE (pesapal_tracking_id)`
- UQ `donations_transaction_reference_key`: `UNIQUE (transaction_reference)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.giving_settings`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `integer` | NOT NULL | `1` | — |
| `bank_name` | `text` | NULL | — | — |
| `account_name` | `text` | NULL | — | — |
| `account_number` | `text` | NULL | — | — |
| `mobile_money_name` | `text` | NULL | — | — |
| `mobile_money_number` | `text` | NULL | — | — |
| `airtel_name` | `text` | NULL | — | — |
| `airtel_number` | `text` | NULL | — | — |
| `mtn_name` | `text` | NULL | — | — |
| `mtn_number` | `text` | NULL | — | — |
| `branch` | `text` | NULL | — | — |
| `momo_name` | `text` | NULL | — | — |
| `momo_number` | `text` | NULL | — | — |
| `updated_at` | `timestamp with time zone` | NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- PK `giving_settings_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.subscription_events`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `subscription_id` | `uuid` | NULL | — | — |
| `invoice_id` | `uuid` | NULL | — | — |
| `event_type` | `text` | NOT NULL | — | — |
| `description` | `text` | NULL | — | — |
| `actor_user_id` | `uuid` | NULL | — | — |
| `metadata` | `jsonb` | NOT NULL | `'{}'::jsonb` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- FK `subscription_events_actor_user_id_fkey`: `FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `subscription_events_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT`
- FK `subscription_events_invoice_id_fkey`: `FOREIGN KEY (invoice_id) REFERENCES church_invoices(id) ON DELETE RESTRICT`
- FK `subscription_events_subscription_id_fkey`: `FOREIGN KEY (subscription_id) REFERENCES church_subscriptions(id) ON DELETE RESTRICT`
- PK `subscription_events_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.subscription_price_catalog`

Approved monthly subscription prices by billing currency. Annual billing snapshots twelve monthly periods then applies the 20% annual discount.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `currency` | `text` | NOT NULL | — | — |
| `monthly_base_fee` | `numeric(18,2)` | NULL | — | — |
| `monthly_additional_member_fee` | `numeric(18,2)` | NULL | — | — |
| `is_enabled` | `boolean` | NOT NULL | `false` | Only enabled currencies with configured prices may be used for new church approvals. |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `subscription_price_catalog_additional_fee_check`: `CHECK (monthly_additional_member_fee IS NULL OR monthly_additional_member_fee >= 0::numeric)`
- CHECK `subscription_price_catalog_base_fee_check`: `CHECK (monthly_base_fee IS NULL OR monthly_base_fee > 0::numeric)`
- CHECK `subscription_price_catalog_currency_check`: `CHECK (currency = ANY (ARRAY['UGX'::text, 'KES'::text, 'TZS'::text, 'USD'::text]))`
- CHECK `subscription_price_catalog_enabled_prices_check`: `CHECK (NOT is_enabled OR monthly_base_fee IS NOT NULL AND monthly_additional_member_fee IS NOT NULL)`
- CHECK `subscription_price_catalog_ugx_whole_amounts_check`: `CHECK (currency <> 'UGX'::text OR (monthly_base_fee IS NULL OR monthly_base_fee = trunc(monthly_base_fee)) AND (monthly_additional_member_fee IS NULL OR monthly_additional_member_fee = trunc(monthly_additional_member_fee)))`
- PK `subscription_price_catalog_pkey`: `PRIMARY KEY (currency)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

### Member community and social graph

#### `public.blocks`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `blocker_id` | `uuid` | NOT NULL | — | — |
| `blocked_id` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- CHECK `prevent_self_block`: `CHECK (blocker_id <> blocked_id)`
- FK `blocks_blocked_id_fkey`: `FOREIGN KEY (blocked_id) REFERENCES profiles(id) ON DELETE CASCADE`
- FK `blocks_blocker_id_fkey`: `FOREIGN KEY (blocker_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `blocks_pkey`: `PRIMARY KEY (id)`
- UQ `unique_block_pair`: `UNIQUE (blocker_id, blocked_id)`

**RLS policies**

- `blocks_insert_as_blocker` — INSERT; roles: authenticated
- `blocks_select_involved_user` — SELECT; roles: authenticated

#### `public.comments`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `bigint` | NOT NULL | — | — |
| `content` | `text` | NULL | — | — |
| `created_at` | `timestamp without time zone` | NULL | `now()` | — |
| `post_id` | `uuid` | NULL | — | — |
| `user_id` | `uuid` | NULL | `auth.uid()` | — |

**Constraints**

- FK `fk_comments_user_id`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- FK `fk_post_id`: `FOREIGN KEY (post_id) REFERENCES posts(id)`
- PK `comments_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `feed_comments_insert` — INSERT; roles: authenticated
- `feed_comments_select` — SELECT; roles: authenticated

#### `public.connections`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `requester_id` | `uuid` | NOT NULL | — | — |
| `recipient_id` | `uuid` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'pending'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `connections_distinct_participants_check`: `CHECK (requester_id <> recipient_id)`
- CHECK `connections_status_check`: `CHECK (status = ANY (ARRAY['pending'::text, 'accepted'::text, 'rejected'::text]))`
- FK `connections_recipient_id_fkey`: `FOREIGN KEY (recipient_id) REFERENCES profiles(id) ON DELETE CASCADE`
- FK `connections_requester_id_fkey`: `FOREIGN KEY (requester_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `connections_pkey`: `PRIMARY KEY (id)`
- UQ `connections_requester_id_recipient_id_key`: `UNIQUE (requester_id, recipient_id)`

**RLS policies**

- `connections_select_participants` — SELECT; roles: authenticated

#### `public.group_members`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `group_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `status` | `text` | NOT NULL | `'approved'::text` | — |

**Constraints**

- CHECK `group_members_status_check`: `CHECK (status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text]))`
- FK `fk_group_members_profile`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- FK `group_members_group_id_fkey`: `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE`
- FK `group_members_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `group_members_pkey`: `PRIMARY KEY (id)`
- UQ `group_members_group_id_user_id_key`: `UNIQUE (group_id, user_id)`

**RLS policies**

- `group_members_delete_own_or_manager` — DELETE; roles: authenticated
- `group_members_select_own` — SELECT; roles: authenticated

#### `public.groups`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 4.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `name` | `text` | NOT NULL | — | — |
| `location` | `text` | NULL | — | — |
| `meeting_time` | `text` | NULL | — | — |
| `leader_name` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `allow_instant_join` | `boolean` | NOT NULL | `true` | — |
| `description` | `text` | NULL | — | — |
| `category` | `text` | NULL | — | — |
| `created_by` | `uuid` | NULL | `auth.uid()` | — |
| `leader_user_id` | `uuid` | NULL | — | Selected active member of the same church who leads this small group. |
| `group_admin_user_id` | `uuid` | NULL | — | Selected active member of the same church authorised to review membership requests for this group only. |

**Constraints**

- FK `groups_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- FK `groups_created_by_fkey`: `FOREIGN KEY (created_by) REFERENCES auth.users(id)`
- FK `groups_group_admin_user_id_fkey`: `FOREIGN KEY (group_admin_user_id) REFERENCES profiles(id) ON DELETE SET NULL`
- FK `groups_leader_user_id_fkey`: `FOREIGN KEY (leader_user_id) REFERENCES profiles(id) ON DELETE SET NULL`
- PK `groups_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `groups_delete_church_manager` — DELETE; roles: authenticated
- `groups_insert_church_manager` — INSERT; roles: authenticated
- `groups_select_approved_church` — SELECT; roles: authenticated
- `groups_update_church_manager` — UPDATE; roles: authenticated

#### `public.likes`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `bigint` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `post_id` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- FK `likes_post_id_fkey`: `FOREIGN KEY (post_id) REFERENCES posts(id) ON DELETE CASCADE`
- FK `likes_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id)`
- PK `likes_pkey`: `PRIMARY KEY (id)`
- UQ `likes_user_id_post_id_key`: `UNIQUE (user_id, post_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.post_reactions`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `post_id` | `uuid` | NULL | — | — |
| `user_id` | `uuid` | NULL | — | — |
| `reaction_type` | `text` | NOT NULL | — | — |

**Constraints**

- FK `post_reactions_post_id_fkey`: `FOREIGN KEY (post_id) REFERENCES posts(id) ON DELETE CASCADE`
- FK `post_reactions_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `post_reactions_pkey`: `PRIMARY KEY (id)`
- UQ `post_reactions_post_id_user_id_reaction_type_key`: `UNIQUE (post_id, user_id, reaction_type)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.posts`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `content` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `is_pinned` | `boolean` | NULL | `false` | — |
| `bible_link` | `text` | NULL | — | — |
| `amen_count` | `integer` | NULL | `0` | — |
| `category` | `text` | NULL | `'Encouragement'::text` | — |
| `church_id` | `text` | NULL | — | — |

**Constraints**

- FK `posts_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `posts_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `feed_posts_insert` — INSERT; roles: authenticated
- `feed_posts_select` — SELECT; roles: authenticated

#### `public.profiles`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | — | — |
| `username` | `text` | NULL | — | — |
| `bio` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `full_name` | `text` | NULL | — | — |
| `church` | `text` | NULL | — | — |
| `avatar_url` | `text` | NULL | — | — |
| `church_id` | `uuid` | NULL | — | — |
| `role` | `text` | NULL | `'member'::text` | — |
| `is_admin` | `boolean` | NULL | `false` | — |
| `home_cell` | `text` | NULL | — | — |
| `favorite_scripture` | `text` | NULL | — | — |
| `email` | `text` | NULL | — | — |
| `verification_type` | `character varying(50)` | NULL | `'none'::character varying` | — |
| `is_verified` | `boolean` | NULL | `false` | — |
| `position` | `text` | NULL | — | — |
| `display_name` | `text` | NULL | — | — |
| `is_blocked` | `boolean` | NULL | `false` | — |
| `status` | `text` | NULL | `'active'::text` | — |
| `sunday_service_time` | `text` | NULL | — | — |
| `midweek_service_time` | `text` | NULL | — | — |
| `physical_address` | `text` | NULL | — | — |
| `map_embed_url` | `text` | NULL | — | — |
| `is_approved` | `boolean` | NULL | `false` | — |
| `phone` | `text` | NULL | — | — |

**Constraints**

- FK `profiles_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id)`
- FK `profiles_id_fkey`: `FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `profiles_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `profiles_select_own` — SELECT; roles: authenticated
- `profiles_update_own_avatar` — UPDATE; roles: authenticated

### Messaging and notifications

#### `private.chat_identities`

Private per-account identity used only in authorized fellowship group conversations; does not replace a church-owned public identity.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `user_id` | `uuid` | NOT NULL | — | — |
| `display_name` | `text` | NOT NULL | — | — |
| `avatar_path` | `text` | NULL | — | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `chat_identities_display_name_length_chk`: `CHECK (length(btrim(display_name)) >= 2 AND length(btrim(display_name)) <= 80)`
- FK `chat_identities_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `chat_identities_pkey`: `PRIMARY KEY (user_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.notification_delivery_attempts`

Append-only safe metadata for delivery attempts. Do not store provider payloads, email bodies, push endpoints, subscription keys or access tokens here.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `bigint` | NOT NULL | — | — |
| `outbox_id` | `uuid` | NOT NULL | — | — |
| `attempt_number` | `integer` | NOT NULL | — | — |
| `channel` | `text` | NOT NULL | — | — |
| `provider` | `text` | NULL | — | — |
| `outcome` | `text` | NOT NULL | — | — |
| `provider_status_code` | `integer` | NULL | — | — |
| `error_code` | `text` | NULL | — | — |
| `error_summary` | `text` | NULL | — | — |
| `started_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `finished_at` | `timestamp with time zone` | NULL | — | — |

**Constraints**

- CHECK `notification_delivery_attempts_attempt_number_check`: `CHECK (attempt_number >= 1)`
- CHECK `notification_delivery_attempts_channel_check`: `CHECK (channel = ANY (ARRAY['email'::text, 'email_digest'::text, 'push'::text]))`
- CHECK `notification_delivery_attempts_error_length`: `CHECK (error_summary IS NULL OR length(error_summary) <= 500)`
- CHECK `notification_delivery_attempts_outcome_check`: `CHECK (outcome = ANY (ARRAY['sent'::text, 'failed'::text, 'retry'::text, 'skipped'::text]))`
- FK `notification_delivery_attempts_outbox_id_fkey`: `FOREIGN KEY (outbox_id) REFERENCES private.notification_delivery_outbox(id) ON DELETE CASCADE`
- PK `notification_delivery_attempts_pkey`: `PRIMARY KEY (id)`
- UQ `notification_delivery_attempts_unique`: `UNIQUE (outbox_id, attempt_number)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.notification_delivery_outbox`

Private idempotent email, email-digest and push delivery queue. Workers must re-check current user preference and provider configuration immediately before dispatch.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `notification_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `channel` | `text` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'queued'::text` | — |
| `attempt_count` | `integer` | NOT NULL | `0` | — |
| `max_attempts` | `integer` | NOT NULL | `5` | — |
| `next_attempt_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `locked_at` | `timestamp with time zone` | NULL | — | — |
| `lock_token` | `uuid` | NULL | — | — |
| `last_error_code` | `text` | NULL | — | — |
| `last_error_summary` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `notification_delivery_outbox_attempt_count_check`: `CHECK (attempt_count >= 0)`
- CHECK `notification_delivery_outbox_channel_check`: `CHECK (channel = ANY (ARRAY['email'::text, 'email_digest'::text, 'push'::text]))`
- CHECK `notification_delivery_outbox_error_length`: `CHECK (last_error_summary IS NULL OR length(last_error_summary) <= 500)`
- CHECK `notification_delivery_outbox_max_attempts_check`: `CHECK (max_attempts >= 1 AND max_attempts <= 10)`
- CHECK `notification_delivery_outbox_status_check`: `CHECK (status = ANY (ARRAY['queued'::text, 'processing'::text, 'sent'::text, 'retry'::text, 'failed'::text, 'skipped'::text]))`
- FK `notification_delivery_outbox_notification_id_fkey`: `FOREIGN KEY (notification_id) REFERENCES notifications(id) ON DELETE CASCADE`
- FK `notification_delivery_outbox_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `notification_delivery_outbox_pkey`: `PRIMARY KEY (id)`
- UQ `notification_delivery_outbox_event_channel_unique`: `UNIQUE (notification_id, channel)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.notification_preferences`

Private per-user preferences for optional email and browser-push delivery. The in-app notification inbox remains canonical.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `user_id` | `uuid` | NOT NULL | — | — |
| `email_mode` | `text` | NOT NULL | `'off'::text` | — |
| `push_enabled` | `boolean` | NOT NULL | `false` | — |
| `timezone_name` | `text` | NOT NULL | `'UTC'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `notification_preferences_email_mode_check`: `CHECK (email_mode = ANY (ARRAY['off'::text, 'immediate'::text, 'daily_digest'::text, 'weekly_digest'::text]))`
- CHECK `notification_preferences_timezone_nonempty`: `CHECK (length(btrim(timezone_name)) >= 1 AND length(btrim(timezone_name)) <= 80)`
- FK `notification_preferences_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `notification_preferences_pkey`: `PRIMARY KEY (user_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.notification_push_subscriptions`

Private browser-push endpoint and encryption keys. Never expose endpoint or key material to the Data API or another user.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `endpoint` | `text` | NULL | — | — |
| `endpoint_sha256` | `text` | NOT NULL | — | — |
| `p256dh_key` | `text` | NULL | — | — |
| `auth_key` | `text` | NULL | — | — |
| `user_agent` | `text` | NULL | — | — |
| `expires_at` | `timestamp with time zone` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `last_seen_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `revoked_at` | `timestamp with time zone` | NULL | — | — |

**Constraints**

- CHECK `notification_push_subscription_active_keys`: `CHECK (revoked_at IS NOT NULL OR endpoint IS NOT NULL AND p256dh_key IS NOT NULL AND auth_key IS NOT NULL)`
- CHECK `notification_push_subscription_user_agent_length`: `CHECK (user_agent IS NULL OR length(user_agent) <= 200)`
- FK `notification_push_subscriptions_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `notification_push_subscriptions_pkey`: `PRIMARY KEY (id)`
- UQ `notification_push_subscriptions_endpoint_sha256_key`: `UNIQUE (endpoint_sha256)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.chat_messages`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NULL | — | — |
| `user_name` | `text` | NOT NULL | — | — |
| `church_id` | `text` | NOT NULL | — | — |
| `message` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- FK `chat_messages_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `chat_messages_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.inbox`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `bigint` | NOT NULL | `nextval('inbox_id_seq'::regclass)` | — |
| `sender_name` | `text` | NULL | — | — |
| `message` | `text` | NOT NULL | — | — |
| `church_id` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |

**Constraints**

- PK `inbox_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `inbox_church_admin_select` — SELECT; roles: authenticated
- `inbox_member_insert` — INSERT; roles: authenticated

#### `public.messages`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 6.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `sender_id` | `uuid` | NULL | — | — |
| `receiver_id` | `uuid` | NULL | — | — |
| `content` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `timezone('utc'::text, now())` | — |
| `is_read` | `boolean` | NULL | `false` | — |
| `recipient_id` | `uuid` | NULL | — | — |
| `group_id` | `uuid` | NULL | — | — |
| `department` | `text` | NULL | `'general'::text` | — |
| `reply_to_message_id` | `uuid` | NULL | — | Optional reply target. The database trigger restricts replies to the same group or direct conversation and department. |

**Constraints**

- FK `messages_group_id_fkey`: `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE`
- FK `messages_receiver_id_fkey`: `FOREIGN KEY (receiver_id) REFERENCES profiles(id) ON DELETE CASCADE`
- FK `messages_recipient_id_fkey`: `FOREIGN KEY (recipient_id) REFERENCES auth.users(id)`
- FK `messages_reply_to_message_id_fkey`: `FOREIGN KEY (reply_to_message_id) REFERENCES messages(id) ON DELETE SET NULL`
- FK `messages_sender_id_fkey`: `FOREIGN KEY (sender_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `messages_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `direct_messages_insert_participants` — INSERT; roles: authenticated
- `direct_messages_select_participants` — SELECT; roles: authenticated
- `direct_messages_update_read_status` — UPDATE; roles: authenticated
- `group_messages_insert_church_admins` — INSERT; roles: authenticated
- `group_messages_insert_members` — INSERT; roles: authenticated
- `group_messages_select_members` — SELECT; roles: authenticated

#### `public.notifications`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NULL | — | — |
| `title` | `text` | NOT NULL | — | — |
| `message` | `text` | NOT NULL | — | — |
| `is_read` | `boolean` | NULL | `false` | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `type` | `text` | NULL | `'message'::text` | — |
| `content` | `text` | NULL | — | — |
| `actor_id` | `uuid` | NULL | — | — |
| `church_id` | `uuid` | NULL | — | — |
| `link` | `text` | NULL | — | — |

**Constraints**

- FK `notifications_actor_id_fkey`: `FOREIGN KEY (actor_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- FK `notifications_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id)`
- PK `notifications_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `notifications_select_own` — SELECT; roles: authenticated
- `notifications_update_own` — UPDATE; roles: authenticated

### Other application and support records

#### `private.donation_checkout_attempts`

Private idempotency ledger for donation checkout. Browser roles have no access.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `request_id` | `uuid` | NOT NULL | — | — |
| `request_fingerprint` | `text` | NOT NULL | — | — |
| `merchant_reference` | `text` | NOT NULL | — | — |
| `state` | `text` | NOT NULL | `'RESERVED'::text` | — |
| `lease_id` | `uuid` | NULL | — | — |
| `lease_expires_at` | `timestamp with time zone` | NULL | — | — |
| `pesapal_tracking_id` | `text` | NULL | — | — |
| `redirect_url` | `text` | NULL | — | — |
| `last_error` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `donation_checkout_attempts_fingerprint_check`: `CHECK (request_fingerprint ~ '^[0-9a-f]{64}$'::text)`
- CHECK `donation_checkout_attempts_lease_check`: `CHECK ((state = ANY (ARRAY['RESERVED'::text, 'SUBMITTING'::text])) AND lease_id IS NOT NULL OR (state <> ALL (ARRAY['RESERVED'::text, 'SUBMITTING'::text])))`
- CHECK `donation_checkout_attempts_reference_check`: `CHECK (merchant_reference ~* '^BM-GIVE-[0-9a-f-]{36}$'::text)`
- CHECK `donation_checkout_attempts_state_check`: `CHECK (state = ANY (ARRAY['RESERVED'::text, 'SUBMITTING'::text, 'SUBMITTED'::text, 'AMBIGUOUS'::text, 'FAILED_BEFORE_SUBMISSION'::text]))`
- CHECK `donation_checkout_attempts_submitted_data_check`: `CHECK (state <> 'SUBMITTED'::text OR pesapal_tracking_id IS NOT NULL AND redirect_url IS NOT NULL)`
- PK `donation_checkout_attempts_pkey`: `PRIMARY KEY (request_id)`
- UQ `donation_checkout_attempts_merchant_reference_key`: `UNIQUE (merchant_reference)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.member_signup_rate_limits`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `ip_hash` | `text` | NOT NULL | — | — |
| `window_started_at` | `timestamp with time zone` | NOT NULL | — | — |
| `attempt_count` | `integer` | NOT NULL | — | — |

**Constraints**

- CHECK `member_signup_rate_limits_attempt_count_check`: `CHECK (attempt_count >= 1)`
- CHECK `member_signup_rate_limits_ip_hash_check`: `CHECK (ip_hash ~ '^[0-9a-f]{64}$'::text)`
- PK `member_signup_rate_limits_pkey`: `PRIMARY KEY (ip_hash)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.profile_church_link_authorizations`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `backend_pid` | `integer` | NOT NULL | — | — |
| `transaction_id` | `bigint` | NOT NULL | — | — |
| `actor_id` | `uuid` | NOT NULL | — | — |
| `target_profile_id` | `uuid` | NOT NULL | — | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `membership_approval_value` | `boolean` | NULL | — | One-use transaction-bound target for profiles.is_approved: TRUE for an approved church join/approval, FALSE for a pending church application or its resubmission, NULL when approval must remain unchanged. |

**Constraints**

- PK `profile_church_link_authorizations_pkey`: `PRIMARY KEY (backend_pid, transaction_id, actor_id, target_profile_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.profile_role_authorizations`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `backend_pid` | `integer` | NOT NULL | — | — |
| `transaction_id` | `bigint` | NOT NULL | — | — |
| `actor_id` | `uuid` | NOT NULL | — | — |
| `target_profile_id` | `uuid` | NOT NULL | — | — |
| `new_role` | `text` | NOT NULL | — | — |

**Constraints**

- PK `profile_role_authorizations_pkey`: `PRIMARY KEY (backend_pid, transaction_id, actor_id, target_profile_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.signup_attributions`

Optional account referral source categories. Direct reads are denied; allowlisted Super Admins receive aggregate-only reporting.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `user_id` | `uuid` | NOT NULL | — | — |
| `account_type` | `text` | NOT NULL | — | — |
| `referral_source` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `signup_attributions_account_type_check`: `CHECK (account_type = ANY (ARRAY['member'::text, 'church'::text]))`
- CHECK `signup_attributions_referral_source_check`: `CHECK (referral_source = ANY (ARRAY['social_media'::text, 'friend_family'::text, 'church_or_ministry'::text, 'search_engine'::text, 'event_conference'::text, 'online_advertisement'::text, 'website_article'::text, 'other'::text, 'prefer_not_to_say'::text]))`
- FK `signup_attributions_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `signup_attributions_pkey`: `PRIMARY KEY (user_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.conversion_requests`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `full_name` | `text` | NOT NULL | — | — |
| `phone_number` | `text` | NOT NULL | — | — |
| `email` | `text` | NULL | — | — |
| `prayer_request` | `text` | NULL | — | — |
| `status` | `text` | NULL | `'Pending'::text` | — |
| `created_at` | `timestamp with time zone` | NULL | `timezone('utc'::text, now())` | — |
| `church_id` | `uuid` | NULL | — | — |
| `category` | `text` | NULL | — | — |
| `contact_method` | `text` | NULL | — | — |
| `contact_detail` | `text` | NULL | — | — |
| `consent_given` | `boolean` | NOT NULL | `false` | — |
| `consent_timestamp` | `timestamp with time zone` | NULL | — | — |

**Constraints**

- PK `conversion_requests_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `conversion_requests_church_admin_select` — SELECT; roles: authenticated
- `conversion_requests_church_admin_update` — UPDATE; roles: authenticated
- `conversion_requests_public_insert` — INSERT; roles: anon, authenticated

#### `public.group_video_call_sessions`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `church_id` | `uuid` | NOT NULL | — | — |
| `group_id` | `uuid` | NOT NULL | — | — |
| `created_by` | `uuid` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'active'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `expires_at` | `timestamp with time zone` | NOT NULL | — | — |
| `ended_at` | `timestamp with time zone` | NULL | — | — |
| `ended_by` | `uuid` | NULL | — | — |

**Constraints**

- CHECK `group_video_call_ended_state_check`: `CHECK (status = 'ended'::text AND ended_at IS NOT NULL AND ended_by IS NOT NULL OR status <> 'ended'::text AND ended_at IS NULL AND ended_by IS NULL)`
- CHECK `group_video_call_expiry_check`: `CHECK (expires_at > created_at)`
- CHECK `group_video_call_sessions_status_check`: `CHECK (status = ANY (ARRAY['active'::text, 'ended'::text, 'expired'::text]))`
- FK `group_video_call_sessions_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- FK `group_video_call_sessions_created_by_fkey`: `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- FK `group_video_call_sessions_ended_by_fkey`: `FOREIGN KEY (ended_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `group_video_call_sessions_group_id_fkey`: `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE`
- PK `group_video_call_sessions_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `group_video_call_members_read` — SELECT; roles: authenticated

#### `public.ministry_requests`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `full_name` | `text` | NULL | — | — |
| `phone` | `text` | NULL | — | — |
| `request` | `text` | NULL | — | — |
| `user_email` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |

**Constraints**

- PK `ministry_requests_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.video_call_invitations`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `caller_id` | `uuid` | NOT NULL | — | — |
| `recipient_id` | `uuid` | NOT NULL | — | — |
| `status` | `text` | NOT NULL | `'ringing'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `expires_at` | `timestamp with time zone` | NOT NULL | `(clock_timestamp() + '00:01:00'::interval)` | — |
| `responded_at` | `timestamp with time zone` | NULL | — | — |
| `ended_at` | `timestamp with time zone` | NULL | — | — |

**Constraints**

- CHECK `video_call_invitations_distinct_participants`: `CHECK (caller_id <> recipient_id)`
- CHECK `video_call_invitations_valid_status`: `CHECK (status = ANY (ARRAY['ringing'::text, 'accepted'::text, 'declined'::text, 'cancelled'::text, 'ended'::text, 'expired'::text]))`
- FK `video_call_invitations_caller_id_fkey`: `FOREIGN KEY (caller_id) REFERENCES profiles(id) ON DELETE CASCADE`
- FK `video_call_invitations_recipient_id_fkey`: `FOREIGN KEY (recipient_id) REFERENCES profiles(id) ON DELETE CASCADE`
- PK `video_call_invitations_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `Participants can read their own video call invitations` — SELECT; roles: authenticated

#### `public.volunteer_roster`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 4.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `title` | `text` | NOT NULL | — | — |
| `event_date` | `date` | NULL | `CURRENT_DATE` | — |
| `description` | `text` | NULL | — | — |
| `assigned_user_id` | `uuid` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `event_id` | `uuid` | NULL | — | — |
| `church_id` | `uuid` | NULL | — | — |
| `max_capacity` | `integer` | NULL | `5` | — |
| `is_active` | `boolean` | NULL | `true` | — |

**Constraints**

- FK `fk_volunteer_roster_events`: `FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE CASCADE`
- FK `volunteer_roster_assigned_user_id_fkey`: `FOREIGN KEY (assigned_user_id) REFERENCES auth.users(id)`
- FK `volunteer_roster_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE`
- PK `volunteer_roster_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `volunteer_roster_anon_active_select` — SELECT; roles: anon
- `volunteer_roster_authenticated_select` — SELECT; roles: authenticated
- `volunteer_roster_manager_delete` — DELETE; roles: authenticated
- `volunteer_roster_manager_insert` — INSERT; roles: authenticated

#### `public.volunteer_signups`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 4.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `slot_id` | `uuid` | NULL | — | — |
| `user_id` | `uuid` | NULL | — | — |
| `full_name` | `text` | NULL | — | — |
| `email` | `text` | NULL | — | — |
| `phone` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NULL | `now()` | — |
| `slot_title` | `text` | NULL | — | — |
| `slot_name` | `text` | NULL | — | — |
| `user_email` | `text` | NULL | — | — |

**Constraints**

- FK `volunteer_signups_slot_id_fkey`: `FOREIGN KEY (slot_id) REFERENCES volunteer_roster(id) ON DELETE CASCADE`
- FK `volunteer_signups_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `volunteer_signups_pkey`: `PRIMARY KEY (id)`
- UQ `unique_user_slot`: `UNIQUE (user_id, slot_id)`

**RLS policies**

- `volunteer_signups_manager_select` — SELECT; roles: authenticated
- `volunteer_signups_own_delete` — DELETE; roles: authenticated
- `volunteer_signups_own_insert` — INSERT; roles: authenticated
- `volunteer_signups_own_select` — SELECT; roles: authenticated

### Platform governance, moderation and audit

#### `private.moderation_audit_log`

Private audit trail for allowlist-authorized Platform Admin moderation actions.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `actor_user_id` | `uuid` | NOT NULL | — | — |
| `target_user_id` | `uuid` | NULL | — | — |
| `violation_id` | `uuid` | NULL | — | — |
| `action_type` | `text` | NOT NULL | — | — |
| `previous_value` | `text` | NULL | — | — |
| `new_value` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- CHECK `moderation_audit_log_action_type_check`: `CHECK (action_type = ANY (ARRAY['block_account'::text, 'unblock_account'::text, 'update_violation_status'::text]))`
- PK `moderation_audit_log_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.platform_admins`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `user_id` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- FK `platform_admins_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `platform_admins_pkey`: `PRIMARY KEY (user_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.platform_announcement_audit_log`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `bigint` | NOT NULL | — | — |
| `announcement_id` | `uuid` | NOT NULL | — | — |
| `actor_user_id` | `uuid` | NULL | — | — |
| `action` | `text` | NOT NULL | — | — |
| `reason` | `text` | NULL | — | — |
| `before_data` | `jsonb` | NULL | — | — |
| `after_data` | `jsonb` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `platform_announcement_audit_log_action_check`: `CHECK (action = ANY (ARRAY['created'::text, 'updated'::text, 'expired'::text, 'deleted'::text]))`
- FK `platform_announcement_audit_log_actor_user_id_fkey`: `FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `platform_announcement_audit_log_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.announcements`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 4.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `title` | `text` | NOT NULL | — | — |
| `content` | `text` | NOT NULL | — | — |
| `is_pinned` | `boolean` | NULL | `false` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `church_id` | `uuid` | NULL | — | — |
| `pinned` | `boolean` | NULL | `false` | — |
| `sender_id` | `uuid` | NULL | — | — |
| `target_id` | `uuid` | NULL | — | — |
| `target_type` | `text` | NULL | `'all'::text` | — |
| `starts_at` | `timestamp with time zone` | NOT NULL | `now()` | — |
| `expires_at` | `timestamp with time zone` | NULL | — | — |

**Constraints**

- CHECK `announcements_valid_schedule_chk`: `CHECK (expires_at IS NULL OR expires_at > starts_at)`
- FK `announcements_church_id_fkey`: `FOREIGN KEY (church_id) REFERENCES churches(id)`
- FK `announcements_sender_id_fkey`: `FOREIGN KEY (sender_id) REFERENCES profiles(id) ON DELETE SET NULL`
- PK `announcements_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `announcements_church_bulletin_delete` — DELETE; roles: authenticated
- `announcements_church_bulletin_insert` — INSERT; roles: authenticated
- `announcements_scoped_select` — SELECT; roles: authenticated
- `announcements_super_admin_broadcast_insert` — INSERT; roles: authenticated

#### `public.role_audit_log`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `bigint` | NOT NULL | — | — |
| `actor_id` | `uuid` | NULL | — | — |
| `target_profile_id` | `uuid` | NOT NULL | — | — |
| `church_id` | `uuid` | NULL | — | — |
| `old_role` | `text` | NULL | — | — |
| `new_role` | `text` | NULL | — | — |
| `action` | `text` | NOT NULL | `'role_change'::text` | — |
| `changed_at` | `timestamp with time zone` | NOT NULL | `now()` | — |

**Constraints**

- PK `role_audit_log_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.violations`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `event_id` | `uuid` | NULL | — | — |
| `reporter_id` | `uuid` | NULL | — | — |
| `reason` | `text` | NOT NULL | — | — |
| `details` | `text` | NULL | — | — |
| `status` | `text` | NULL | `'pending'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `timezone('utc'::text, now())` | — |
| `reported_user_id` | `uuid` | NULL | — | — |
| `proof_url` | `text` | NULL | — | — |

**Constraints**

- FK `violations_event_id_fkey`: `FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE CASCADE`
- FK `violations_reported_user_id_fkey`: `FOREIGN KEY (reported_user_id) REFERENCES profiles(id) ON DELETE SET NULL`
- FK `violations_reporter_id_fkey`: `FOREIGN KEY (reporter_id) REFERENCES profiles(id) ON DELETE SET NULL`
- PK `violations_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `violations_authenticated_insert_own_pending` — INSERT; roles: authenticated

### Retired Singles Corner data (inactive module)

#### `private.singles_consent_document_approval_events`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `consent_type` | `text` | NOT NULL | — | — |
| `document_version` | `text` | NOT NULL | — | — |
| `document_sha256` | `character(64)` | NOT NULL | — | — |
| `decision` | `text` | NOT NULL | — | — |
| `decided_by` | `uuid` | NULL | — | — |
| `decision_source` | `text` | NOT NULL | — | — |
| `decision_reason` | `text` | NOT NULL | — | — |
| `decided_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_consent_approval_actor_source_chk`: `CHECK (decision_source = 'authenticated_super_admin'::text AND decided_by IS NOT NULL OR decision_source = 'owner_directive_chat'::text AND decided_by IS NULL)`
- CHECK `singles_consent_document_approval_events_consent_type_check`: `CHECK (consent_type = ANY (ARRAY['singles_participation'::text, 'profile_discovery'::text, 'faith_data_processing'::text, 'profile_photos_processing'::text, 'terms_acceptance'::text, 'privacy_notice'::text]))`
- CHECK `singles_consent_document_approval_events_decision_check`: `CHECK (decision = ANY (ARRAY['approved'::text, 'revoked'::text]))`
- CHECK `singles_consent_document_approval_events_decision_reason_check`: `CHECK (decision_reason ~ '[^[:space:]]'::text AND length(btrim(decision_reason)) >= 12 AND length(btrim(decision_reason)) <= 1500)`
- CHECK `singles_consent_document_approval_events_decision_source_check`: `CHECK (decision_source = ANY (ARRAY['authenticated_super_admin'::text, 'owner_directive_chat'::text]))`
- CHECK `singles_consent_document_approval_events_document_sha256_check`: `CHECK (btrim(document_sha256::text) ~ '^[0-9a-f]{64}$'::text)`
- CHECK `singles_consent_document_approval_events_document_version_check`: `CHECK (document_version ~ '[^[:space:]]'::text AND length(btrim(document_version)) >= 1 AND length(btrim(document_version)) <= 80)`
- FK `singles_consent_document_approval_events_decided_by_fkey`: `FOREIGN KEY (decided_by) REFERENCES auth.users(id) ON DELETE RESTRICT`
- PK `singles_consent_document_approval_events_pkey`: `PRIMARY KEY (id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.singles_discovery_settings`

Private member opt-in and field-level visibility settings for Singles Corner discovery. No direct Data API access.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `user_id` | `uuid` | NOT NULL | — | — |
| `discovery_public_id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `discovery_enabled` | `boolean` | NOT NULL | `false` | — |
| `visible_fields` | `text[]` | NOT NULL | `ARRAY[]::text[]` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_discovery_fields_allowed_chk`: `CHECK (visible_fields <@ ARRAY['gender_identity'::text, 'relationship_intention'::text, 'bio'::text, 'occupation'::text, 'interests'::text, 'country_code'::text, 'region'::text] AND cardinality(visible_fields) <= 7)`
- FK `singles_discovery_settings_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `singles_discovery_settings_pkey`: `PRIMARY KEY (user_id)`
- UQ `singles_discovery_settings_discovery_public_id_key`: `UNIQUE (discovery_public_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.singles_interactions`

Private directional like/pass ledger for Singles Corner. No direct Data API access.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `actor_user_id` | `uuid` | NOT NULL | — | — |
| `target_user_id` | `uuid` | NOT NULL | — | — |
| `action` | `text` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_interactions_action_chk`: `CHECK (action = ANY (ARRAY['like'::text, 'pass'::text]))`
- CHECK `singles_interactions_no_self_chk`: `CHECK (actor_user_id <> target_user_id)`
- FK `singles_interactions_actor_user_id_fkey`: `FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- FK `singles_interactions_target_user_id_fkey`: `FOREIGN KEY (target_user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `singles_interactions_pkey`: `PRIMARY KEY (id)`
- UQ `singles_interactions_unique_pair`: `UNIQUE (actor_user_id, target_user_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `private.singles_matches`

Private reciprocal-like connection ledger for Singles Corner. No direct Data API access.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 0.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_low_id` | `uuid` | NOT NULL | — | — |
| `user_high_id` | `uuid` | NOT NULL | — | — |
| `match_state` | `text` | NOT NULL | `'active'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `ended_at` | `timestamp with time zone` | NULL | — | — |
| `ended_by` | `uuid` | NULL | — | — |
| `end_reason` | `text` | NULL | — | — |

**Constraints**

- CHECK `singles_matches_end_fields_chk`: `CHECK (match_state = 'active'::text AND ended_at IS NULL AND ended_by IS NULL AND end_reason IS NULL OR match_state = 'ended'::text AND ended_at IS NOT NULL AND (end_reason = ANY (ARRAY['unmatched'::text, 'blocked'::text])))`
- CHECK `singles_matches_sorted_pair_chk`: `CHECK (user_low_id < user_high_id)`
- CHECK `singles_matches_state_chk`: `CHECK (match_state = ANY (ARRAY['active'::text, 'ended'::text]))`
- FK `singles_matches_ended_by_fkey`: `FOREIGN KEY (ended_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `singles_matches_user_high_id_fkey`: `FOREIGN KEY (user_high_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- FK `singles_matches_user_low_id_fkey`: `FOREIGN KEY (user_low_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `singles_matches_pkey`: `PRIMARY KEY (id)`
- UQ `singles_matches_unique_pair`: `UNIQUE (user_low_id, user_high_id)`

**RLS policies:** none explicitly defined. Direct table grants observed: anon SELECT no, authenticated SELECT no, anon write no, authenticated write no. Review privileged RPC/view/service-role paths before changing this.

#### `public.singles_age_gate`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `user_id` | `uuid` | NOT NULL | — | — |
| `date_of_birth` | `date` | NOT NULL | — | — |
| `attested_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- FK `singles_age_gate_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `singles_age_gate_pkey`: `PRIMARY KEY (user_id)`

**RLS policies**

- `singles_age_gate_select_own` — SELECT; roles: authenticated

#### `public.singles_blocks`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 2.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `blocker_user_id` | `uuid` | NOT NULL | — | — |
| `blocked_user_id` | `uuid` | NOT NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_blocks_no_self_block`: `CHECK (blocker_user_id <> blocked_user_id)`
- FK `singles_blocks_blocked_user_id_fkey`: `FOREIGN KEY (blocked_user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- FK `singles_blocks_blocker_user_id_fkey`: `FOREIGN KEY (blocker_user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `singles_blocks_pkey`: `PRIMARY KEY (id)`
- UQ `singles_blocks_unique_pair`: `UNIQUE (blocker_user_id, blocked_user_id)`

**RLS policies**

- `singles_blocks_delete_own` — DELETE; roles: authenticated
- `singles_blocks_select_own` — SELECT; roles: authenticated

#### `public.singles_consent_documents`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `consent_type` | `text` | NOT NULL | — | — |
| `document_version` | `text` | NOT NULL | — | — |
| `document_title` | `text` | NOT NULL | — | — |
| `document_body` | `text` | NOT NULL | — | — |
| `document_sha256` | `character(64)` | NOT NULL | — | — |
| `is_published` | `boolean` | NOT NULL | `false` | — |
| `is_current` | `boolean` | NOT NULL | `false` | — |
| `published_at` | `timestamp with time zone` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_consent_documents_consent_type_check`: `CHECK (consent_type = ANY (ARRAY['singles_participation'::text, 'profile_discovery'::text, 'faith_data_processing'::text, 'profile_photos_processing'::text, 'terms_acceptance'::text, 'privacy_notice'::text]))`
- CHECK `singles_consent_documents_current_is_published_check`: `CHECK (is_current = false OR is_published = true)`
- CHECK `singles_consent_documents_document_body_check`: `CHECK (document_body ~ '[^[:space:]]'::text AND length(btrim(document_body)) >= 1 AND length(btrim(document_body)) <= 100000)`
- CHECK `singles_consent_documents_document_sha256_check`: `CHECK (document_sha256 ~ '^[0-9a-f]{64}$'::text)`
- CHECK `singles_consent_documents_document_title_check`: `CHECK (document_title ~ '[^[:space:]]'::text AND length(btrim(document_title)) >= 1 AND length(btrim(document_title)) <= 160)`
- CHECK `singles_consent_documents_document_version_check`: `CHECK (document_version ~ '[^[:space:]]'::text AND length(btrim(document_version)) >= 1 AND length(btrim(document_version)) <= 80)`
- CHECK `singles_consent_documents_published_timestamp_check`: `CHECK (is_published = (published_at IS NOT NULL))`
- PK `singles_consent_documents_pkey`: `PRIMARY KEY (id)`
- UQ `singles_consent_documents_version_unique`: `UNIQUE (consent_type, document_version)`

**RLS policies**

- `singles_consent_documents_read_published` — SELECT; roles: authenticated

#### `public.singles_consents`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 1.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `consent_type` | `text` | NOT NULL | — | — |
| `consent_action` | `text` | NOT NULL | — | — |
| `document_version` | `text` | NOT NULL | — | — |
| `document_sha256` | `character(64)` | NOT NULL | — | — |
| `recorded_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_consents_consent_action_check`: `CHECK (consent_action = ANY (ARRAY['granted'::text, 'withdrawn'::text]))`
- CHECK `singles_consents_consent_type_check`: `CHECK (consent_type = ANY (ARRAY['singles_participation'::text, 'profile_discovery'::text, 'faith_data_processing'::text, 'profile_photos_processing'::text, 'terms_acceptance'::text, 'privacy_notice'::text]))`
- CHECK `singles_consents_document_sha256_check`: `CHECK (document_sha256 ~ '^[0-9a-f]{64}$'::text)`
- CHECK `singles_consents_document_version_check`: `CHECK (document_version ~ '[^[:space:]]'::text AND length(btrim(document_version)) >= 1 AND length(btrim(document_version)) <= 80)`
- FK `singles_consents_document_fk`: `FOREIGN KEY (consent_type, document_version) REFERENCES singles_consent_documents(consent_type, document_version) ON UPDATE RESTRICT ON DELETE RESTRICT`
- FK `singles_consents_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- PK `singles_consents_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `singles_consents_select_own` — SELECT; roles: authenticated

#### `public.singles_preferences`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `user_id` | `uuid` | NOT NULL | — | — |
| `minimum_age` | `smallint` | NOT NULL | `18` | — |
| `maximum_age` | `smallint` | NOT NULL | `99` | — |
| `preferred_gender_identities` | `text[]` | NOT NULL | `ARRAY[]::text[]` | — |
| `preferred_relationship_intentions` | `text[]` | NOT NULL | `ARRAY[]::text[]` | — |
| `preferred_country_code` | `character(2)` | NULL | — | — |
| `preferred_region` | `text` | NULL | — | — |
| `preferred_district` | `text` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_preferences_age_range_check`: `CHECK (minimum_age <= maximum_age)`
- CHECK `singles_preferences_country_check`: `CHECK (preferred_country_code IS NULL OR preferred_country_code ~ '^[A-Z]{2}$'::text)`
- CHECK `singles_preferences_maximum_age_check`: `CHECK (maximum_age >= 18 AND maximum_age <= 100)`
- CHECK `singles_preferences_minimum_age_check`: `CHECK (minimum_age >= 18 AND minimum_age <= 100)`
- CHECK `singles_preferences_preferred_district_check`: `CHECK (preferred_district IS NULL OR length(preferred_district) <= 100)`
- CHECK `singles_preferences_preferred_gender_identities_check`: `CHECK (cardinality(preferred_gender_identities) <= 5 AND preferred_gender_identities <@ ARRAY['man'::text, 'woman'::text, 'non_binary'::text, 'self_described'::text, 'prefer_not_to_say'::text])`
- CHECK `singles_preferences_preferred_region_check`: `CHECK (preferred_region IS NULL OR length(preferred_region) <= 100)`
- CHECK `singles_preferences_preferred_relationship_intentions_check`: `CHECK (cardinality(preferred_relationship_intentions) <= 3 AND preferred_relationship_intentions <@ ARRAY['marriage'::text, 'serious_relationship'::text, 'friendship_first'::text])`
- FK `singles_preferences_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES singles_profiles(user_id) ON DELETE CASCADE`
- PK `singles_preferences_pkey`: `PRIMARY KEY (user_id)`

**RLS policies**

- `singles_preferences_insert_own` — INSERT; roles: authenticated
- `singles_preferences_select_own` — SELECT; roles: authenticated
- `singles_preferences_update_own` — UPDATE; roles: authenticated

#### `public.singles_profile_photos`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 5.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `photo_id` | `uuid` | NOT NULL | — | — |
| `user_id` | `uuid` | NOT NULL | — | — |
| `object_path` | `text` | NOT NULL | — | — |
| `display_order` | `smallint` | NOT NULL | `0` | — |
| `moderation_status` | `text` | NOT NULL | `'pending'::text` | — |
| `moderation_note` | `text` | NULL | — | — |
| `reviewed_by` | `uuid` | NULL | — | — |
| `reviewed_at` | `timestamp with time zone` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_photo_path_owner_check`: `CHECK (object_path ~* (((('^'::text || user_id::text) || '/'::text) || photo_id::text) || '\.(jpg|jpeg|png|webp)$'::text))`
- CHECK `singles_profile_photos_display_order_check`: `CHECK (display_order >= 0 AND display_order <= 5)`
- CHECK `singles_profile_photos_moderation_note_check`: `CHECK (moderation_note IS NULL OR length(moderation_note) <= 500)`
- CHECK `singles_profile_photos_moderation_status_check`: `CHECK (moderation_status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text]))`
- FK `singles_profile_photos_reviewed_by_fkey`: `FOREIGN KEY (reviewed_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `singles_profile_photos_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES singles_profiles(user_id) ON DELETE CASCADE`
- PK `singles_profile_photos_pkey`: `PRIMARY KEY (photo_id)`
- UQ `singles_profile_photos_object_path_key`: `UNIQUE (object_path)`
- UQ `singles_profile_photos_user_display_order_unique`: `UNIQUE (user_id, display_order)`

**RLS policies**

- `singles_profile_photos_delete_own` — DELETE; roles: authenticated
- `singles_profile_photos_insert_own` — INSERT; roles: authenticated
- `singles_profile_photos_moderate_super_admin` — UPDATE; roles: authenticated
- `singles_profile_photos_select_authorized` — SELECT; roles: authenticated
- `singles_profile_photos_select_visibility_guard` — SELECT; roles: authenticated

#### `public.singles_profiles`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `user_id` | `uuid` | NOT NULL | — | — |
| `display_name` | `text` | NOT NULL | — | — |
| `gender_identity` | `text` | NOT NULL | — | — |
| `relationship_intention` | `text` | NOT NULL | — | — |
| `christian_declaration` | `boolean` | NOT NULL | `false` | — |
| `bio` | `text` | NULL | — | — |
| `occupation` | `text` | NULL | — | — |
| `interests` | `text[]` | NOT NULL | `ARRAY[]::text[]` | — |
| `country_code` | `character(2)` | NOT NULL | `'UG'::bpchar` | — |
| `region` | `text` | NULL | — | — |
| `district` | `text` | NULL | — | — |
| `profile_status` | `text` | NOT NULL | `'draft'::text` | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |
| `updated_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_profiles_bio_check`: `CHECK (bio IS NULL OR length(bio) <= 600)`
- CHECK `singles_profiles_country_code_check`: `CHECK (country_code ~ '^[A-Z]{2}$'::text)`
- CHECK `singles_profiles_display_name_check`: `CHECK (display_name ~ '[^[:space:]]'::text AND length(btrim(display_name)) >= 2 AND length(btrim(display_name)) <= 60)`
- CHECK `singles_profiles_district_check`: `CHECK (district IS NULL OR length(district) <= 100)`
- CHECK `singles_profiles_gender_identity_check`: `CHECK (gender_identity = ANY (ARRAY['man'::text, 'woman'::text, 'non_binary'::text, 'self_described'::text, 'prefer_not_to_say'::text]))`
- CHECK `singles_profiles_interests_check`: `CHECK (cardinality(interests) <= 20)`
- CHECK `singles_profiles_occupation_check`: `CHECK (occupation IS NULL OR length(occupation) <= 100)`
- CHECK `singles_profiles_profile_status_check`: `CHECK (profile_status = ANY (ARRAY['draft'::text, 'active'::text, 'paused'::text, 'under_review'::text, 'suspended'::text]))`
- CHECK `singles_profiles_region_check`: `CHECK (region IS NULL OR length(region) <= 100)`
- CHECK `singles_profiles_relationship_intention_check`: `CHECK (relationship_intention = ANY (ARRAY['marriage'::text, 'serious_relationship'::text, 'friendship_first'::text]))`
- FK `singles_profiles_user_id_fkey`: `FOREIGN KEY (user_id) REFERENCES singles_age_gate(user_id) ON DELETE CASCADE`
- PK `singles_profiles_pkey`: `PRIMARY KEY (user_id)`

**RLS policies**

- `singles_profiles_insert_own_draft` — INSERT; roles: authenticated
- `singles_profiles_select_own` — SELECT; roles: authenticated
- `singles_profiles_update_own` — UPDATE; roles: authenticated

#### `public.singles_reports`

No meaningful table comment is registered; interpret with its columns, constraints and calling RPCs.

**RLS:** Enabled; **FORCE RLS:** No; **Policies:** 3.

| Column | Type | Nullability | Default | Column note |
|---|---|---|---|---|
| `id` | `uuid` | NOT NULL | `gen_random_uuid()` | — |
| `reporter_user_id` | `uuid` | NOT NULL | — | — |
| `reported_user_id` | `uuid` | NULL | — | — |
| `reason` | `text` | NOT NULL | — | — |
| `details` | `text` | NULL | — | — |
| `report_status` | `text` | NOT NULL | `'open'::text` | — |
| `resolution_note` | `text` | NULL | — | — |
| `reviewed_by` | `uuid` | NULL | — | — |
| `reviewed_at` | `timestamp with time zone` | NULL | — | — |
| `created_at` | `timestamp with time zone` | NOT NULL | `clock_timestamp()` | — |

**Constraints**

- CHECK `singles_reports_details_check`: `CHECK (details IS NULL OR length(details) <= 3000)`
- CHECK `singles_reports_no_self_report`: `CHECK (reported_user_id IS NULL OR reporter_user_id <> reported_user_id)`
- CHECK `singles_reports_reason_check`: `CHECK (reason = ANY (ARRAY['fake_profile'::text, 'underage_concern'::text, 'harassment'::text, 'scam_or_financial_request'::text, 'inappropriate_content'::text, 'other'::text]))`
- CHECK `singles_reports_report_status_check`: `CHECK (report_status = ANY (ARRAY['open'::text, 'reviewing'::text, 'resolved'::text, 'dismissed'::text]))`
- CHECK `singles_reports_resolution_note_check`: `CHECK (resolution_note IS NULL OR length(resolution_note) <= 2000)`
- CHECK `singles_reports_resolution_note_required`: `CHECK ((report_status <> ALL (ARRAY['resolved'::text, 'dismissed'::text])) OR resolution_note IS NOT NULL AND resolution_note ~ '[^[:space:]]'::text)`
- FK `singles_reports_reported_user_id_fkey`: `FOREIGN KEY (reported_user_id) REFERENCES auth.users(id) ON DELETE SET NULL`
- FK `singles_reports_reporter_user_id_fkey`: `FOREIGN KEY (reporter_user_id) REFERENCES auth.users(id) ON DELETE CASCADE`
- FK `singles_reports_reviewed_by_fkey`: `FOREIGN KEY (reviewed_by) REFERENCES auth.users(id) ON DELETE SET NULL`
- PK `singles_reports_pkey`: `PRIMARY KEY (id)`

**RLS policies**

- `singles_reports_insert_own` — INSERT; roles: authenticated
- `singles_reports_select_super_admin` — SELECT; roles: authenticated
- `singles_reports_update_super_admin` — UPDATE; roles: authenticated

## 5. Views

The live Staging catalogue returned 3 public/private views or materialized views. Their output columns are:

### `public.church_directory`

**Kind:** view; **Options:** `security_invoker=true, security_barrier=true`.

| Output column | Type |
|---|---|
| `id` | `uuid` |
| `name` | `text` |
| `location` | `text` |
| `description` | `text` |
| `created_at` | `timestamp with time zone` |
| `latitude` | `numeric(9,6)` |
| `longitude` | `numeric(9,6)` |
| `address` | `text` |
| `logo_url` | `text` |
| `live_stream_id` | `text` |
| `is_live` | `boolean` |

### `public.church_giving_directory`

Read-only public projection of published manual giving instructions for approved churches.

**Kind:** view; **Options:** `security_invoker=true, security_barrier=true`.

| Output column | Type |
|---|---|
| `church_id` | `uuid` |
| `church_name` | `text` |
| `bank_name` | `text` |
| `account_name` | `text` |
| `account_number` | `text` |
| `branch` | `text` |
| `momo_name` | `text` |
| `momo_number` | `text` |
| `airtel_name` | `text` |
| `airtel_number` | `text` |

### `public.church_volunteer_roster`

**Kind:** view; **Options:** `security_barrier=true, security_invoker=true`.

| Output column | Type |
|---|---|
| `id` | `uuid` |
| `title` | `text` |
| `description` | `text` |
| `event_date` | `date` |
| `church_id` | `uuid` |
| `max_capacity` | `integer` |
| `is_active` | `boolean` |

## 6. Notable object families

- Accounting: chart of accounts, funds, departments, periods, journals and lines, budgets, mappings, exchange rates, reconciliations, FX positions/valuations and fiscal-year close.
- Governance and onboarding: church applications/documents/history, leader/request routes and assignments, role audit and private platform allowlist.
- Payments: donations, transactions, subscriptions/invoices, event ticket orders, private ticket check-ins and private donation checkout idempotency.
- Notifications: canonical in-app notifications plus private preferences, push subscriptions, delivery outbox and attempt history.
- Attendance: private schedules, materialized sessions, member attendance records and append-only audit trail. This is separate from public events and ticket check-in.
- Retired Singles Corner: legacy public/private Singles-related tables remain in the database catalogue even though the product module is disabled and removed from active navigation. Their presence is not a request to reactivate them.

## 7. Reconciliation rule

Before adding a new migration, compare the exact target database object to the intended tracked SQL file, including columns, defaults, constraints, grants, policies, triggers and function definitions. Do not treat a migration filename in Git as proof of the live schema. Do not replay or repair migration history in bulk.
