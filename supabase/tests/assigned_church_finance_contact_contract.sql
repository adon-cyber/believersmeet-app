-- Contract checks for the church-scoped Finance contact RPC.
-- Run after applying 20261207170000_secure_assigned_church_finance_contact_rpc.sql
-- on a fresh disposable database. This script does not mutate application data.

DO $test$
DECLARE
    v_definition TEXT;
    v_security_definer BOOLEAN;
BEGIN
    SELECT pg_get_functiondef(p.oid), p.prosecdef
      INTO v_definition, v_security_definer
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'get_assigned_church_finance_contact'
       AND pg_get_function_identity_arguments(p.oid) = '';

    IF v_definition IS NULL THEN
        RAISE EXCEPTION 'get_assigned_church_finance_contact() is missing.';
    END IF;
    IF NOT v_security_definer THEN
        RAISE EXCEPTION 'Finance contact resolver must be SECURITY DEFINER.';
    END IF;
    IF position('auth.uid()' IN v_definition) = 0
       OR position('church_financial_user_roles' IN v_definition) = 0
       OR position('revoked_at' IN v_definition) = 0
       OR position('can_access_direct_message' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Finance contact resolver is missing an identity, assignment, revocation or direct-message scope check.';
    END IF;
    IF has_function_privilege('anon', 'public.get_assigned_church_finance_contact()', 'EXECUTE') THEN
        RAISE EXCEPTION 'Anonymous users must not execute the Finance contact resolver.';
    END IF;
    IF NOT has_function_privilege('authenticated', 'public.get_assigned_church_finance_contact()', 'EXECUTE') THEN
        RAISE EXCEPTION 'Authenticated members must be able to execute the Finance contact resolver.';
    END IF;
END;
$test$;
