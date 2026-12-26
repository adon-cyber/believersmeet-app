-- P2.1 trusted retention scheduler entry point.
-- The cron job runs as the database owner (postgres). This SECURITY DEFINER
-- wrapper supplies the service-role claim only for the two narrowly scoped
-- retention RPCs, then restores the caller's prior request claims.
-- No browser/API role is granted EXECUTE on this wrapper.

BEGIN;

CREATE OR REPLACE FUNCTION public.run_pastoral_care_retention_job()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_previous_role text := pg_catalog.current_setting('request.jwt.claim.role', true);
    v_previous_claims text := pg_catalog.current_setting('request.jwt.claims', true);
    v_deleted integer;
BEGIN
    -- Only a trusted database-owned scheduler can execute this ungranted
    -- SECURITY DEFINER wrapper. Keep the service-role claim transaction-local.
    PERFORM pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
    PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

    PERFORM public.set_pastoral_care_retention_scheduler_configured(true);
    v_deleted := public.purge_expired_pastoral_care_requests(2000);

    -- Do not leak the elevated claim into any subsequent work in this session.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.role',
        COALESCE(v_previous_role, ''),
        true
    );
    PERFORM pg_catalog.set_config(
        'request.jwt.claims',
        COALESCE(v_previous_claims, ''),
        true
    );

    RETURN COALESCE(v_deleted, 0);
END;
$function$;

ALTER FUNCTION public.run_pastoral_care_retention_job() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.run_pastoral_care_retention_job()
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON FUNCTION public.run_pastoral_care_retention_job() IS
    'Database-owner-only scheduled entry point. Temporarily supplies a transaction-local service-role claim for scheduler attestation and bounded retention purge, restores prior request claims, and returns the number of expired requests removed.';

COMMIT;
