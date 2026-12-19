-- BelieversMeet: make Church Admin public identity church-first.
-- Church Admin login accounts remain individual security principals, but
-- their public profile identity is the approved church name and church logo.
-- Apply to Staging first; this migration is additive and does not delete accounts.

BEGIN;

-- 1. Approved Church Admin profiles represent their church, not the applicant.
CREATE OR REPLACE FUNCTION public.approve_church_application(p_church_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_status text;
    v_applicant_id uuid;
    v_applicant_church_id uuid;
    v_applicant_role text;
    v_applicant_status text;
    v_applicant_is_blocked boolean;
    v_trial_start timestamptz;
    v_trial_end timestamptz;
    v_billing_currency text;
    v_base_fee numeric(18,2);
    v_additional_member_fee numeric(18,2);
    v_church_name text;
    v_church_logo_url text;
    v_updated_rows integer;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status, c.applicant_user_id, c.billing_currency, c.name, c.logo_url
      INTO v_status, v_applicant_id, v_billing_currency, v_church_name, v_church_logo_url
      FROM public.churches AS c
     WHERE c.id = p_church_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church registration request not found.';
    END IF;

    IF v_status IS NULL
       OR v_status NOT IN ('pending', 'changes requested', 'changes_requested')
    THEN
        RAISE EXCEPTION 'This church registration is not awaiting review.';
    END IF;

    IF v_applicant_id IS NULL THEN
        RAISE EXCEPTION 'This record has no registration applicant.';
    END IF;

    SELECT p.church_id, p.role, p.status, COALESCE(p.is_blocked, false)
      INTO v_applicant_church_id, v_applicant_role, v_applicant_status, v_applicant_is_blocked
      FROM public.profiles AS p
     WHERE p.id = v_applicant_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_applicant_church_id IS DISTINCT FROM p_church_id
       OR v_applicant_role IS DISTINCT FROM 'member'
       OR v_applicant_status IS DISTINCT FROM 'active'
       OR v_applicant_is_blocked IS TRUE
    THEN
        RAISE EXCEPTION 'The applicant must be an active, unblocked member linked to this application.';
    END IF;

    SELECT pc.monthly_base_fee, pc.monthly_additional_member_fee
      INTO v_base_fee, v_additional_member_fee
      FROM public.subscription_price_catalog AS pc
     WHERE pc.currency = v_billing_currency
       AND pc.is_enabled IS TRUE
       AND pc.monthly_base_fee IS NOT NULL
       AND pc.monthly_additional_member_fee IS NOT NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Subscription pricing is not configured for currency %. Configure an approved price before approving this church.',
            COALESCE(v_billing_currency, '(not selected)');
    END IF;

    -- Retain the audited role-assignment helper and its Super Admin checks.
    PERFORM public.assign_profile_role(v_applicant_id, 'church_admin');

    v_trial_start := pg_catalog.clock_timestamp();
    v_trial_end := v_trial_start + INTERVAL '60 days';

    UPDATE public.churches
       SET status = 'approved',
           subscription_status = 'trial',
           trial_ends_at = v_trial_end,
           admin_feedback = NULL
     WHERE id = p_church_id;

    UPDATE public.profiles AS p
       SET is_approved = true,
           full_name = v_church_name,
           avatar_url = v_church_logo_url
     WHERE p.id = v_applicant_id
       AND p.church_id = p_church_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false;

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows <> 1 THEN
        RAISE EXCEPTION 'The approved church applicant could not be marked as approved.'
            USING ERRCODE = '42501';
    END IF;

    -- Some profile versions have display_name in addition to full_name.
    -- Keep that public-facing field aligned without assuming it exists everywhere.
    IF EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'profiles'
           AND column_name = 'display_name'
    ) THEN
        EXECUTE 'UPDATE public.profiles SET display_name = $1 WHERE id = $2'
           USING v_church_name, v_applicant_id;
    END IF;

    INSERT INTO public.church_subscriptions (
        church_id, plan_name, currency, base_fee, included_members,
        additional_member_fee, billing_interval, status, trial_starts_at,
        trial_ends_at, next_invoice_at, grace_period_days, is_internal_test
    )
    VALUES (
        p_church_id, 'standard', v_billing_currency, v_base_fee, 100,
        v_additional_member_fee, 'monthly', 'trial', v_trial_start,
        v_trial_end, v_trial_end, 7, false
    )
    ON CONFLICT (church_id) DO UPDATE
       SET plan_name = EXCLUDED.plan_name,
           currency = EXCLUDED.currency,
           base_fee = EXCLUDED.base_fee,
           included_members = EXCLUDED.included_members,
           additional_member_fee = EXCLUDED.additional_member_fee,
           billing_interval = EXCLUDED.billing_interval,
           status = EXCLUDED.status,
           trial_starts_at = EXCLUDED.trial_starts_at,
           trial_ends_at = EXCLUDED.trial_ends_at,
           next_invoice_at = EXCLUDED.next_invoice_at,
           grace_period_days = EXCLUDED.grace_period_days,
           is_internal_test = EXCLUDED.is_internal_test;

    INSERT INTO public.notifications (
        user_id, church_id, title, message, type, is_read, actor_id, link
    )
    VALUES (
        v_applicant_id,
        p_church_id,
        'Church application approved',
        'Your church "' || v_church_name || '" has been approved. Your 60-day free trial has started and your account is now the first Church Admin.',
        'church_application',
        false,
        v_actor_id,
        '/church-status.html'
    );
