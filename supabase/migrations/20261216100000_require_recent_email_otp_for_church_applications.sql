-- Require a recent mailbox OTP proof for new and resubmitted Church Admin applications.
-- A confirmed address alone or a password session is not sufficient.

BEGIN;

CREATE OR REPLACE FUNCTION private.assert_recent_email_otp()
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_email_confirmed boolean := false;
    v_recent_email_otp boolean := false;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before submitting your church application.'
            USING ERRCODE = '42501';
    END IF;

    SELECT (u.email_confirmed_at IS NOT NULL)
      INTO v_email_confirmed
      FROM auth.users AS u
     WHERE u.id = v_actor_id;

    IF COALESCE(v_email_confirmed, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'Verify your email address before submitting your church application.'
            USING ERRCODE = '42501';
    END IF;

    SELECT EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(
              COALESCE(auth.jwt() -> 'amr', '[]'::jsonb)
          ) AS auth_method(item)
         WHERE auth_method.item ->> 'method' IN ('otp', 'email/signup', 'magiclink')
           AND CASE
               WHEN pg_catalog.jsonb_typeof(auth_method.item -> 'timestamp') = 'number'
               THEN pg_catalog.to_timestamp(
                   (auth_method.item ->> 'timestamp')::double precision
               ) >= pg_catalog.statement_timestamp() - INTERVAL '15 minutes'
               ELSE false
           END
    )
    INTO v_recent_email_otp;

    IF v_recent_email_otp IS NOT TRUE THEN
        RAISE EXCEPTION 'Enter a fresh six-digit email verification code before submitting your church application.'
            USING ERRCODE = '42501';
    END IF;
END;
$function$;

