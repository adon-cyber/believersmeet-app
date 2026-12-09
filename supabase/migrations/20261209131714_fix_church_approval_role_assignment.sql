BEGIN;

-- The installed role-assignment helper accepts (profile_id, role), not a church_id.
-- The approval RPC has already locked and verified that the applicant belongs to
-- p_church_id. Keep the helper's own Super Admin authorization and role audit.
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
    v_updated_rows integer;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status, c.applicant_user_id, c.billing_currency, c.name
      INTO v_status, v_applicant_id, v_billing_currency, v_church_name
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
       SET is_approved = true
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
$function$


COMMIT;
