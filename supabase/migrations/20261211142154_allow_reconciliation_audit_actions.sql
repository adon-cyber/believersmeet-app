-- Extend the immutable Accounting audit vocabulary for Reconciliation V2.
-- The reconciliation RPCs already emit these action/entity values. The original
-- allowlists from the Accounting double-entry foundation omitted them, causing
-- account registration and subsequent reconciliation audit writes to fail.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
DECLARE
    v_action_definition text;
    v_entity_definition text;
BEGIN
    IF pg_catalog.to_regclass('public.accounting_audit_log') IS NULL THEN
        RAISE EXCEPTION 'Reconciliation audit vocabulary requires public.accounting_audit_log.';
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
        RAISE EXCEPTION 'Expected Accounting audit action/entity allowlists are missing; inspect the live schema instead of guessing.';
    END IF;

    IF pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('journal_created')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('payment_event_recorded')) = 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('reconciliation_account_created')) > 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('reconciliation_account_updated')) > 0
       OR pg_catalog.strpos(v_action_definition, pg_catalog.quote_literal('reconciliation_account_deactivated')) > 0 THEN
        RAISE EXCEPTION 'Accounting audit action allowlist differs from the expected pre-Reconciliation V2 definition; inspect before extending.';
    END IF;

    -- Check stable pre-existing Accounting entity markers. Do not reject
    -- partial or forward-compatible reconciliation entity values here: this
    -- migration replaces the named CHECK with the complete canonical allowlist
    -- below, preserving all previously supported journal/payment entities.
    IF pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('source_event')) = 0
       OR pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('accounting_period')) = 0
       OR pg_catalog.strpos(v_entity_definition, pg_catalog.quote_literal('journal')) = 0 THEN
        RAISE EXCEPTION 'Accounting audit entity allowlist differs from the expected journal/source-event foundation; inspect before extending.';
    END IF;
END;
$preflight$;

ALTER TABLE public.accounting_audit_log
    DROP CONSTRAINT accounting_audit_log_action_chk,
    DROP CONSTRAINT accounting_audit_log_entity_chk;

ALTER TABLE public.accounting_audit_log
    ADD CONSTRAINT accounting_audit_log_action_chk
        CHECK (action IN (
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
            'reconciliation_account_created',
            'reconciliation_account_updated',
            'reconciliation_account_deactivated',
            'reconciliation_statement_imported',
            'reconciliation_statement_voided',
            'reconciliation_created',
            'reconciliation_submitted',
            'reconciliation_approved',
            'reconciliation_returned',
            'reconciliation_cancelled',
            'reconciliation_completed',
            'reconciliation_match_created',
            'reconciliation_match_removed'
        )),
    ADD CONSTRAINT accounting_audit_log_entity_chk
        CHECK (entity_type IN (
            'church_setup',
            'accounting_settings',
            'department',
            'fund',
            'account',
            'accounting_period',
            'journal',
            'giving_category_mapping',
            'source_event',
            'reconciliation_account',
            'reconciliation_statement',
            'reconciliation',
            'reconciliation_match'
        ));

COMMIT;