REVOKE ALL ON FUNCTION private.assert_recent_email_otp()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.submit_church_application(p_name text, p_location text, p_address text, p_logo_url text, p_admin_position text, p_country_code text, p_billing_currency text)
 RETURNS TABLE(church_id uuid, join_code text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_role text;
    v_profile_church_id uuid;
    v_is_admin boolean;
    v_is_blocked boolean;
    v_status text;
    v_church_id uuid;
    v_join_code text;
    v_prefix text;
    v_country_code text := NULLIF(pg_catalog.upper(pg_catalog.btrim(COALESCE(p_country_code, ''))), '');
    v_billing_currency text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_billing_currency, '')));
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before submitting a church application.';
    END IF;

    PERFORM private.assert_recent_email_otp();

    IF p_name IS NULL OR pg_catalog.btrim(p_name) = '' THEN
        RAISE EXCEPTION 'Church name is required.';
    END IF;

    -- New registration forms must provide a country. The legacy five-argument
    -- wrapper intentionally passes NULL so existing cached clients can continue
    -- registering with UGX without inventing a country code.
    IF v_country_code IS NULL THEN
        IF v_billing_currency <> 'UGX' THEN
            RAISE EXCEPTION 'A country code is required for non-UGX registration.';
        END IF;
    ELSIF v_country_code !~ '^[A-Z]{2}$' THEN
        RAISE EXCEPTION 'A valid two-letter country code is required.';
    END IF;

    IF v_billing_currency NOT IN ('UGX', 'KES', 'TZS', 'USD') THEN
        RAISE EXCEPTION 'Unsupported billing currency. Choose UGX, KES, TZS or USD.';
    END IF;

    SELECT p.role, p.church_id, p.is_admin, p.is_blocked, p.status
      INTO v_profile_role, v_profile_church_id, v_is_admin, v_is_blocked, v_status
      FROM public.profiles AS p
     WHERE p.id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your profile is not ready. Please try again after signing in.';
    END IF;

    IF v_profile_role IS DISTINCT FROM 'member'
       OR COALESCE(v_is_admin, false)
       OR COALESCE(v_is_blocked, false)
       OR v_status IS DISTINCT FROM 'active'
       OR v_profile_church_id IS NOT NULL THEN
        RAISE EXCEPTION 'This account is not eligible to submit a new church application.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.churches AS c
         WHERE c.applicant_user_id = v_actor_id
           AND c.status IN ('pending', 'changes requested', 'approved')
    ) THEN
        RAISE EXCEPTION 'You already have a pending or approved church application.';
    END IF;

    v_prefix := pg_catalog.upper(
        pg_catalog.substr(
            pg_catalog.regexp_replace(p_name, '[^a-zA-Z0-9]', '', 'g'), 1, 4
        )
    );
    IF v_prefix = '' THEN
        v_prefix := 'CHUR';
    END IF;

    LOOP
        v_join_code := v_prefix || pg_catalog.upper(
            pg_catalog.substr(
                pg_catalog.md5(
                    pg_catalog.random()::text || pg_catalog.clock_timestamp()::text
                ), 1, 6
            )
        );
        EXIT WHEN NOT EXISTS (
            SELECT 1 FROM public.churches AS c WHERE c.join_code = v_join_code
        );
    END LOOP;

    INSERT INTO public.churches (
        name, location, address, join_code, applicant_user_id,
        subscription_status, trial_ends_at, logo_url, status,
        country_code, billing_currency
    )
    VALUES (
        pg_catalog.btrim(p_name),
        NULLIF(pg_catalog.btrim(COALESCE(p_location, '')), ''),
        NULLIF(pg_catalog.btrim(COALESCE(p_address, '')), ''),
        v_join_code,
        v_actor_id,
        'pending_trial',
        NULL,
        NULLIF(pg_catalog.btrim(COALESCE(p_logo_url, '')), ''),
        'pending',
        v_country_code,
        v_billing_currency
    )
    RETURNING id INTO v_church_id;

    INSERT INTO private.profile_church_link_authorizations (
        backend_pid, transaction_id, actor_id, target_profile_id, church_id,
        membership_approval_value
    )
    VALUES (
        pg_catalog.pg_backend_pid(),
        pg_catalog.txid_current(),
        v_actor_id,
        v_actor_id,
        v_church_id,
        false
    );

    UPDATE public.profiles
       SET church_id = v_church_id,
           is_approved = false,
           position = NULLIF(pg_catalog.btrim(COALESCE(p_admin_position, '')), '')
     WHERE id = v_actor_id;

    RETURN QUERY SELECT v_church_id, v_join_code;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.resubmit_church_application(p_name text, p_location text, p_address text, p_logo_url text, p_admin_position text, p_country_code text, p_billing_currency text)
 RETURNS TABLE(church_id uuid, join_code text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_role text;
    v_profile_church_id uuid;
    v_profile_status text;
    v_is_blocked boolean;
    v_is_admin boolean;
    v_is_approved boolean;
    v_country_code text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_country_code, '')));
    v_billing_currency text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_billing_currency, '')));
    v_expected_currency text;
    v_church_status text;
    v_join_code text;
    v_name text := NULLIF(pg_catalog.btrim(COALESCE(p_name, '')), '');
    v_location text := NULLIF(pg_catalog.btrim(COALESCE(p_location, '')), '');
    v_address text := NULLIF(pg_catalog.btrim(COALESCE(p_address, '')), '');
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before resubmitting your church application.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM private.assert_recent_email_otp();

    IF v_name IS NULL OR pg_catalog.length(v_name) > 150 THEN
        RAISE EXCEPTION 'Church name is required and must not exceed 150 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF v_location IS NULL OR pg_catalog.length(v_location) > 160 THEN
        RAISE EXCEPTION 'Church city/location is required and must not exceed 160 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF v_address IS NULL OR pg_catalog.length(v_address) > 300 THEN
        RAISE EXCEPTION 'Church physical address is required and must not exceed 300 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF v_country_code !~ '^[A-Z]{2}$' THEN
        RAISE EXCEPTION 'A valid two-letter country code is required.'
            USING ERRCODE = '22023';
    END IF;

    v_expected_currency := CASE v_country_code
        WHEN 'UG' THEN 'UGX'
        WHEN 'KE' THEN 'KES'
        WHEN 'TZ' THEN 'TZS'
        ELSE 'USD'
    END;
    IF v_billing_currency IS DISTINCT FROM v_expected_currency THEN
        RAISE EXCEPTION 'The selected billing currency does not match the church country. Expected %.',
            v_expected_currency USING ERRCODE = '23514';
    END IF;

    IF v_billing_currency NOT IN ('UGX', 'KES', 'TZS', 'USD') THEN
        RAISE EXCEPTION 'Unsupported church billing currency.' USING ERRCODE = '22023';
    END IF;
    IF p_logo_url IS NOT NULL AND pg_catalog.btrim(p_logo_url) <> ''
       AND p_logo_url !~* '^https://' THEN
        RAISE EXCEPTION 'Church logo URL must use HTTPS.' USING ERRCODE = '22023';
    END IF;

    -- Preserve the established church -> profile lock order used by approval.
    SELECT p.church_id
      INTO v_profile_church_id
      FROM public.profiles AS p
     WHERE p.id = v_actor_id;

    IF NOT FOUND OR v_profile_church_id IS NULL THEN
        RAISE EXCEPTION 'This account is not linked to a church application.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status, c.join_code
      INTO v_church_status, v_join_code
      FROM public.churches AS c
     WHERE c.id = v_profile_church_id
       AND c.applicant_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND OR v_church_status NOT IN ('changes requested', 'rejected') THEN
        RAISE EXCEPTION 'Only an application marked changes requested or rejected can be resubmitted.'
            USING ERRCODE = '55000';
    END IF;

    -- Re-read and lock the profile after the church row. Verify the relationship
    -- did not change between the initial lookup and the two locks.
    SELECT p.role, p.status,
           COALESCE(p.is_blocked, false), COALESCE(p.is_admin, false),
           p.is_approved
      INTO v_profile_role, v_profile_status, v_is_blocked, v_is_admin,
           v_is_approved
      FROM public.profiles AS p
     WHERE p.id = v_actor_id
       AND p.church_id = v_profile_church_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_profile_role IS DISTINCT FROM 'member'
       OR v_profile_status IS DISTINCT FROM 'active'
       OR v_is_blocked IS TRUE
       OR v_is_admin IS TRUE THEN
        RAISE EXCEPTION 'This account is not eligible to update this church application.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.subscription_price_catalog AS pc
         WHERE pc.currency = v_billing_currency
           AND pc.is_enabled IS TRUE
           AND pc.monthly_base_fee IS NOT NULL
           AND pc.monthly_additional_member_fee IS NOT NULL
    ) THEN
        RAISE EXCEPTION
            'Online church registration is not available for currency %. Approved subscription pricing has not been configured yet.',
            v_billing_currency USING ERRCODE = '55000';
    END IF;

    UPDATE public.churches
       SET name = v_name,
           location = v_location,
           address = v_address,
           logo_url = NULLIF(pg_catalog.btrim(COALESCE(p_logo_url, '')), ''),
           country_code = v_country_code,
           billing_currency = v_billing_currency,
           status = 'pending',
           subscription_status = 'pending_trial',
           admin_feedback = NULL,
           last_submitted_at = pg_catalog.clock_timestamp()
     WHERE id = v_profile_church_id
       AND applicant_user_id = v_actor_id;

    IF v_is_approved IS DISTINCT FROM false THEN
        INSERT INTO private.profile_church_link_authorizations (
            backend_pid, transaction_id, actor_id, target_profile_id, church_id,
            membership_approval_value
        )
        VALUES (
            pg_catalog.pg_backend_pid(),
            pg_catalog.txid_current(),
            v_actor_id,
            v_actor_id,
            v_profile_church_id,
            false
        );
    END IF;

    UPDATE public.profiles
       SET position = NULLIF(pg_catalog.btrim(COALESCE(p_admin_position, '')), ''),
           is_approved = false
     WHERE id = v_actor_id
       AND church_id = v_profile_church_id;

    RETURN QUERY SELECT v_profile_church_id, v_join_code;
