-- Disposable PostgreSQL 17 contract tests for Super Admin profile verification.
\set ON_ERROR_STOP on

CREATE EXTENSION IF NOT EXISTS pgcrypto;

DO $roles$ BEGIN CREATE ROLE anon NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $roles$;
DO $roles$ BEGIN CREATE ROLE authenticated NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $roles$;
DO $roles$ BEGIN CREATE ROLE service_role NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $roles$;

CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text NOT NULL,
    email_confirmed_at timestamptz
);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE OR REPLACE FUNCTION auth.role()
RETURNS text LANGUAGE sql STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '');
$function$;

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL
);

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    church_id uuid REFERENCES public.churches(id),
    role text NOT NULL,
    email text,
    full_name text,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false,
    is_verified boolean NOT NULL DEFAULT false,
    verification_type varchar(50) NOT NULL DEFAULT 'none',
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE TABLE private.platform_admins (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE
);
ALTER TABLE private.platform_admins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.platform_admins FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.is_platform_admin(p_user_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS (SELECT 1 FROM private.platform_admins pa WHERE pa.user_id = p_user_id);
$function$;

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM private.platform_admins pa
        JOIN public.profiles p ON p.id = pa.user_id
        WHERE pa.user_id = auth.uid()
          AND p.role = 'super_admin'
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) IS FALSE
    );
$function$;

