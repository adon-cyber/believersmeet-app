-- Super Admin-controlled profile verification with an immutable audit trail.
-- This migration does not automatically verify any existing profile.
BEGIN;

CREATE TABLE private.profile_verification_audit (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    target_profile_id uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    actor_user_id uuid NOT NULL
        REFERENCES auth.users(id) ON DELETE RESTRICT,
    action text NOT NULL,
    previous_is_verified boolean NOT NULL,
    new_is_verified boolean NOT NULL,
    previous_verification_type text NOT NULL,
    new_verification_type text NOT NULL,
    reason text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT profile_verification_audit_action_chk
        CHECK (action IN ('verified', 'verification_method_updated', 'verification_revoked')),
    CONSTRAINT profile_verification_audit_reason_chk
        CHECK (
            reason = pg_catalog.btrim(reason)
            AND pg_catalog.length(reason) BETWEEN 10 AND 500
        )
);

CREATE INDEX profile_verification_audit_target_created_idx
    ON private.profile_verification_audit (target_profile_id, created_at DESC);

ALTER TABLE private.profile_verification_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.profile_verification_audit
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.profile_verification_audit IS
    'Private immutable audit trail for allowlisted Super Admin profile identity verification decisions. Reasons must not contain document numbers, passwords or sensitive personal details.';


CREATE TABLE private.profile_verification_authorizations (
    backend_pid integer NOT NULL,
    transaction_id bigint NOT NULL,
    actor_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    target_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    next_is_verified boolean NOT NULL,
    next_verification_type text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    PRIMARY KEY (backend_pid, transaction_id, target_profile_id)
);
ALTER TABLE private.profile_verification_authorizations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.profile_verification_authorizations
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.enforce_profile_verification_authorization()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_authorized boolean := false;
BEGIN
    IF OLD.is_verified IS NOT DISTINCT FROM NEW.is_verified
       AND OLD.verification_type IS NOT DISTINCT FROM NEW.verification_type THEN
        RETURN NEW;
    END IF;

    SELECT true INTO v_authorized
      FROM private.profile_verification_authorizations a
     WHERE a.backend_pid = pg_catalog.pg_backend_pid()
       AND a.transaction_id = pg_catalog.txid_current()
       AND a.actor_user_id = auth.uid()
       AND a.target_profile_id = NEW.id
       AND a.next_is_verified = NEW.is_verified
       AND a.next_verification_type = NEW.verification_type
     FOR UPDATE;

    IF NOT COALESCE(v_authorized, false) THEN
        RAISE EXCEPTION 'Profile verification may only be changed through the audited Super Admin verification RPC.'
            USING ERRCODE = '42501';
    END IF;

    DELETE FROM private.profile_verification_authorizations a
     WHERE a.backend_pid = pg_catalog.pg_backend_pid()
       AND a.transaction_id = pg_catalog.txid_current()
       AND a.actor_user_id = auth.uid()
       AND a.target_profile_id = NEW.id
       AND a.next_is_verified = NEW.is_verified
       AND a.next_verification_type = NEW.verification_type;

    RETURN NEW;
END;
$function$;
ALTER FUNCTION private.enforce_profile_verification_authorization() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.enforce_profile_verification_authorization()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS tr_profile_verification_authorization_guard ON public.profiles;
CREATE TRIGGER tr_profile_verification_authorization_guard
    BEFORE UPDATE OF is_verified, verification_type
    ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION private.enforce_profile_verification_authorization();


