\set ON_ERROR_STOP on

-- Minimal Supabase Auth fixtures for isolated PostgreSQL runtime verification.
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;

CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text NOT NULL UNIQUE,
    email_confirmed_at timestamptz
);

CREATE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $function$
    SELECT COALESCE(
        NULLIF(pg_catalog.current_setting('request.jwt.claims', true), '')::jsonb,
        '{}'::jsonb
    );
$function$;

-- Apply the exact migration under test.
\i supabase/migrations/20261216120442_bind_church_application_otp_to_registration_challenge.sql

-- Confirm table privacy and issuer execution contract.
DO $test$
DECLARE
    v_rls boolean;
BEGIN
    SELECT relation.relrowsecurity
      INTO v_rls
      FROM pg_catalog.pg_class AS relation
      JOIN pg_catalog.pg_namespace AS namespace
        ON namespace.oid = relation.relnamespace
     WHERE namespace.nspname = 'private'
       AND relation.relname = 'church_registration_otp_challenges';

    IF v_rls IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Challenge table must have RLS enabled';
    END IF;

    IF pg_catalog.has_table_privilege('anon', 'private.church_registration_otp_challenges', 'SELECT')
       OR pg_catalog.has_table_privilege('authenticated', 'private.church_registration_otp_challenges', 'SELECT')
       OR pg_catalog.has_table_privilege('service_role', 'private.church_registration_otp_challenges', 'SELECT') THEN
        RAISE EXCEPTION 'API roles must not have direct challenge-table SELECT';
    END IF;

    IF pg_catalog.has_function_privilege('anon', 'public.issue_church_registration_otp_challenge(text,text)', 'EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated', 'public.issue_church_registration_otp_challenge(text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Browser roles must not execute the challenge issuer directly';
    END IF;

    IF NOT pg_catalog.has_function_privilege('service_role', 'public.issue_church_registration_otp_challenge(text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Service role must execute the challenge issuer';
    END IF;
END;
$test$;

INSERT INTO auth.users (id, email, email_confirmed_at)
VALUES
    ('11111111-1111-4111-8111-111111111111', 'otp-test@example.test', pg_catalog.clock_timestamp()),
    ('22222222-2222-4222-8222-222222222222', 'expired-test@example.test', pg_catalog.clock_timestamp());

-- The challenge issuer returns no email-existence signal and creates a server-side record.
SELECT public.issue_church_registration_otp_challenge(
    'otp-test@example.test',
    pg_catalog.repeat('a', 64)
);

-- The authenticated user has an OTP from before the challenge. It must be rejected.
DO $test$
DECLARE
    v_issued_at timestamptz;
    v_timestamp bigint;
BEGIN
    SELECT issued_at
      INTO v_issued_at
      FROM private.church_registration_otp_challenges
     WHERE normalized_email = 'otp-test@example.test'
       AND consumed_at IS NULL;

    v_timestamp := pg_catalog.floor(extract(epoch FROM v_issued_at))::bigint;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '11111111-1111-4111-8111-111111111111',
        true
    );
    PERFORM pg_catalog.set_config(
        'request.jwt.claims',
        pg_catalog.jsonb_build_object(
            'sub', '11111111-1111-4111-8111-111111111111',
            'amr', pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object('method', 'otp', 'timestamp', v_timestamp - 1)
            )
        )::text,
        true
    );

    BEGIN
        PERFORM private.assert_recent_email_otp();
        RAISE EXCEPTION 'Prior-session OTP was incorrectly accepted';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN
            NULL;
    END;

    IF NOT EXISTS (
        SELECT 1
          FROM private.church_registration_otp_challenges
         WHERE normalized_email = 'otp-test@example.test'
           AND consumed_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Rejected prior OTP must not consume the current challenge';
    END IF;

    -- The OTP timestamp exactly matches the whole-second issue time and is valid.
    PERFORM pg_catalog.set_config(
        'request.jwt.claims',
        pg_catalog.jsonb_build_object(
            'sub', '11111111-1111-4111-8111-111111111111',
            'amr', pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object('method', 'otp', 'timestamp', v_timestamp)
            )
        )::text,
        true
    );

    PERFORM private.assert_recent_email_otp();

    IF NOT EXISTS (
        SELECT 1
          FROM private.church_registration_otp_challenges
         WHERE normalized_email = 'otp-test@example.test'
           AND consumed_by = '11111111-1111-4111-8111-111111111111'
           AND consumed_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Valid OTP must consume the challenge for the authenticated applicant';
    END IF;

    -- A consumed challenge cannot be replayed.
    BEGIN
        PERFORM private.assert_recent_email_otp();
        RAISE EXCEPTION 'A consumed OTP challenge was incorrectly replayed';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN
            NULL;
    END;
END;
$test$;

-- A challenge for a different mailbox must not authorize this Auth user.
SELECT public.issue_church_registration_otp_challenge(
    'someone-else@example.test',
    pg_catalog.repeat('b', 64)
);

DO $test$
DECLARE
    v_timestamp bigint := pg_catalog.floor(extract(epoch FROM pg_catalog.clock_timestamp()))::bigint;
BEGIN
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '11111111-1111-4111-8111-111111111111',
        true
    );
    PERFORM pg_catalog.set_config(
        'request.jwt.claims',
        pg_catalog.jsonb_build_object(
            'sub', '11111111-1111-4111-8111-111111111111',
            'amr', pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object('method', 'otp', 'timestamp', v_timestamp)
            )
        )::text,
        true
    );

    BEGIN
        PERFORM private.assert_recent_email_otp();
        RAISE EXCEPTION 'A challenge issued for another email was incorrectly accepted';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN
            NULL;
    END;
