-- M2.4-G1 branch-context options acceptance checks.
-- Read-only. Run after the M2.4-G1 candidate migration on an isolated
-- Staging/Preview database. Never run against Production.

DO $m24g1_acceptance$
DECLARE
    v_function oid := to_regprocedure('public.list_my_active_branch_context_options()');
    v_definition text;
    v_config text[];
BEGIN
    IF v_function IS NULL THEN
        RAISE EXCEPTION 'M2.4-G1 branch context options RPC is missing.';
    END IF;

    SELECT p.prosrc, p.proconfig
      INTO v_definition, v_config
      FROM pg_catalog.pg_proc AS p
     WHERE p.oid = v_function;

    IF NOT (SELECT prosecdef FROM pg_catalog.pg_proc WHERE oid = v_function) THEN
        RAISE EXCEPTION 'M2.4-G1 branch context options RPC must be SECURITY DEFINER.';
    END IF;

    IF NOT ('search_path=""' = ANY(COALESCE(v_config, ARRAY[]::text[]))) THEN
        RAISE EXCEPTION 'M2.4-G1 branch context options RPC must pin an empty search_path.';
    END IF;

    IF has_function_privilege('anon', v_function, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', v_function, 'EXECUTE')
       OR has_function_privilege('service_role', v_function, 'EXECUTE') THEN
        RAISE EXCEPTION 'M2.4-G1 branch context options RPC has an incorrect EXECUTE grant.';
    END IF;

    IF position('auth.uid()' IN v_definition) = 0
       OR position('branch_membership.membership_status = ''active''' IN v_definition) = 0
       OR position('branch_membership.is_approved IS TRUE' IN v_definition) = 0
       OR position('profile_is_blocked_snapshot IS FALSE' IN v_definition) = 0
       OR position('church_has_subscription_entitlement' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'M2.4-G1 branch context options RPC is missing one or more active membership/eligibility checks.';
    END IF;

    IF position('UPDATE public.profiles' IN pg_catalog.upper(v_definition)) > 0
       OR position('SET church_id =' IN v_definition) > 0 THEN
        RAISE EXCEPTION 'M2.4-G1 branch context options RPC must never mutate profiles.church_id.';
    END IF;
END;
$m24g1_acceptance$;
