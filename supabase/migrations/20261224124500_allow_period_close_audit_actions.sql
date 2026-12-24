-- Allow the Accounting period close/reopen RPCs to write their documented
-- append-only audit actions. The RPCs already exist, but the original audit
-- action CHECK was not extended when the close/reopen workflow was recovered.
BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
DECLARE
    v_action_definition text;
    v_entity_definition text;
BEGIN
    IF pg_catalog.to_regclass('public.accounting_audit_log') IS NULL THEN
        RAISE EXCEPTION 'Period audit vocabulary requires public.accounting_audit_log.';
    END IF;

    SELECT pg_catalog.pg_get_constraintdef(c.oid)
      INTO v_action_definition
      FROM pg_catalog.pg_constraint c
     WHERE c.conrelid = 'public.accounting_audit_log'::regclass
       AND c.conname = 'accounting_audit_log_action_chk'
       AND c.contype = 'c';

    SELECT pg_catalog.pg_get_constraintdef(c.oid)
      INTO v_entity_definition
      FROM pg_catalog.pg_constraint c
     WHERE c.conrelid = 'public.accounting_audit_log'::regclass
       AND c.conname = 'accounting_audit_log_entity_chk'
       AND c.contype = 'c';

    IF v_action_definition IS NULL OR v_entity_definition IS NULL THEN
        RAISE EXCEPTION 'Expected Accounting audit action/entity constraints are missing; inspect the live schema.';
    END IF;

    IF pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('journal_created')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('reconciliation_completed')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('reconciliation_match_removed')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('currency_enabled')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('fx_valuation_prepared')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('accounting_period_closed')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('accounting_period_reopened')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('fiscal_year_close_prepared')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('fiscal_year_closed')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('native_multicurrency_journals_enabled')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('native_multicurrency_journals_disabled')) = 0 THEN
        RAISE EXCEPTION 'Accounting audit action allowlist differs from the expected native-multicurrency, Reconciliation V2 and period/fiscal-year definition; inspect before extending.';
    END IF;

    IF pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('church_setup')) = 0
       OR pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('accounting_settings')) = 0
       OR pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('fund')) = 0
       OR pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('accounting_period')) = 0
       OR pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('journal')) = 0
       OR pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('source_event')) = 0
       OR pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('reconciliation_account')) = 0
       OR pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('reconciliation_match')) = 0 THEN
        RAISE EXCEPTION 'Accounting audit entity allowlist lacks the expected Accounting/Reconciliation foundation markers; inspect before extending.';
    END IF;
END;
$preflight$;

ALTER TABLE public.accounting_audit_log
    DROP CONSTRAINT accounting_audit_log_action_chk,
    DROP CONSTRAINT accounting_audit_log_entity_chk;

ALTER TABLE public.accounting_audit_log
    ADD CONSTRAINT accounting_audit_log_action_chk
        CHECK (action = ANY (ARRAY[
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
            'native_multicurrency_journals_disabled'
        ]::text[]));


ALTER TABLE public.accounting_audit_log
    ADD CONSTRAINT accounting_audit_log_entity_chk
        CHECK (entity_type = ANY (ARRAY[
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
            'fiscal_year_close'
        ]::text[]));

COMMENT ON CONSTRAINT accounting_audit_log_entity_chk
    ON public.accounting_audit_log IS
    'Explicit allowlist preserving original Accounting, budgeting, native multicurrency, Reconciliation V2 and fiscal-year close audit entities.';

COMMENT ON CONSTRAINT accounting_audit_log_action_chk
    ON public.accounting_audit_log IS
    'Explicit allowlist preserving Accounting, budgeting, native-multicurrency, Reconciliation V2, fiscal-year close and period close/reopen audit actions.';

COMMIT;