END;
$function$
;

COMMENT ON FUNCTION private.assert_recent_email_otp() IS
    'Internal guard requiring a confirmed Auth email and recent Supabase JWT email OTP authentication for Church Admin applications.';

COMMIT;

               THEN pg_catalog.to_timestamp(
                   (auth_method.item ->> 'timestamp')::double precision
               ) >= pg_catalog.statement_timestamp() - INTERVAL '15 minutes'
               ELSE false
           END
    )
    INTO v_recent_email_otp;

    IF v_recent_email_otp IS NOT TRUE THEN
        RAISE EXCEPTION 'Enter a fresh six-digit email verification code before submitting your church application.'
            USING ERRCODE = '42501';
    END IF;
END;
$function$;

REVOKE ALL ON FUNCTION private.assert_recent_email_otp()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.submit_church_application(p_name text, p_location text, p_address text, p_logo_url text, p_admin_position text, p_country_code text, p_billing_currency text)
 RETURNS TABLE(church_id uuid, join_code text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_role text;
    v_profile_church_id uuid;
    v_is_admin boolean;
    v_is_blocked boolean;
    v_status text;
    v_church_id uuid;
    v_join_code text;
    v_prefix text;
    v_country_code text := NULLIF(pg_catalog.upper(pg_catalog.btrim(COALESCE(p_country_code, ''))), '');
    v_billing_currency text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_billing_currency, '')));
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before submitting a church application.';
    END IF;

    PERFORM private.assert_recent_email_otp();

    IF p_name IS NULL OR pg_catalog.btrim(p_name) = '' THEN
        RAISE EXCEPTION 'Church name is required.';
    END IF;

    -- New registration forms must provide a country. The legacy five-argument
    -- wrapper intentionally passes NULL so existing cached clients can continue
    -- registering with UGX without inventing a country code.
    IF v_country_code IS NULL THEN
        IF v_billing_currency <> 'UGX' THEN
            RAISE EXCEPTION 'A country code is required for non-UGX registration.';
        END IF;
    ELSIF v_country_code !~ '^[A-Z]{2}$' THEN
        RAISE EXCEPTION 'A valid two-letter country code is required.';
    END IF;

    IF v_billing_currency NOT IN ('UGX', 'KES', 'TZS', 'USD') THEN
        RAISE EXCEPTION 'Unsupported billing currency. Choose UGX, KES, TZS or USD.';
    END IF;

    SELECT p.role, p.church_id, p.is_admin, p.is_blocked, p.status
      INTO v_profile_role, v_profile_church_id, v_is_admin, v_is_blocked, v_status
      FROM public.profiles AS p
     WHERE p.id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your profile is not ready. Please try again after signing in.';
    END IF;

    IF v_profile_role IS DISTINCT FROM 'member'
       OR COALESCE(v_is_admin, false)
       OR COALESCE(v_is_blocked, false)
       OR v_status IS DISTINCT FROM 'active'
       OR v_profile_church_id IS NOT NULL THEN
        RAISE EXCEPTION 'This account is not eligible to submit a new church application.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.churches AS c
         WHERE c.applicant_user_id = v_actor_id
           AND c.status IN ('pending', 'changes requested', 'approved')
    ) THEN
        RAISE EXCEPTION 'You already have a pending or approved church application.';
    END IF;

    v_prefix := pg_catalog.upper(
        pg_catalog.substr(
            pg_catalog.regexp_replace(p_name, '[^a-zA-Z0-9]', '', 'g'), 1, 4
        )
    );
    IF v_prefix = '' THEN
        v_prefix := 'CHUR';
    END IF;

    LOOP
        v_join_code := v_prefix || pg_catalog.upper(
            pg_catalog.substr(
                pg_catalog.md5(
                    pg_catalog.random()::text || pg_catalog.clock_timestamp()::text
                ), 1, 6
            )
        );
        EXIT WHEN NOT EXISTS (
            SELECT 1 FROM public.churches AS c WHERE c.join_code = v_join_code
        );
    END LOOP;

    INSERT INTO public.churches (
        name, location, address, join_code, applicant_user_id,
        subscription_status, trial_ends_at, logo_url, status,
        country_code, billing_currency
    )
    VALUES (
        pg_catalog.btrim(p_name),
        NULLIF(pg_catalog.btrim(COALESCE(p_location, '')), ''),
        NULLIF(pg_catalog.btrim(COALESCE(p_address, '')), ''),
        v_join_code,
        v_actor_id,
        'pending_trial',
        NULL,
        NULLIF(pg_catalog.btrim(COALESCE(p_logo_url, '')), ''),
        'pending',
        v_country_code,
        v_billing_currency
    )
    RETURNING id INTO v_church_id;

    INSERT INTO private.profile_church_link_authorizations (
        backend_pid, transaction_id, actor_id, target_profile_id, church_id,
        membership_approval_value
    )
    VALUES (
        pg_catalog.pg_backend_pid(),
        pg_catalog.txid_current(),
        v_actor_id,
        v_actor_id,
        v_church_id,
        false
    );

    UPDATE public.profiles
       SET church_id = v_church_id,
           is_approved = false,
           position = NULLIF(pg_catalog.btrim(COALESCE(p_admin_position, '')), '')
     WHERE id = v_actor_id;

    RETURN QUERY SELECT v_church_id, v_join_code;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.resubmit_church_application(p_name text, p_location text, p_address text, p_logo_url text, p_admin_position text, p_country_code text, p_billing_currency text)
 RETURNS TABLE(church_id uuid, join_code text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_role text;
    v_profile_church_id uuid;
    v_profile_status text;
    v_is_blocked boolean;
    v_is_admin boolean;
    v_is_approved boolean;
    v_country_code text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_country_code, '')));
    v_billing_currency text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_billing_currency, '')));
    v_expected_currency text;
    v_church_status text;
    v_join_code text;
    v_name text := NULLIF(pg_catalog.btrim(COALESCE(p_name, '')), '');
    v_location text := NULLIF(pg_catalog.btrim(COALESCE(p_location, '')), '');
    v_address text := NULLIF(pg_catalog.btrim(COALESCE(p_address, '')), '');
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before resubmitting your church application.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM private.assert_recent_email_otp();

    IF v_name IS NULL OR pg_catalog.length(v_name) > 150 THEN
        RAISE EXCEPTION 'Church name is required and must not exceed 150 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF v_location IS NULL OR pg_catalog.length(v_location) > 160 THEN
        RAISE EXCEPTION 'Church city/location is required and must not exceed 160 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF v_address IS NULL OR pg_catalog.length(v_address) > 300 THEN
        RAISE EXCEPTION 'Church physical address is required and must not exceed 300 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF v_country_code !~ '^[A-Z]{2}$' THEN
        RAISE EXCEPTION 'A valid two-letter country code is required.'
            USING ERRCODE = '22023';
    END IF;

    v_expected_currency := CASE v_country_code
        WHEN 'UG' THEN 'UGX'
        WHEN 'KE' THEN 'KES'
        WHEN 'TZ' THEN 'TZS'
        ELSE 'USD'
    END;
    IF v_billing_currency IS DISTINCT FROM v_expected_currency THEN
        RAISE EXCEPTION 'The selected billing currency does not match the church country. Expected %.',
            v_expected_currency USING ERRCODE = '23514';
    END IF;

    IF v_billing_currency NOT IN ('UGX', 'KES', 'TZS', 'USD') THEN
        RAISE EXCEPTION 'Unsupported church billing currency.' USING ERRCODE = '22023';
    END IF;
    IF p_logo_url IS NOT NULL AND pg_catalog.btrim(p_logo_url) <> ''
       AND p_logo_url !~* '^https://' THEN
        RAISE EXCEPTION 'Church logo URL must use HTTPS.' USING ERRCODE = '22023';
    END IF;

    -- Preserve the established church -> profile lock order used by approval.
    SELECT p.church_id
      INTO v_profile_church_id
      FROM public.profiles AS p
     WHERE p.id = v_actor_id;

    IF NOT FOUND OR v_profile_church_id IS NULL THEN
        RAISE EXCEPTION 'This account is not linked to a church application.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status, c.join_code
      INTO v_church_status, v_join_code
      FROM public.churches AS c
     WHERE c.id = v_profile_church_id
       AND c.applicant_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND OR v_church_status NOT IN ('changes requested', 'rejected') THEN
        RAISE EXCEPTION 'Only an application marked changes requested or rejected can be resubmitted.'
            USING ERRCODE = '55000';
    END IF;

    -- Re-read and lock the profile after the church row. Verify the relationship
    -- did not change between the initial lookup and the two locks.
    SELECT p.role, p.status,
           COALESCE(p.is_blocked, false), COALESCE(p.is_admin, false),
           p.is_approved
      INTO v_profile_role, v_profile_status, v_is_blocked, v_is_admin,
           v_is_approved
      FROM public.profiles AS p
     WHERE p.id = v_actor_id
       AND p.church_id = v_profile_church_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_profile_role IS DISTINCT FROM 'member'
       OR v_profile_status IS DISTINCT FROM 'active'
       OR v_is_blocked IS TRUE
       OR v_is_admin IS TRUE THEN
        RAISE EXCEPTION 'This account is not eligible to update this church application.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.subscription_price_catalog AS pc
         WHERE pc.currency = v_billing_currency
           AND pc.is_enabled IS TRUE
           AND pc.monthly_base_fee IS NOT NULL
           AND pc.monthly_additional_member_fee IS NOT NULL
    ) THEN
        RAISE EXCEPTION
            'Online church registration is not available for currency %. Approved subscription pricing has not been configured yet.',
            v_billing_currency USING ERRCODE = '55000';
    END IF;

    UPDATE public.churches
       SET name = v_name,
           location = v_location,
           address = v_address,
           logo_url = NULLIF(pg_catalog.btrim(COALESCE(p_logo_url, '')), ''),
           country_code = v_country_code,
           billing_currency = v_billing_currency,
           status = 'pending',
           subscription_status = 'pending_trial',
           admin_feedback = NULL,
           last_submitted_at = pg_catalog.clock_timestamp()
     WHERE id = v_profile_church_id
       AND applicant_user_id = v_actor_id;

    IF v_is_approved IS DISTINCT FROM false THEN
        INSERT INTO private.profile_church_link_authorizations (
            backend_pid, transaction_id, actor_id, target_profile_id, church_id,
            membership_approval_value
        )
        VALUES (
            pg_catalog.pg_backend_pid(),
            pg_catalog.txid_current(),
            v_actor_id,
            v_actor_id,
            v_profile_church_id,
            false
        );
    END IF;

    UPDATE public.profiles
       SET position = NULLIF(pg_catalog.btrim(COALESCE(p_admin_position, '')), ''),
           is_approved = false
     WHERE id = v_actor_id
       AND church_id = v_profile_church_id;

    RETURN QUERY SELECT v_profile_church_id, v_join_code;
END;
$function$
;

COMMENT ON FUNCTION private.assert_recent_email_otp() IS
    'Internal guard requiring a confirmed Auth email and recent Supabase JWT email OTP authentication for Church Admin applications.';

COMMIT;
