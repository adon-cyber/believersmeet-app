-- Notify the affected member when their financial role changes.
-- notifications is already in supabase_realtime and has a user_id=auth.uid() SELECT policy.
-- The notification is inserted by a postgres-owned trigger, never by the browser.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Preflight failed: execute this migration as postgres';
    END IF;

    IF pg_catalog.to_regclass('public.church_financial_user_roles') IS NULL
       OR pg_catalog.to_regclass('public.church_financial_roles') IS NULL
       OR pg_catalog.to_regclass('public.notifications') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: financial role and notification tables are required';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_publication_tables
         WHERE pubname = 'supabase_realtime'
           AND schemaname = 'public'
           AND tablename = 'notifications'
    ) THEN
        RAISE EXCEPTION 'Preflight failed: public.notifications must be in supabase_realtime';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_class AS relation
          JOIN pg_catalog.pg_namespace AS namespace
            ON namespace.oid = relation.relnamespace
         WHERE namespace.nspname = 'public'
           AND relation.relname = 'notifications'
           AND relation.relrowsecurity IS TRUE
    ) THEN
        RAISE EXCEPTION 'Preflight failed: notifications row-level security must be enabled';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_policies AS policy
         WHERE policy.schemaname = 'public'
           AND policy.tablename = 'notifications'
           AND policy.policyname = 'notifications_select_own'
           AND policy.cmd = 'SELECT'
           AND policy.qual ILIKE '%user_id%'
           AND policy.qual ILIKE '%auth.uid%'
    ) THEN
        RAISE EXCEPTION 'Preflight failed: notifications must retain its user-only SELECT policy';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.pg_policies AS policy
         WHERE policy.schemaname = 'public'
           AND policy.tablename = 'notifications'
           AND policy.cmd = 'INSERT'
           AND 'authenticated' = ANY(policy.roles)
    ) THEN
        RAISE EXCEPTION 'Preflight failed: authenticated clients must not insert arbitrary notifications';
    END IF;

    IF pg_catalog.to_regprocedure('public.notify_church_financial_role_change()') IS NOT NULL
       OR EXISTS (
           SELECT 1
             FROM pg_catalog.pg_trigger
            WHERE tgname = 'trg_notify_church_financial_role_change'
              AND tgrelid = 'public.church_financial_user_roles'::regclass
              AND NOT tgisinternal
       ) THEN
        RAISE EXCEPTION 'Preflight failed: financial role notification objects already exist';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.notify_church_financial_role_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid;
    v_church_id uuid;
    v_role_id uuid;
    v_actor_id uuid;
    v_role_name text;
    v_action text;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_user_id := NEW.user_id;
        v_church_id := NEW.church_id;
        v_role_id := NEW.role_id;
        v_actor_id := NEW.granted_by;
        v_action := 'granted';
    ELSIF TG_OP = 'UPDATE' THEN
        -- Only a first transition from active to revoked should notify.
        IF OLD.revoked_at IS NOT NULL OR NEW.revoked_at IS NULL THEN
            RETURN NEW;
        END IF;

        v_user_id := NEW.user_id;
        v_church_id := NEW.church_id;
        v_role_id := NEW.role_id;
        v_actor_id := NEW.revoked_by;
        v_action := 'revoked';
    ELSE
        RETURN NEW;
    END IF;

    IF v_user_id IS NULL OR v_church_id IS NULL OR v_role_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT financial_role.display_name
      INTO v_role_name
      FROM public.church_financial_roles AS financial_role
     WHERE financial_role.id = v_role_id;

    v_role_name := COALESCE(NULLIF(pg_catalog.btrim(v_role_name), ''), 'financial');

    INSERT INTO public.notifications (
        user_id,
        title,
        message,
        is_read,
        type,
        actor_id,
        church_id,
        link
    )
    VALUES (
        v_user_id,
        CASE
            WHEN v_action = 'granted' THEN 'Financial role assigned'
            ELSE 'Financial role removed'
        END,
        CASE
            WHEN v_action = 'granted'
                THEN 'You have been assigned the ' || v_role_name || ' role. Your Accounting workspace will refresh with the updated access.'
            ELSE
                'Your ' || v_role_name || ' role has been removed. Your Accounting workspace will refresh with the updated access.'
        END,
        false,
        'financial_role',
        v_actor_id,
        v_church_id,
        'accounting.html'
    );

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.notify_church_financial_role_change() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.notify_church_financial_role_change()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_notify_church_financial_role_change
AFTER INSERT OR UPDATE OF revoked_at
ON public.church_financial_user_roles
FOR EACH ROW
EXECUTE FUNCTION public.notify_church_financial_role_change();

COMMENT ON FUNCTION public.notify_church_financial_role_change() IS
    'Creates a user-scoped Realtime notification after a financial role is granted or revoked. The browser cannot execute this function or choose the notification recipient.';

COMMIT;
