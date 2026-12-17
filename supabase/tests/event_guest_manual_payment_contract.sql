-- Read-only schema contract for event guest/manual ticket payment workflow.
-- Run only after this migration on a disposable database with the existing app schema.

DO $test$
DECLARE v_oid oid; v_definition text;
BEGIN
  IF NOT EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='public'
      AND table_name='event_ticket_orders' AND column_name='buyer_user_id' AND is_nullable='YES') THEN
    RAISE EXCEPTION 'Ticket order member identity must be nullable for guest orders.';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='private' AND c.relname='event_ticket_guest_attendees' AND c.relrowsecurity)
     OR NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='private' AND c.relname='event_ticket_manual_payments' AND c.relrowsecurity)
     OR NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='private' AND c.relname='event_ticket_guest_checkins' AND c.relrowsecurity) THEN
    RAISE EXCEPTION 'Private guest/payment/check-in tables must have RLS enabled.';
  END IF;
  SELECT p.oid INTO STRICT v_oid FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public' AND p.proname='approve_event_ticket_manual_payment'
      AND pg_get_function_identity_arguments(p.oid)='p_payment_id uuid, p_reason text';
  IF has_function_privilege('anon',v_oid,'EXECUTE') OR NOT has_function_privilege('authenticated',v_oid,'EXECUTE') THEN
    RAISE EXCEPTION 'Approval RPC execute grants are not restricted to authenticated users.';
  END IF;
  SELECT pg_get_functiondef(p.oid) INTO STRICT v_definition FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public' AND p.proname='event_ticket_check_in'
      AND pg_get_function_identity_arguments(p.oid)='p_event_id uuid, p_ticket_reference text';
  IF position('BM-GUEST-TKT-' IN v_definition)=0 OR position('event_ticket_guest_checkins' IN v_definition)=0 THEN
    RAISE EXCEPTION 'Guest ticket check-in path is missing.';
  END IF;
  SELECT p.oid INTO STRICT v_oid FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public' AND p.proname='get_event_ticket_manual_payment_inbox'
      AND pg_get_function_identity_arguments(p.oid)='p_event_id uuid, p_status text';
  IF has_function_privilege('anon',v_oid,'EXECUTE') OR NOT has_function_privilege('authenticated',v_oid,'EXECUTE') THEN
    RAISE EXCEPTION 'Manual payment inbox grants are not restricted to authenticated users.';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_trigger t WHERE t.tgrelid='public.transactions'::regclass
      AND t.tgname='transactions_capture_manual_event_ticket_accounting' AND NOT t.tgisinternal) THEN
    RAISE EXCEPTION 'Manual payment completion accounting trigger is missing.';
  END IF;
END;
$test$;
