-- Read-only schema contract for the Paid event checkout accounting preflight.
-- Run after 20261208090000_prevent_event_ticket_checkout_without_accounting_readiness.sql
-- on a disposable Supabase schema clone. This test writes no rows.

DO $test$
DECLARE
    v_helper_oid OID;
    v_helper_definition TEXT;
    v_helper_security_definer BOOLEAN;
    v_order_definition TEXT;
BEGIN
    SELECT p.oid, p.prosecdef, pg_get_functiondef(p.oid)
      INTO STRICT v_helper_oid, v_helper_security_definer, v_helper_definition
      FROM pg_proc AS p
      JOIN pg_namespace AS n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'accounting_event_ticket_checkout_is_ready'
       AND pg_get_function_identity_arguments(p.oid) =
           'p_church_id uuid, p_source_currency text, p_source_amount numeric';

    IF v_helper_security_definer IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Accounting checkout readiness helper must be SECURITY DEFINER.';
    END IF;

    IF position('SET search_path TO ''''' IN v_helper_definition) = 0 THEN
        RAISE EXCEPTION 'Accounting checkout readiness helper must pin an empty search_path.';
    END IF;

    IF position('accounting_settings' IN v_helper_definition) = 0
       OR position('setup_completed_at' IN v_helper_definition) = 0
       OR position('accounting_currency_minor_unit' IN v_helper_definition) = 0
       OR position('accounting_select_approved_exchange_rate' IN v_helper_definition) = 0
       OR position('accounting_event_ticket_mappings' IN v_helper_definition) = 0
       OR position('accounting_accounts' IN v_helper_definition) = 0
       OR position('accounting_funds' IN v_helper_definition) = 0
       OR position('accounting_periods' IN v_helper_definition) = 0
       OR position('p.status = ''open''' IN v_helper_definition) = 0
       OR position('p.start_date <= v_business_date' IN v_helper_definition) = 0
       OR position('p.end_date >= v_business_date' IN v_helper_definition) = 0 THEN
        RAISE EXCEPTION 'Accounting checkout preflight is missing one or more ledger readiness checks.';
    END IF;

    IF has_function_privilege('anon', v_helper_oid, 'EXECUTE')
       OR has_function_privilege('authenticated', v_helper_oid, 'EXECUTE') THEN
        RAISE EXCEPTION 'Public and authenticated clients must not execute the internal accounting readiness helper.';
    END IF;

    IF NOT has_function_privilege('service_role', v_helper_oid, 'EXECUTE') THEN
        RAISE EXCEPTION 'Trusted server service_role must be able to execute accounting readiness preflight.';
    END IF;

    SELECT pg_get_functiondef(p.oid)
      INTO STRICT v_order_definition
      FROM pg_proc AS p
      JOIN pg_namespace AS n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'event_ticket_create_order'
       AND pg_get_function_identity_arguments(p.oid) = 'p_event_id uuid';

    IF position('accounting_event_ticket_checkout_is_ready' IN v_order_definition) = 0
       OR position('EVENT_TICKET_ACCOUNTING_NOT_READY' IN v_order_definition) = 0 THEN
        RAISE EXCEPTION 'Event ticket order creation must fail before inserting an order when accounting is not ready.';
    END IF;
END;
$test$;