GRANT EXECUTE ON FUNCTION public.is_platform_admin(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_super_admin() TO authenticated;

\ir ../supabase/migrations/20261218130000_super_admin_profile_verification_workflow.sql

DO $audit_grants$
BEGIN
    IF has_table_privilege('authenticated', 'private.profile_verification_audit', 'SELECT') THEN
        RAISE EXCEPTION 'Authenticated role must not read the private verification audit table directly.';
    END IF;
    IF has_table_privilege('anon', 'private.profile_verification_audit', 'SELECT') THEN
        RAISE EXCEPTION 'Anonymous role must not read the private verification audit table.';
    END IF;
END;
$audit_grants$;

-- Test-only security-definer reader lets the fixture assert audit outcomes
-- without granting browser roles access to the private audit table itself.
CREATE OR REPLACE FUNCTION public.fixture_profile_verification_audit_count(p_target_profile_id uuid)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT count(*)::integer
      FROM private.profile_verification_audit
     WHERE target_profile_id = p_target_profile_id;
$function$;
REVOKE ALL ON FUNCTION public.fixture_profile_verification_audit_count(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fixture_profile_verification_audit_count(uuid)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.fixture_profile_verification_state(p_target_profile_id uuid)
RETURNS TABLE (
    is_verified boolean,
    verification_type text,
    profile_role text,
    is_blocked boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p.is_verified, p.verification_type::text, p.role::text, p.is_blocked
      FROM public.profiles p
     WHERE p.id = p_target_profile_id;
$function$;
REVOKE ALL ON FUNCTION public.fixture_profile_verification_state(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fixture_profile_verification_state(uuid)
    TO authenticated;

INSERT INTO public.churches (id, name, status) VALUES
('20000000-0000-0000-0000-000000000001', 'Approved Church', 'approved'),
('20000000-0000-0000-0000-000000000002', 'Pending Church', 'pending');

INSERT INTO auth.users (id, email, email_confirmed_at) VALUES
('10000000-0000-0000-0000-000000000001', 'superadmin@example.test', '2026-12-01 00:00:00+00'),
('10000000-0000-0000-0000-000000000002', 'worker@example.test', '2026-12-01 00:00:00+00'),
('10000000-0000-0000-0000-000000000003', 'unconfirmed@example.test', NULL),
('10000000-0000-0000-0000-000000000004', 'blocked@example.test', '2026-12-01 00:00:00+00'),
('10000000-0000-0000-0000-000000000005', 'inactive@example.test', '2026-12-01 00:00:00+00'),
('10000000-0000-0000-0000-000000000006', 'unlinked@example.test', '2026-12-01 00:00:00+00'),
('10000000-0000-0000-0000-000000000007', 'pendingchurch@example.test', '2026-12-01 00:00:00+00'),
('10000000-0000-0000-0000-000000000008', 'verified@example.test', '2026-12-01 00:00:00+00');

INSERT INTO public.profiles (id, church_id, role, email, full_name, status, is_blocked, is_verified, verification_type) VALUES
('10000000-0000-0000-0000-000000000001', NULL, 'super_admin', 'superadmin@example.test', 'Platform Admin', 'active', false, false, 'none'),
('10000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000001', 'deacon', 'worker@example.test', 'Eligible Worker', 'active', false, false, 'none'),
('10000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000001', 'member', 'unconfirmed@example.test', 'Unconfirmed User', 'active', false, false, 'none'),
('10000000-0000-0000-0000-000000000004', '20000000-0000-0000-0000-000000000001', 'deacon', 'blocked@example.test', 'Blocked Worker', 'active', true, false, 'none'),
('10000000-0000-0000-0000-000000000005', '20000000-0000-0000-0000-000000000001', 'member', 'inactive@example.test', 'Inactive User', 'inactive', false, false, 'none'),
('10000000-0000-0000-0000-000000000006', NULL, 'member', 'unlinked@example.test', 'Unlinked User', 'active', false, false, 'none'),
('10000000-0000-0000-0000-000000000007', '20000000-0000-0000-0000-000000000002', 'pastor', 'pendingchurch@example.test', 'Pending Church Pastor', 'active', false, false, 'none'),
('10000000-0000-0000-0000-000000000008', '20000000-0000-0000-0000-000000000001', 'pastor', 'verified@example.test', 'Already Verified', 'active', false, true, 'in_person_identity_check');

INSERT INTO private.platform_admins (user_id)
VALUES ('10000000-0000-0000-0000-000000000001');

BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', true);
SELECT pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);

DO $super_admin_tests$
DECLARE
    v_row record;
    v_result jsonb;
    v_audit_count integer;
    v_eligible_count integer;
BEGIN
    IF public.is_super_admin() IS NOT TRUE THEN
        RAISE EXCEPTION 'Fixture Super Admin allowlist check failed.';
    END IF;

    IF NOT has_function_privilege('authenticated',
        'public.super_admin_set_profile_verification(uuid,boolean,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Authenticated role must execute the protected verification RPC.';
    END IF;
    IF has_function_privilege('anon',
        'public.super_admin_set_profile_verification(uuid,boolean,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Anonymous role must not execute the verification RPC.';
    END IF;
    IF has_function_privilege('service_role',
        'public.super_admin_set_profile_verification(uuid,boolean,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Service role must not receive the browser Super Admin verification RPC.';
    END IF;
    IF NOT has_function_privilege('authenticated',
        'public.super_admin_list_profile_verification_audit(integer)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Authenticated role must execute the protected verification audit reader.';
    END IF;
    IF has_function_privilege('anon',
        'public.super_admin_list_profile_verification_audit(integer)', 'EXECUTE')
       OR has_function_privilege('service_role',
        'public.super_admin_list_profile_verification_audit(integer)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Only authenticated Super Admin sessions may execute the verification audit reader.';
    END IF;
    SELECT count(*) INTO v_eligible_count
      FROM public.super_admin_list_profile_verification_users()
     WHERE eligible_for_verification IS TRUE;
    IF v_eligible_count <> 2 THEN
        RAISE EXCEPTION 'Expected the one eligible unverified profile and one eligible verified profile; found %.', v_eligible_count;
    END IF;

    SELECT * INTO v_row
      FROM public.super_admin_list_profile_verification_users()
     WHERE id = '10000000-0000-0000-0000-000000000004';
    IF v_row.eligible_for_verification IS NOT FALSE
       OR v_row.verification_block_reason NOT LIKE 'The account is blocked%' THEN
        RAISE EXCEPTION 'Blocked account must be explicitly ineligible.';
    END IF;

    SELECT * INTO v_row
      FROM public.super_admin_list_profile_verification_users()
     WHERE id = '10000000-0000-0000-0000-000000000003';
    IF v_row.eligible_for_verification IS NOT FALSE
       OR v_row.verification_block_reason NOT LIKE 'The account email address%' THEN
        RAISE EXCEPTION 'Unconfirmed email account must be explicitly ineligible.';
    END IF;

    v_result := public.super_admin_set_profile_verification(
        '10000000-0000-0000-0000-000000000002',
        true,
        'church_leadership_confirmation',
        'Identity confirmed by approved church leadership.'
    );
    IF v_result->>'changed' IS DISTINCT FROM 'true'
       OR v_result->>'is_verified' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'Expected successful identity verification, got %.', v_result;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.fixture_profile_verification_state(
              '10000000-0000-0000-0000-000000000002'
          ) state
         WHERE state.is_verified IS TRUE
           AND state.verification_type = 'church_leadership_confirmation'
           AND state.profile_role = 'deacon'
           AND state.is_blocked IS FALSE
    ) THEN
        RAISE EXCEPTION 'Verification must update only verification fields and preserve role/block status.';
    END IF;

    SELECT public.fixture_profile_verification_audit_count(
        '10000000-0000-0000-0000-000000000002'
    ) INTO v_audit_count;
    IF v_audit_count <> 1 THEN
        RAISE EXCEPTION 'Successful verification must create exactly one audit row.';
    END IF;

    v_result := public.super_admin_set_profile_verification(
        '10000000-0000-0000-0000-000000000002',
        true,
        'church_leadership_confirmation',
        'Repeated confirmation for an already verified account.'
    );
    IF v_result->>'changed' IS DISTINCT FROM 'false' THEN
        RAISE EXCEPTION 'Repeated same-method verification must be idempotent.';
    END IF;
    SELECT public.fixture_profile_verification_audit_count(
        '10000000-0000-0000-0000-000000000002'
    ) INTO v_audit_count;
    IF v_audit_count <> 1 THEN
        RAISE EXCEPTION 'Idempotent verification must not create duplicate audit rows.';
    END IF;

    v_result := public.super_admin_set_profile_verification(
        '10000000-0000-0000-0000-000000000002',
        false,
        'none',
        'Verification revoked after the evidence review was withdrawn.'
    );
    IF v_result->>'changed' IS DISTINCT FROM 'true'
       OR v_result->>'is_verified' IS DISTINCT FROM 'false' THEN
        RAISE EXCEPTION 'Expected verification revocation, got %.', v_result;
    END IF;

    SELECT public.fixture_profile_verification_audit_count(
        '10000000-0000-0000-0000-000000000002'
    ) INTO v_audit_count;
    IF v_audit_count <> 2 THEN
        RAISE EXCEPTION 'Verification and revocation must both be audited.';
    END IF;

    SELECT * INTO v_row
      FROM public.super_admin_list_profile_verification_audit(100)
     WHERE target_profile_id = '10000000-0000-0000-0000-000000000002'
     ORDER BY created_at DESC
     LIMIT 1;
    IF v_row.action IS DISTINCT FROM 'verification_revoked'
       OR v_row.previous_is_verified IS DISTINCT FROM true
       OR v_row.new_is_verified IS DISTINCT FROM false
       OR v_row.new_verification_type IS DISTINCT FROM 'none'
       OR v_row.reason IS DISTINCT FROM 'Verification revoked after the evidence review was withdrawn.'
       OR v_row.actor_name IS DISTINCT FROM 'Platform Admin'
       OR v_row.target_name IS DISTINCT FROM 'Eligible Worker' THEN
        RAISE EXCEPTION 'Super Admin verification history must return the correct actor, target, decision and reason.';
    END IF;

    BEGIN
        PERFORM public.super_admin_set_profile_verification(
            '10000000-0000-0000-0000-000000000003',
            true,
            'in_person_identity_check',
            'Unconfirmed email must not be verified.'
        );
        RAISE EXCEPTION 'Expected unconfirmed email verification to be rejected.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    BEGIN
        PERFORM public.super_admin_set_profile_verification(
            '10000000-0000-0000-0000-000000000004',
            true,
            'in_person_identity_check',
            'Blocked profile must not be verified.'
        );
        RAISE EXCEPTION 'Expected blocked profile verification to be rejected.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    BEGIN
        PERFORM public.super_admin_set_profile_verification(
            '10000000-0000-0000-0000-000000000001',
            true,
            'in_person_identity_check',
            'Platform administrator must not self-verify.'
        );
        RAISE EXCEPTION 'Expected protected Super Admin profile change to be rejected.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    BEGIN
        PERFORM public.super_admin_set_profile_verification(
            '10000000-0000-0000-0000-000000000008',
            true,
            'invalid_method',
            'Invalid verification method should fail closed.'
        );
        RAISE EXCEPTION 'Expected invalid verification method to be rejected.';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;

    BEGIN
        PERFORM public.super_admin_set_profile_verification(
            '10000000-0000-0000-0000-000000000008',
            true,
            'in_person_identity_check',
            'Too short'
        );
        RAISE EXCEPTION 'Expected short audit reason to be rejected.';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
END;
$super_admin_tests$;

RESET ROLE;

-- A normal authenticated member cannot list candidates or change verification.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', true);
SELECT pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
DO $unauthorized$
BEGIN
    BEGIN
        PERFORM * FROM public.super_admin_list_profile_verification_users();
        RAISE EXCEPTION 'Expected non-Super Admin candidate listing to fail.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.super_admin_set_profile_verification(
            '10000000-0000-0000-0000-000000000008',
            true,
            'in_person_identity_check',
            'Ordinary members must not verify other profiles.'
        );
        RAISE EXCEPTION 'Expected non-Super Admin verification to fail.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM * FROM public.super_admin_list_profile_verification_audit(100);
        RAISE EXCEPTION 'Expected non-Super Admin verification-audit access to fail.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$unauthorized$;
RESET ROLE;

-- Even an allowlisted Super Admin cannot bypass the audited RPC with a direct
-- UPDATE against profiles. The trigger requires a one-use transaction grant.
DO $direct_update_guard$
BEGIN
    BEGIN
        UPDATE public.profiles
           SET is_verified = true,
               verification_type = 'in_person_identity_check'
         WHERE id = '10000000-0000-0000-0000-000000000002';
        RAISE EXCEPTION 'Direct profile verification update unexpectedly succeeded.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$direct_update_guard$;

COMMIT;

SELECT 'PASS: protected profile verification, eligibility checks, idempotency, revocation, private audit and direct-update guard' AS result;
