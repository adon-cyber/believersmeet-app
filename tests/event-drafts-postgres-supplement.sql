-- Disposable PostgreSQL contract setup for secure event drafts.
-- Run only after event_guest_manual_payment_postgres_fixture.sql,
-- the guest/manual migration, the Pesapal capability supplement/migration,
-- and the Pesapal capability runtime test.

-- The Event Draft migration installs the real, security-reviewed event
-- authorization and pricing RPCs. This fixture supplies only the minimum
-- schema dependencies those functions compile against.
ALTER TABLE public.profiles
    ADD COLUMN role text NOT NULL DEFAULT 'church_admin',
    ADD COLUMN is_approved boolean NOT NULL DEFAULT true;

-- Match the event columns used by the production secure priced-event RPC.
ALTER TABLE public.events
    ALTER COLUMN id SET DEFAULT gen_random_uuid(),
    ADD COLUMN description text,
    ADD COLUMN location text,
    ADD COLUMN created_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
    ADD COLUMN created_by uuid,
    ADD COLUMN bible_link text,
    ADD COLUMN category text,
    ADD COLUMN image_url text,
    ADD COLUMN invited_church_ids uuid[] DEFAULT '{}'::uuid[],
    ADD COLUMN coupon_color text DEFAULT '#2563eb',
    ADD COLUMN user_id uuid DEFAULT auth.uid();

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(
    p_church_id uuid,
    p_as_of timestamptz DEFAULT pg_catalog.statement_timestamp()
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_church_id IS NOT NULL AND p_as_of IS NOT NULL;
$function$;

ALTER FUNCTION private.church_has_subscription_entitlement(uuid,timestamptz) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.church_has_subscription_entitlement(uuid,timestamptz)
    FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO public.profiles (id, church_id, status, is_blocked)
VALUES
 ('00000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','active',false),
 ('00000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000002','active',false);