CREATE OR REPLACE FUNCTION public.super_admin_list_profile_verification_users()
RETURNS TABLE (
    id uuid,
    church_id uuid,
    role text,
    email text,
    full_name text,
    is_verified boolean,
    verification_type text,
    status text,
    is_blocked boolean,
    email_confirmed boolean,
    church_approved boolean,
    eligible_for_verification boolean,
    verification_block_reason text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
BEGIN
    IF v_actor IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Only an allowlisted Super Admin may view profile verification status.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        p.id,
        p.church_id,
        p.role::text,
        p.email::text,
        p.full_name::text,
        COALESCE(p.is_verified, false),
        COALESCE(p.verification_type, 'none')::text,
        p.status::text,
        COALESCE(p.is_blocked, false),
        (u.email_confirmed_at IS NOT NULL),
        (c.id IS NOT NULL AND c.status = 'approved'),
        (
            p.id <> v_actor
            AND NOT EXISTS (
                SELECT 1 FROM private.platform_admins pa WHERE pa.user_id = p.id
            )
            AND p.role NOT IN ('super_admin', 'super-admin')
            AND p.church_id IS NOT NULL
            AND u.email_confirmed_at IS NOT NULL
            AND c.status = 'approved'
            AND p.status = 'active'
            AND COALESCE(p.is_blocked, false) IS FALSE
        ),
        CASE
            WHEN p.id = v_actor THEN 'You cannot verify your own profile.'
            WHEN EXISTS (
                SELECT 1 FROM private.platform_admins pa WHERE pa.user_id = p.id
            ) OR p.role IN ('super_admin', 'super-admin')
                THEN 'Platform administrator accounts are protected.'
            WHEN p.church_id IS NULL THEN 'This account is not linked to a church.'
            WHEN u.email_confirmed_at IS NULL THEN 'The account email address has not been confirmed.'
            WHEN c.id IS NULL OR c.status IS DISTINCT FROM 'approved'
                THEN 'The linked church is not approved.'
            WHEN p.status IS DISTINCT FROM 'active' THEN 'The account is not active.'
            WHEN COALESCE(p.is_blocked, false) IS TRUE THEN 'The account is blocked. Resolve its access status first.'
            ELSE NULL
        END::text
    FROM public.profiles p
    LEFT JOIN auth.users u ON u.id = p.id
    LEFT JOIN public.churches c ON c.id = p.church_id
    ORDER BY pg_catalog.lower(COALESCE(p.full_name, p.email, '')), p.id;
END;
$function$;

ALTER FUNCTION public.super_admin_list_profile_verification_users() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_list_profile_verification_users()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_list_profile_verification_users()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.super_admin_set_profile_verification(
    p_target_profile_id uuid,
    p_is_verified boolean,
    p_verification_type text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_target public.profiles%ROWTYPE;
    v_email_confirmed_at timestamptz;
    v_church_status text;
    v_new_type text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_verification_type, '')));
    v_reason text := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
    v_action text;
    v_audit_id uuid;
BEGIN
    IF v_actor IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Only an allowlisted Super Admin may change profile verification.'
            USING ERRCODE = '42501';
    END IF;

    IF p_target_profile_id IS NULL OR p_is_verified IS NULL THEN
        RAISE EXCEPTION 'Select a target profile and verification decision.'
            USING ERRCODE = '22023';
    END IF;

    IF p_target_profile_id = v_actor THEN
        RAISE EXCEPTION 'A Super Admin cannot verify or revoke their own profile.'
            USING ERRCODE = '42501';
    END IF;

    IF v_reason IS NULL OR pg_catalog.length(v_reason) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Enter a verification reason between 10 and 500 characters. Do not include ID numbers or sensitive personal details.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.* INTO v_target
      FROM public.profiles p
     WHERE p.id = p_target_profile_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The target profile could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.platform_admins pa WHERE pa.user_id = p_target_profile_id
    ) OR v_target.role IN ('super_admin', 'super-admin') THEN
        RAISE EXCEPTION 'Platform administrator profiles cannot be changed through this workflow.'
            USING ERRCODE = '42501';
    END IF;

    IF p_is_verified THEN
        IF v_new_type NOT IN (
            'in_person_identity_check',
            'official_id_sighted',
            'church_leadership_confirmation',
            'phone_identity_check'
        ) THEN
            RAISE EXCEPTION 'Choose an approved identity verification method.'
                USING ERRCODE = '22023';
        END IF;

        SELECT u.email_confirmed_at INTO v_email_confirmed_at
          FROM auth.users u
         WHERE u.id = p_target_profile_id;

        IF v_email_confirmed_at IS NULL THEN
            RAISE EXCEPTION 'The user must confirm their email address before profile verification.'
                USING ERRCODE = '55000';
        END IF;

        IF v_target.church_id IS NULL THEN
            RAISE EXCEPTION 'The user must be linked to an approved church before profile verification.'
                USING ERRCODE = '55000';
        END IF;

        SELECT c.status INTO v_church_status
          FROM public.churches c
         WHERE c.id = v_target.church_id;

        IF v_church_status IS DISTINCT FROM 'approved' THEN
            RAISE EXCEPTION 'The user must belong to an approved church before profile verification.'
                USING ERRCODE = '55000';
        END IF;

        IF v_target.status IS DISTINCT FROM 'active'
           OR COALESCE(v_target.is_blocked, false) IS TRUE THEN
            RAISE EXCEPTION 'Only active, unblocked accounts can be verified. Resolve the account access status first.'
                USING ERRCODE = '55000';
        END IF;

        IF v_target.is_verified IS TRUE
           AND v_target.verification_type IS NOT DISTINCT FROM v_new_type THEN
            RETURN pg_catalog.jsonb_build_object(
                'changed', false,
                'is_verified', true,
                'verification_type', v_new_type,
                'message', 'This profile is already verified using the selected method.'
            );
        END IF;

        v_action := CASE
            WHEN v_target.is_verified IS TRUE THEN 'verification_method_updated'
            ELSE 'verified'
        END;

        INSERT INTO private.profile_verification_authorizations (
            backend_pid, transaction_id, actor_user_id, target_profile_id,
            next_is_verified, next_verification_type
        )
        VALUES (
            pg_catalog.pg_backend_pid(), pg_catalog.txid_current(), v_actor,
            p_target_profile_id, true, v_new_type
        );

        UPDATE public.profiles
           SET is_verified = true,
               verification_type = v_new_type,
               updated_at = pg_catalog.clock_timestamp()
         WHERE id = p_target_profile_id;
    ELSE
        IF v_new_type NOT IN ('none', '') THEN
            RAISE EXCEPTION 'A revoked verification must use verification type none.'
                USING ERRCODE = '22023';
        END IF;

        IF COALESCE(v_target.is_verified, false) IS FALSE
           AND COALESCE(v_target.verification_type, 'none') = 'none' THEN
            RETURN pg_catalog.jsonb_build_object(
                'changed', false,
                'is_verified', false,
                'verification_type', 'none',
                'message', 'This profile is already unverified.'
            );
        END IF;

        v_new_type := 'none';
        v_action := 'verification_revoked';

        INSERT INTO private.profile_verification_authorizations (
            backend_pid, transaction_id, actor_user_id, target_profile_id,
            next_is_verified, next_verification_type
        )
        VALUES (
            pg_catalog.pg_backend_pid(), pg_catalog.txid_current(), v_actor,
            p_target_profile_id, false, 'none'
        );

        UPDATE public.profiles
           SET is_verified = false,
               verification_type = 'none',
               updated_at = pg_catalog.clock_timestamp()
         WHERE id = p_target_profile_id;
    END IF;

    INSERT INTO private.profile_verification_audit (
        target_profile_id,
        actor_user_id,
        action,
        previous_is_verified,
        new_is_verified,
        previous_verification_type,
        new_verification_type,
        reason
    )
    VALUES (
        p_target_profile_id,
        v_actor,
        v_action,
        COALESCE(v_target.is_verified, false),
        p_is_verified,
        COALESCE(v_target.verification_type, 'none'),
        v_new_type,
        v_reason
    )
    RETURNING id INTO v_audit_id;

    RETURN pg_catalog.jsonb_build_object(
        'changed', true,
        'audit_id', v_audit_id,
        'action', v_action,
        'target_profile_id', p_target_profile_id,
        'is_verified', p_is_verified,
        'verification_type', v_new_type,
        'message', CASE
            WHEN p_is_verified THEN 'Profile verification saved and audit recorded.'
            ELSE 'Profile verification revoked and audit recorded.'
        END
    );
