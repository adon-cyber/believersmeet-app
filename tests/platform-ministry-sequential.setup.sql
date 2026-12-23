-- Shared disposable PostgreSQL 17 baseline for the five-migration integration contract.
-- Reuses the role/ministry fixture and adds prerequisites for event-currency and
-- merchant-verification migrations. This file never connects to Staging or Production.
\set ON_ERROR_STOP on
\ir role-access-ministry-operations.setup.sql

-- Add the church-owned Pesapal merchant fields used by the event capability gate.
ALTER TABLE public.churches
    ADD COLUMN pesapal_consumer_key text,
    ADD COLUMN pesapal_consumer_secret text;

UPDATE public.churches
SET pesapal_consumer_key = 'test-merchant-key',
    pesapal_consumer_secret = 'test-merchant-secret'
WHERE id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

-- Currency catalogue and church-level accounting enablement are base application
-- objects for both event checkout and the merchant verification conversation.
CREATE TABLE public.accounting_currency_catalog (
    currency_code text PRIMARY KEY,
    currency_name text NOT NULL,
    minor_unit_exponent smallint NOT NULL,
    is_current boolean NOT NULL DEFAULT true,
    is_platform_supported boolean NOT NULL DEFAULT true,
    iso_item_type text NOT NULL DEFAULT 'currency',
    is_fund boolean NOT NULL DEFAULT false,
    valid_from date,
    valid_to date
);

CREATE TABLE public.accounting_church_currencies (
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    currency_code text NOT NULL REFERENCES public.accounting_currency_catalog(currency_code),
    is_enabled boolean NOT NULL DEFAULT false,
    PRIMARY KEY (church_id, currency_code)
);

INSERT INTO public.accounting_currency_catalog (
    currency_code, currency_name, minor_unit_exponent,
    is_current, is_platform_supported, iso_item_type, is_fund
) VALUES
    ('UGX', 'Uganda Shilling', 0, true, true, 'currency', false),
    ('USD', 'US Dollar', 2, true, true, 'currency', false),
    ('KES', 'Kenyan Shilling', 2, true, true, 'currency', false);

INSERT INTO public.accounting_church_currencies (church_id, currency_code, is_enabled)
VALUES
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'UGX', true),
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'USD', true),
    ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'KES', true);

-- Merchant verification uses a private platform-admin allowlist. Add a distinct
-- Super Admin identity so the fixture keeps the Church Admin and platform roles
-- separate, as they are in the actual application.
CREATE TABLE private.platform_admins (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

INSERT INTO auth.users (id, email, email_confirmed_at)
VALUES (
    '90000000-0000-4000-8000-000000000001',
    'platform-admin@example.test',
    pg_catalog.now()
);

INSERT INTO public.profiles (
    id, church_id, role, status, is_blocked, is_verified, full_name, display_name
) VALUES (
    '90000000-0000-4000-8000-000000000001',
    NULL, 'super_admin', 'active', false, true,
    'Platform Super Admin', 'Platform Super Admin'
);

INSERT INTO private.platform_admins (user_id)
VALUES ('90000000-0000-4000-8000-000000000001');

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1
            FROM private.platform_admins AS platform_admin
            WHERE platform_admin.user_id = auth.uid()
       );
$function$;

ALTER FUNCTION public.is_super_admin() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.is_super_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_super_admin() TO authenticated, service_role;

-- The merchant workflow extends the normal notification shape.
ALTER TABLE public.notifications
    ADD COLUMN church_id uuid,
    ADD COLUMN actor_id uuid,
    ADD COLUMN link text;

-- Supabase Storage bucket metadata required by the merchant-evidence migration.
CREATE TABLE storage.buckets (
    id text PRIMARY KEY,
    name text NOT NULL,
    public boolean NOT NULL DEFAULT false,
    file_size_limit bigint,
    allowed_mime_types text[]
);
GRANT SELECT ON storage.buckets TO authenticated;

-- Helpers inherited from the application permission foundation and required
-- by the subsequent platform UX migration.
CREATE OR REPLACE FUNCTION public.is_approved_group_member(p_group_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.group_members AS member
        JOIN public.profiles AS profile
          ON profile.id = member.user_id
        JOIN public.groups AS group_row
          ON group_row.id = member.group_id
        JOIN public.churches AS church
          ON church.id = group_row.church_id
        WHERE member.group_id = p_group_id
          AND member.user_id = auth.uid()
          AND member.status = 'approved'
          AND profile.status = 'active'
          AND COALESCE(profile.is_blocked, false) IS FALSE
          AND profile.church_id = group_row.church_id
          AND church.status = 'approved'
          AND private.church_has_subscription_entitlement(
              group_row.church_id,
              pg_catalog.statement_timestamp()
          )
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_access_direct_message(
    p_sender_id uuid,
    p_receiver_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT auth.uid() IN (p_sender_id, p_receiver_id)
       AND p_sender_id IS NOT NULL
       AND p_receiver_id IS NOT NULL
       AND p_sender_id <> p_receiver_id
       AND EXISTS (
            SELECT 1
            FROM public.profiles AS sender
            JOIN public.churches AS church
              ON church.id = sender.church_id
            JOIN public.profiles AS receiver
              ON receiver.id = p_receiver_id
            WHERE sender.id = p_sender_id
              AND sender.status = 'active'
              AND COALESCE(sender.is_blocked, false) IS FALSE
              AND receiver.status = 'active'
              AND COALESCE(receiver.is_blocked, false) IS FALSE
              AND sender.church_id = receiver.church_id
              AND church.status = 'approved'
       );
$function$;

-- This helper belongs to the pre-existing application permission foundation.
-- The role/ministry fixture does not need it for its own migration, but the
-- subsequent platform UX migration requires it to already exist.
CREATE OR REPLACE FUNCTION private.can_manage_group_membership(p_group_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.groups AS group_row
        WHERE group_row.id = p_group_id
          AND (
              group_row.group_admin_user_id = auth.uid()
              OR public.can_manage_church_content(group_row.church_id)
          )
    );
$function$;

SELECT 'FIVE-MIGRATION INTEGRATION FIXTURE READY' AS result;
