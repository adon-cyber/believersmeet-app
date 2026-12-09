-- Read-only contract for a buyer's own pending event-ticket tracking lookup.
-- Run after 20261208110000_allow_member_to_recheck_own_event_ticket_payment.sql
-- on a disposable Supabase clone. This does not read application rows.

DO $test$
DECLARE
    v_oid OID;
    v_definition TEXT;
    v_security_definer BOOLEAN;
BEGIN
    SELECT p.oid, p.prosecdef, pg_get_functiondef(p.oid)
      INTO STRICT v_oid, v_security_definer, v_definition
      FROM pg_proc AS p
      JOIN pg_namespace AS n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'get_my_event_ticket_pesapal_tracking_id'
       AND pg_get_function_identity_arguments(p.oid) = 'p_merchant_reference text';

    IF v_security_definer IS DISTINCT FROM TRUE
       OR position('SET search_path TO ''''' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Own-ticket tracking lookup must be SECURITY DEFINER with an empty search_path.';
    END IF;

    IF position('o.buyer_user_id = auth.uid()' IN v_definition) = 0
       OR position('is_current_user_active()' IN v_definition) = 0
       OR position('o.payment_status = ''PENDING''' IN v_definition) = 0
       OR position('o.ticket_status = ''NOT_ISSUED''' IN v_definition) = 0
       OR position('o.merchant_reference' IN v_definition) = 0
       OR position('t.pesapal_tracking_id' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Tracking lookup must be limited to the authenticated buyer own active pending ticket order.';
    END IF;

    IF has_function_privilege('anon', v_oid, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', v_oid, 'EXECUTE') THEN
        RAISE EXCEPTION 'Only authenticated buyers should execute the own-ticket tracking lookup.';
    END IF;
END;
$test$;