END;
$function$;

ALTER FUNCTION public.super_admin_set_profile_verification(uuid, boolean, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_set_profile_verification(uuid, boolean, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_set_profile_verification(uuid, boolean, text, text)
    TO authenticated;


CREATE OR REPLACE FUNCTION public.super_admin_list_profile_verification_audit(
    p_limit integer DEFAULT 100
)
RETURNS TABLE (
    audit_id uuid,
    target_profile_id uuid,
    target_name text,
    target_email text,
    target_role text,
    church_name text,
    actor_user_id uuid,
    actor_name text,
    action text,
    previous_is_verified boolean,
    new_is_verified boolean,
    previous_verification_type text,
    new_verification_type text,
    reason text,
    created_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Only an allowlisted Super Admin may view profile verification audit history.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        a.id,
        a.target_profile_id,
        COALESCE(NULLIF(target.full_name, ''), 'Unknown account')::text,
        COALESCE(target.email, '')::text,
        COALESCE(target.role, '')::text,
        COALESCE(church.name, 'Independent / None')::text,
        a.actor_user_id,
        COALESCE(NULLIF(actor.full_name, ''), 'Former administrator')::text,
        a.action,
        a.previous_is_verified,
        a.new_is_verified,
        a.previous_verification_type,
        a.new_verification_type,
        a.reason,
        a.created_at
    FROM private.profile_verification_audit a
    LEFT JOIN public.profiles target ON target.id = a.target_profile_id
    LEFT JOIN public.profiles actor ON actor.id = a.actor_user_id
    LEFT JOIN public.churches church ON church.id = target.church_id
    ORDER BY a.created_at DESC, a.id DESC
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 100), 1), 250);
END;
$function$;

ALTER FUNCTION public.super_admin_list_profile_verification_audit(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_list_profile_verification_audit(integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_list_profile_verification_audit(integer)
    TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