END;
$test$;

-- An expired challenge must be rejected even when the Auth JWT has a recent OTP.
SELECT public.issue_church_registration_otp_challenge(
    'expired-test@example.test',
    pg_catalog.repeat('c', 64)
);

UPDATE private.church_registration_otp_challenges
   SET issued_at = pg_catalog.clock_timestamp() - INTERVAL '1 minute',
       expires_at = pg_catalog.clock_timestamp() - INTERVAL '1 second'
 WHERE normalized_email = 'expired-test@example.test'
   AND consumed_at IS NULL;

DO $test$
DECLARE
    v_issued_at timestamptz;
    v_timestamp bigint;
BEGIN
    SELECT issued_at
      INTO v_issued_at
      FROM private.church_registration_otp_challenges
     WHERE normalized_email = 'expired-test@example.test'
     ORDER BY issued_at DESC
     LIMIT 1;

    v_timestamp := pg_catalog.floor(extract(epoch FROM v_issued_at))::bigint;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '22222222-2222-4222-8222-222222222222',
        true
    );
    PERFORM pg_catalog.set_config(
        'request.jwt.claims',
        pg_catalog.jsonb_build_object(
            'sub', '22222222-2222-4222-8222-222222222222',
            'amr', pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object('method', 'otp', 'timestamp', v_timestamp)
            )
        )::text,
        true
    );

    BEGIN
        PERFORM private.assert_recent_email_otp();
        RAISE EXCEPTION 'An expired challenge was incorrectly accepted';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN
            NULL;
    END;
END;
$test$;

-- Per-email cooldown: a second challenge inside 60 seconds is rejected.
SELECT public.issue_church_registration_otp_challenge(
    'email-limit@example.test',
    pg_catalog.repeat('d', 64)
);

DO $test$
BEGIN
    BEGIN
        PERFORM public.issue_church_registration_otp_challenge(
            'email-limit@example.test',
            pg_catalog.repeat('e', 64)
        );
        RAISE EXCEPTION 'Per-email challenge cooldown was not enforced';
    EXCEPTION
        WHEN SQLSTATE '55000' THEN
            NULL;
    END;
END;
$test$;

-- Per-IP limit: twelve challenges are permitted in fifteen minutes, the thirteenth is denied.
DO $test$
DECLARE
    v_index integer;
BEGIN
    FOR v_index IN 1..12 LOOP
        PERFORM public.issue_church_registration_otp_challenge(
            'ip-limit-' || v_index::text || '@example.test',
            pg_catalog.repeat('f', 64)
        );
    END LOOP;

    BEGIN
        PERFORM public.issue_church_registration_otp_challenge(
            'ip-limit-13@example.test',
            pg_catalog.repeat('f', 64)
        );
        RAISE EXCEPTION 'Per-IP challenge request limit was not enforced';
    EXCEPTION
        WHEN SQLSTATE '55000' THEN
            NULL;
    END;
END;
$test$;

SELECT
    'PASS: challenge table privacy, issuer grants, prior-OTP rejection, valid consumption, replay rejection, email mismatch, expiry, and rate limits' AS result;
