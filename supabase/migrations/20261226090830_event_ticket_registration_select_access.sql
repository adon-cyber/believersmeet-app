BEGIN;

DO $preflight$
DECLARE
    v_rls_enabled boolean;
BEGIN
    IF to_regclass('public.event_registrations') IS NULL THEN
        RAISE EXCEPTION 'Event ticket pass visibility requires public.event_registrations.';
    END IF;

    SELECT c.relrowsecurity
      INTO v_rls_enabled
      FROM pg_class AS c
     WHERE c.oid = 'public.event_registrations'::regclass;

    IF v_rls_enabled IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Refusing to grant registration reads while row-level security is disabled.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_policies AS policy
         WHERE policy.schemaname = 'public'
           AND policy.tablename = 'event_registrations'
           AND policy.policyname = 'event_registrations_read_own_or_managed'
           AND policy.cmd = 'SELECT'
           AND 'authenticated' = ANY(policy.roles)
    ) THEN
        RAISE EXCEPTION 'Refusing to grant registration reads without the authenticated own-or-event-manager SELECT policy.';
    END IF;
END
$preflight$;

-- The member ticket page first reads only the signed-in buyer's own orders,
-- then resolves the matching issued registration row. The existing RLS policy
-- limits registration rows to an active, unblocked owner or an authorised event
-- manager. RLS is row access control; the Data API also needs an explicit grant.
REVOKE SELECT ON TABLE public.event_registrations FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.event_registrations TO authenticated;

-- No INSERT, UPDATE, DELETE, service_role or anon privilege is added here.
COMMIT;
