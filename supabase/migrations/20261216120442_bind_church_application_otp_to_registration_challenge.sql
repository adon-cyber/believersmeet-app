-- Bind Church Admin application submission to a server-issued, short-lived,
-- single-use email challenge created immediately before Supabase sends OTP.
-- Source-only until an explicitly reviewed Staging rollout is approved.

BEGIN;

CREATE TABLE private.church_registration_otp_challenges (
    challenge_id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    normalized_email text NOT NULL,
    ip_fingerprint text NOT NULL,
    issued_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    expires_at timestamptz NOT NULL,
    consumed_at timestamptz,
    consumed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    CONSTRAINT church_registration_otp_challenge_email_chk
        CHECK (
            normalized_email = pg_catalog.lower(pg_catalog.btrim(normalized_email))
            AND pg_catalog.length(normalized_email) BETWEEN 3 AND 254
        ),
    CONSTRAINT church_registration_otp_challenge_ip_chk
        CHECK (ip_fingerprint ~ '^[0-9a-f]{64}$'),
    CONSTRAINT church_registration_otp_challenge_expiry_chk
        CHECK (expires_at > issued_at),
    CONSTRAINT church_registration_otp_challenge_consumption_chk
        CHECK (consumed_by IS NULL OR consumed_at IS NOT NULL)
);

ALTER TABLE private.church_registration_otp_challenges ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.church_registration_otp_challenges
    FROM PUBLIC, anon, authenticated, service_role;

CREATE INDEX church_registration_otp_challenges_email_active_idx
    ON private.church_registration_otp_challenges (normalized_email, issued_at DESC)
    WHERE consumed_at IS NULL;
CREATE INDEX church_registration_otp_challenges_ip_issued_idx
    ON private.church_registration_otp_challenges (ip_fingerprint, issued_at DESC);

COMMENT ON TABLE private.church_registration_otp_challenges IS
    'Private, server-owned, single-use challenges for Church Admin email verification. No direct API access.';

CREATE OR REPLACE FUNCTION public.issue_church_registration_otp_challenge(
    p_email text,
    p_ip_hash text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_email text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_email, '')));
    v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
    IF COALESCE(auth.jwt() ->> 'role', '') IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Registration challenge issuer is not authorized.'
            USING ERRCODE = '42501';
    END IF;

    IF v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
       OR pg_catalog.length(v_email) > 254 THEN
        RAISE EXCEPTION 'A valid email address is required.'
            USING ERRCODE = '22023';
    END IF;
    IF COALESCE(p_ip_hash, '') !~ '^[0-9a-f]{64}$' THEN
        RAISE EXCEPTION 'The request could not be validated.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(7142026, pg_catalog.hashtext(v_email));
    PERFORM pg_catalog.pg_advisory_xact_lock(7142027, pg_catalog.hashtext(p_ip_hash));

    DELETE FROM private.church_registration_otp_challenges
     WHERE expires_at < v_now - INTERVAL '1 day'
        OR consumed_at < v_now - INTERVAL '7 days';

    IF EXISTS (
        SELECT 1
          FROM private.church_registration_otp_challenges AS c
         WHERE c.normalized_email = v_email
           AND c.issued_at > v_now - INTERVAL '60 seconds'
    ) THEN
        RAISE EXCEPTION 'A verification code was requested recently. Please wait before requesting another code.'
            USING ERRCODE = '55000';
    END IF;

    IF (
        SELECT pg_catalog.count(*)
          FROM private.church_registration_otp_challenges AS c
         WHERE c.ip_fingerprint = p_ip_hash
           AND c.issued_at > v_now - INTERVAL '15 minutes'
    ) >= 12 THEN
        RAISE EXCEPTION 'Too many verification requests. Please try again later.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE private.church_registration_otp_challenges
       SET consumed_at = v_now,
           consumed_by = NULL
     WHERE normalized_email = v_email
       AND consumed_at IS NULL;

    INSERT INTO private.church_registration_otp_challenges (
        normalized_email, ip_fingerprint, issued_at, expires_at
    )
    VALUES (
        v_email, p_ip_hash, v_now, v_now + INTERVAL '15 minutes'
    );

    RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION public.issue_church_registration_otp_challenge(text, text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.issue_church_registration_otp_challenge(text, text)
    TO service_role;

CREATE OR REPLACE FUNCTION private.assert_recent_email_otp()
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_email text;
    v_email_confirmed boolean := false;
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_recent_email_otp_at timestamptz;
    v_challenge_id uuid;
    v_challenge_issued_at timestamptz;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before submitting your church application.'
            USING ERRCODE = '42501';
    END IF;

    SELECT pg_catalog.lower(pg_catalog.btrim(u.email)),
           (u.email_confirmed_at IS NOT NULL)
      INTO v_email, v_email_confirmed
      FROM auth.users AS u
     WHERE u.id = v_actor_id;

    IF COALESCE(v_email_confirmed, false) IS NOT TRUE OR v_email IS NULL THEN
        RAISE EXCEPTION 'Verify your email address before submitting your church application.'
            USING ERRCODE = '42501';
    END IF;

    SELECT pg_catalog.max(
               CASE
                   WHEN pg_catalog.jsonb_typeof(auth_method.item -> 'timestamp') = 'number'
                   THEN pg_catalog.to_timestamp(
                       (auth_method.item ->> 'timestamp')::double precision
                   )
                   ELSE NULL
               END
           )
      INTO v_recent_email_otp_at
      FROM pg_catalog.jsonb_array_elements(
          CASE
              WHEN pg_catalog.jsonb_typeof(auth.jwt() -> 'amr') = 'array'
              THEN auth.jwt() -> 'amr'
              ELSE '[]'::jsonb
          END
      ) AS auth_method(item)
     WHERE auth_method.item ->> 'method' IN ('otp', 'email/signup', 'magiclink');

    IF v_recent_email_otp_at IS NULL
       OR v_recent_email_otp_at < v_now - INTERVAL '15 minutes'
       OR v_recent_email_otp_at > v_now + INTERVAL '30 seconds' THEN
        RAISE EXCEPTION 'Enter a fresh email verification code before submitting your church application.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.challenge_id, c.issued_at
      INTO v_challenge_id, v_challenge_issued_at
      FROM private.church_registration_otp_challenges AS c
     WHERE c.normalized_email = v_email
       AND c.consumed_at IS NULL
       AND c.expires_at > v_now
     ORDER BY c.issued_at DESC
     LIMIT 1
     FOR UPDATE;

    IF v_challenge_id IS NULL THEN
        RAISE EXCEPTION 'Start a new email verification for this church application before submitting.'
            USING ERRCODE = '42501';
    END IF;

    IF v_recent_email_otp_at < v_challenge_issued_at THEN
        RAISE EXCEPTION 'Your email verification happened before this registration challenge. Request and enter a new code.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.church_registration_otp_challenges
       SET consumed_at = pg_catalog.clock_timestamp(),
           consumed_by = v_actor_id
     WHERE challenge_id = v_challenge_id
       AND normalized_email = v_email
       AND consumed_at IS NULL
       AND expires_at > v_now
       AND issued_at <= v_recent_email_otp_at;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This email verification challenge has expired or was already used. Request a new code.'
            USING ERRCODE = '42501';
    END IF;
END;
$function$;

REVOKE ALL ON FUNCTION private.assert_recent_email_otp()
    FROM PUBLIC, anon, authenticated, service_role;

COMMIT;
