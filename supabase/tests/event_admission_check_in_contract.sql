-- Read-only contract checks for Paid-ticket and Free-coupon check-in.
-- Run after 20261208120000_add_event_admission_check_in.sql on a disposable Supabase clone.

DO $test$
DECLARE
    v_function_oid OID;
    v_definition TEXT;
    v_security_definer BOOLEAN;
    v_rls_enabled BOOLEAN;
    v_policy_count INTEGER;
    v_constraint_count INTEGER;
BEGIN
    SELECT c.relrowsecurity
      INTO STRICT v_rls_enabled
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'event_admission_check_ins';

    IF v_rls_enabled IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Admission check-in table must have RLS enabled.';
    END IF;

    SELECT count(*)
      INTO v_policy_count
      FROM pg_policies
     WHERE schemaname = 'public'
       AND tablename = 'event_admission_check_ins';

    IF v_policy_count <> 0 THEN
        RAISE EXCEPTION 'Admission check-in table must not expose direct client read/write policies.';
    END IF;

    IF has_table_privilege('authenticated', 'public.event_admission_check_ins', 'SELECT')
       OR has_table_privilege('authenticated', 'public.event_admission_check_ins', 'INSERT')
       OR has_table_privilege('anon', 'public.event_admission_check_ins', 'SELECT')
       OR has_table_privilege('anon', 'public.event_admission_check_ins', 'INSERT') THEN
        RAISE EXCEPTION 'Clients must access admission check-ins only through the secure RPC.';
    END IF;

    SELECT count(*)
      INTO v_constraint_count
      FROM pg_constraint
     WHERE conrelid = 'public.event_admission_check_ins'::regclass
       AND contype IN ('u', 'c');

    IF v_constraint_count < 5 THEN
        RAISE EXCEPTION 'Admission check-in table is missing source exclusivity or duplicate-prevention constraints.';
    END IF;

    SELECT p.oid, p.prosecdef, pg_get_functiondef(p.oid)
      INTO STRICT v_function_oid, v_security_definer, v_definition
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'check_in_event_admission'
       AND pg_get_function_identity_arguments(p.oid) = 'p_event_id uuid, p_admission_reference text';

    IF v_security_definer IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Admission check-in RPC must be SECURITY DEFINER.';
    END IF;

    IF position('SET search_path TO ''''' IN v_definition) = 0
       OR position('auth.uid()' IN v_definition) = 0
       OR position('can_manage_event' IN v_definition) = 0
       OR position('payment_status' IN v_definition) = 0
       OR position('ticket_status' IN v_definition) = 0
       OR position('ticket_revoked_at' IN v_definition) = 0
       OR position('pricing_type' IN v_definition) = 0
       OR position('is_free' IN v_definition) = 0
       OR position('amount_paid' IN v_definition) = 0
       OR position('ON CONFLICT DO NOTHING' IN v_definition) = 0
       OR position('already_checked_in' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Check-in RPC is missing manager, payment, Free pricing, revocation or idempotency checks.';
    END IF;

    IF has_function_privilege('anon', v_function_oid, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', v_function_oid, 'EXECUTE') THEN
        RAISE EXCEPTION 'Only authenticated members may invoke the manager-checked check-in RPC.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_proc AS p
          JOIN pg_namespace AS n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname = 'get_event_admission_check_ins'
           AND pg_get_function_identity_arguments(p.oid) = 'p_event_id uuid'
           AND p.prosecdef IS TRUE
           AND position('can_manage_event' IN pg_get_functiondef(p.oid)) > 0
    ) THEN
        RAISE EXCEPTION 'Manager-only admission check-in history RPC is missing.';
    END IF;

    IF has_function_privilege('anon', 'public.get_event_admission_check_ins(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.get_event_admission_check_ins(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Only authenticated users may invoke event-manager-checked check-in history.';
    END IF;
END;
$test$;