END;
$function$;

-- 2. Keep current Church Admin profile identity synchronized when the church
--    name or logo changes through an approved church-management workflow.
CREATE OR REPLACE FUNCTION public.sync_church_admin_public_identity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    UPDATE public.profiles AS p
       SET full_name = NEW.name,
           avatar_url = NEW.logo_url
     WHERE p.id = NEW.applicant_user_id
        OR (p.church_id = NEW.id AND p.role = 'church_admin');

    IF EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'profiles'
           AND column_name = 'display_name'
    ) THEN
        EXECUTE
            'UPDATE public.profiles SET display_name = $1 WHERE id = $4 OR (church_id = $2 AND role = $3)'
        USING NEW.name, NEW.id, 'church_admin', NEW.applicant_user_id;
    END IF;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.sync_church_admin_public_identity()
FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_sync_church_admin_public_identity_insert ON public.churches;
CREATE TRIGGER trg_sync_church_admin_public_identity_insert
AFTER INSERT ON public.churches
FOR EACH ROW
EXECUTE FUNCTION public.sync_church_admin_public_identity();

DROP TRIGGER IF EXISTS trg_sync_church_admin_public_identity_update ON public.churches;
CREATE TRIGGER trg_sync_church_admin_public_identity_update
AFTER UPDATE OF name, logo_url ON public.churches
FOR EACH ROW
WHEN (OLD.name IS DISTINCT FROM NEW.name OR OLD.logo_url IS DISTINCT FROM NEW.logo_url)
EXECUTE FUNCTION public.sync_church_admin_public_identity();

-- 3. Church admins update the church logo through a permission-checked RPC.
--    The browser never receives direct UPDATE access to public.churches.
CREATE OR REPLACE FUNCTION public.update_church_branding(
    p_church_id uuid,
    p_logo_url text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_logo_url text := NULLIF(pg_catalog.btrim(COALESCE(p_logo_url, '')), '');
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_church_id IS NULL THEN
        RAISE EXCEPTION 'A church identifier is required.'
            USING ERRCODE = '22023';
    END IF;

    IF v_logo_url IS NOT NULL
       AND (pg_catalog.char_length(v_logo_url) > 1200 OR v_logo_url !~* '^https://') THEN
        RAISE EXCEPTION 'Church logo must be an HTTPS URL no longer than 1200 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_church_content(p_church_id) THEN
        RAISE EXCEPTION 'You are not authorized to update this church brand.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.churches
       SET logo_url = v_logo_url
     WHERE id = p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church not found.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION public.update_church_branding(uuid, text)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_church_branding(uuid, text)
TO authenticated;

COMMENT ON FUNCTION public.update_church_branding(uuid, text) IS
'Updates only the church logo after checking the caller can manage that church.';

-- 4. Convert existing approved Church Admin profiles to the church public identity.
--    Account IDs, login emails, passwords, permissions and audit history are preserved.
UPDATE public.profiles AS p
   SET full_name = c.name,
       avatar_url = c.logo_url
  FROM public.churches AS c
 WHERE p.id = c.applicant_user_id
    OR (p.church_id = c.id AND p.role = 'church_admin');

DO $migration$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'profiles'
           AND column_name = 'display_name'
    ) THEN
        EXECUTE $sql$
            UPDATE public.profiles AS p
               SET display_name = c.name
              FROM public.churches AS c
             WHERE p.id = c.applicant_user_id
                OR (p.church_id = c.id AND p.role = 'church_admin')
        $sql$;
    END IF;
END;
$migration$;

COMMIT;

;
