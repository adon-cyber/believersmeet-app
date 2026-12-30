\set ON_ERROR_STOP on

-- Start with the complete existing P1 Visitor CRM fixture and acceptance suite.
-- Everything runs in the isolated PostgreSQL 17 container, never Staging.
\i tests/church-visitor-management.runtime.sql

-- Minimal organization/branch authority tables for the M2.4-G2 visitor slice.
CREATE TABLE public.church_organizations (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL,
    primary_church_id uuid NOT NULL REFERENCES public.churches(id)
);

CREATE TABLE public.church_organization_branches (
    organization_id uuid NOT NULL REFERENCES public.church_organizations(id),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    branch_status text NOT NULL,
    PRIMARY KEY (organization_id, church_id)
);

CREATE TABLE public.branch_memberships (
    organization_id uuid NOT NULL REFERENCES public.church_organizations(id),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    membership_status text NOT NULL,
    membership_source text NOT NULL,
    is_approved boolean NOT NULL,
    is_billable_member boolean NOT NULL DEFAULT true,
    joined_at timestamptz,
    profile_status_snapshot text NOT NULL,
    profile_is_blocked_snapshot boolean NOT NULL,
    PRIMARY KEY (organization_id, church_id, user_id)
);

CREATE TABLE public.branch_role_assignments (
    organization_id uuid NOT NULL REFERENCES public.church_organizations(id),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    role_code text NOT NULL,
    assignment_status text NOT NULL,
    revoked_at timestamptz,
    PRIMARY KEY (organization_id, church_id, user_id, role_code)
);

INSERT INTO public.churches (id, name, status)
VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'Church Alpha - Secondary Branch', 'approved');

INSERT INTO public.church_organizations (id, name, status, primary_church_id)
VALUES ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'Church Alpha Organization', 'active',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');

INSERT INTO public.church_organization_branches (organization_id, church_id, branch_status)
VALUES
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','approved'),
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','cccccccc-cccc-4ccc-8ccc-cccccccccccc','approved');

-- Profile church_id remains Alpha for the Branch Admin and worker. Their
-- secondary-branch rights come only from explicit branch membership/role rows.
INSERT INTO public.branch_memberships (
    organization_id, church_id, user_id, membership_status, membership_source,
    is_approved, is_billable_member, joined_at,
    profile_status_snapshot, profile_is_blocked_snapshot
)
SELECT 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
       branch.church_id,
       profile.id,
       'active',
       'explicit_invitation',
       true,
       true,
       pg_catalog.statement_timestamp(),
       profile.status,
       profile.is_blocked
FROM public.profiles AS profile
CROSS JOIN (
    VALUES
      ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid),
      ('cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid)
) AS branch(church_id)
WHERE profile.id = '11111111-1111-4111-8111-111111111111';

INSERT INTO public.branch_role_assignments (
    organization_id, church_id, user_id, role_code, assignment_status, revoked_at
)
VALUES
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '11111111-1111-4111-8111-111111111111','branch_admin','active',NULL),
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  '11111111-1111-4111-8111-111111111111','branch_admin','active',NULL);

-- Worker has secondary branch membership, but no branch_admin role.
INSERT INTO public.branch_memberships (
    organization_id, church_id, user_id, membership_status, membership_source,
    is_approved, is_billable_member, joined_at,
    profile_status_snapshot, profile_is_blocked_snapshot
)
SELECT 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
       'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
       profile.id,
       'active',
       'explicit_invitation',
       true,
       true,
       pg_catalog.statement_timestamp(),
       profile.status,
       profile.is_blocked
FROM public.profiles AS profile
WHERE profile.id = '22222222-2222-4222-8222-222222222222';

-- Ordinary member has branch membership (eligible for linking) but no Visitor
-- Branch Admin authority.
INSERT INTO public.branch_memberships (
    organization_id, church_id, user_id, membership_status, membership_source,
    is_approved, is_billable_member, joined_at,
    profile_status_snapshot, profile_is_blocked_snapshot
)
SELECT 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
       'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
       profile.id,
       'active',
       'explicit_invitation',
       true,
       true,
       pg_catalog.statement_timestamp(),
       profile.status,
       profile.is_blocked
FROM public.profiles AS profile
WHERE profile.id = '33333333-3333-4333-8333-333333333333';

CREATE OR REPLACE FUNCTION private.m2_finance_branch_member_is_active(
    p_user_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM public.profiles AS profile
              JOIN public.churches AS church
                ON church.id = p_church_id
              JOIN public.branch_memberships AS membership
                ON membership.user_id = profile.id
               AND membership.church_id = church.id
             WHERE profile.id = p_user_id
               AND profile.status = 'active'
               AND COALESCE(profile.is_blocked, false) IS FALSE
               AND church.status = 'approved'
               AND membership.membership_status = 'active'
               AND membership.profile_status_snapshot = 'active'
               AND membership.profile_is_blocked_snapshot IS FALSE
       );
$function$;
ALTER FUNCTION private.m2_finance_branch_member_is_active(uuid,uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.m2_finance_branch_member_is_active(uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.m2_finance_user_has_branch_role(
    p_user_id uuid,
    p_church_id uuid,
    p_role_code text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT private.m2_finance_branch_member_is_active(p_user_id, p_church_id)
       AND EXISTS (
            SELECT 1
              FROM public.branch_role_assignments AS assignment
             WHERE assignment.user_id = p_user_id
               AND assignment.church_id = p_church_id
               AND assignment.role_code = pg_catalog.btrim(COALESCE(p_role_code, ''))
               AND assignment.assignment_status = 'active'
               AND assignment.revoked_at IS NULL
       );
$function$;
ALTER FUNCTION private.m2_finance_user_has_branch_role(uuid,uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.m2_finance_user_has_branch_role(uuid,uuid,text)
    FROM PUBLIC, anon, authenticated, service_role;

-- Apply the real candidate branch-scope migration after the actual P1 tables
-- and retention cron/consent fixtures have been created.
\i supabase/migrations/20261230130000_m2_visitor_branch_scope.sql
\i supabase/migrations/20261230140000_m2_visitor_branch_reporting.sql

-- Keep the retention heartbeat healthy in this isolated fixture.
UPDATE private.church_visitor_retention_control
   SET last_success_at = pg_catalog.statement_timestamp(),
       updated_at = pg_catalog.statement_timestamp()
 WHERE singleton_id IS TRUE;

-- The legacy profile pointer remains the primary branch even when the person
-- administers the secondary branch explicitly.
DO $visitor_secondary_branch_options$
DECLARE
    v_options jsonb;
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '11111111-1111-4111-8111-111111111111', false);
    v_options := public.get_my_visitor_admin_branch_options();

    IF pg_catalog.jsonb_array_length(v_options) <> 2
       OR NOT (v_options @> '[{"branch_id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","is_primary":true}]'::jsonb)
       OR NOT (v_options @> '[{"branch_id":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","is_primary":false}]'::jsonb) THEN
        RAISE EXCEPTION 'M2.4-G2 failed: Branch Admin options did not return exactly the caller''s two explicitly authorized visitor branches.';
    END IF;

    IF (SELECT church_id FROM public.profiles
        WHERE id = '11111111-1111-4111-8111-111111111111')
       <> 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid THEN
        RAISE EXCEPTION 'M2.4-G2 failed: selecting a visitor branch rewrote profiles.church_id.';
    END IF;
END;
$visitor_secondary_branch_options$;

-- A Branch Admin configures and captures a consented visitor on the secondary
-- branch, despite still having Alpha as profiles.church_id.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub',
    '11111111-1111-4111-8111-111111111111', false);

SELECT public.configure_church_visitor_intake(
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    true,
    'secondary-v1',
    'I agree that the secondary branch may contact me about my visit and ways to connect. This is optional and is not permission for general marketing.',
    365
);

SELECT set_config('m2.visitor_id',
    public.create_church_visitor(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'Secondary Branch Visitor',
        'secondary-visitor@example.test',
        '+256700123456',
        'phone',
        'staff_assisted',
        'secondary-v1',
        true,
        NULL
    )::text,
    false);

DO $visitor_secondary_admin_access$
DECLARE
    v_visitor_id uuid := current_setting('m2.visitor_id')::uuid;
    v_rows integer;
    v_worker_count integer;
BEGIN
    SELECT count(*)::integer INTO v_rows
      FROM public.get_church_visitors(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 100, 0
      )
     WHERE visitor_id = v_visitor_id;

    IF v_rows <> 1 THEN
        RAISE EXCEPTION 'M2.4-G2 failed: Visitor Branch Admin could not read the secondary branch register.';
    END IF;

    SELECT count(*)::integer INTO v_worker_count
      FROM public.get_church_visitor_followup_workers(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
      )
     WHERE profile_id = '22222222-2222-4222-8222-222222222222';

    IF v_worker_count <> 1 THEN
        RAISE EXCEPTION 'M2.4-G2 failed: secondary-branch directory omitted an explicitly active branch member.';
    END IF;
END;
$visitor_secondary_admin_access$;

-- The Branch Admin assigns a verified member of this branch. The assignee's
-- profile still points to Alpha, but explicit Gamma membership authorizes work.
SELECT public.assign_church_visitor(
    current_setting('m2.visitor_id')::uuid,
    '22222222-2222-4222-8222-222222222222',
    pg_catalog.statement_timestamp()+interval '2 days'
);

-- A different organization's Church Admin cannot administer or enumerate
-- this visitor branch, despite being a Church Admin on their own primary branch.
SELECT pg_catalog.set_config('request.jwt.claim.sub',
    '44444444-4444-4444-8444-444444444444', false);
DO $visitor_foreign_admin_denied$
BEGIN
    IF public.get_my_visitor_admin_branch_options() <> '[]'::jsonb THEN
        RAISE EXCEPTION 'M2.4-G2 failed: unrelated Church Admin received Visitor Branch Admin options.';
    END IF;

    BEGIN
        PERFORM * FROM public.get_church_visitors(
            'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 100, 0
        );
        RAISE EXCEPTION 'M2.4-G2 failed: unrelated Church Admin read another organization''s visitor PII.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$visitor_foreign_admin_denied$;

-- A member of the secondary branch without the branch_admin role cannot
-- enumerate the register or change intake settings.
SELECT pg_catalog.set_config('request.jwt.claim.sub',
    '33333333-3333-4333-8333-333333333333', false);
DO $visitor_member_admin_denied$
BEGIN
    BEGIN
        PERFORM * FROM public.get_church_visitors(
            'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 100, 0
        );
        RAISE EXCEPTION 'M2.4-G2 failed: ordinary branch member read the Visitor PII register.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        PERFORM public.configure_church_visitor_intake(
            'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
            false, 'secondary-v1',
            'I agree that the secondary branch may contact me about my visit and ways to connect. This is optional and is not permission for general marketing.',
            365
        );
        RAISE EXCEPTION 'M2.4-G2 failed: ordinary branch member changed Visitor intake settings.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    IF public.get_my_visitor_admin_branch_options() <> '[]'::jsonb THEN
        RAISE EXCEPTION 'M2.4-G2 failed: ordinary branch member saw Branch Admin options.';
    END IF;
END;
$visitor_member_admin_denied$;

-- Assigned worker sees only the record assigned to them; no directory or
-- Branch Admin privilege is implied by the assignment.
SELECT pg_catalog.set_config('request.jwt.claim.sub',
    '22222222-2222-4222-8222-222222222222', false);
DO $visitor_assigned_worker_access$
DECLARE
    v_visitor_id uuid := current_setting('m2.visitor_id')::uuid;
    v_rows integer;
BEGIN
    SELECT count(*)::integer INTO v_rows
      FROM public.get_my_assigned_church_visitors(100,0)
     WHERE visitor_id = v_visitor_id;

    IF v_rows <> 1 THEN
        RAISE EXCEPTION 'M2.4-G2 failed: explicitly assigned secondary-branch worker could not see their assigned visitor.';
    END IF;

    BEGIN
        PERFORM * FROM public.get_church_visitors(
            'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 100, 0
        );
        RAISE EXCEPTION 'M2.4-G2 failed: assigned worker could read the full Visitor PII register.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$visitor_assigned_worker_access$;

-- Branch and worker aggregate reports follow the explicit selected branch.
DO $visitor_branch_report_access$
DECLARE
    v_admin_created bigint;
    v_worker_active bigint;
    v_branch_options jsonb;
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '11111111-1111-4111-8111-111111111111', false);

    SELECT report.consented_profiles_created INTO v_admin_created
      FROM public.get_church_visitor_report(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        pg_catalog.statement_timestamp()-interval '7 days',
        pg_catalog.statement_timestamp()+interval '1 minute'
      ) AS report;

    IF v_admin_created <> 1 THEN
        RAISE EXCEPTION 'M2.4-G2 reports failed: Visitor Branch Admin report did not count only the secondary branch visitor.';
    END IF;

    PERFORM public.record_visitor_report_export(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'visitor_followup',
        pg_catalog.statement_timestamp()-interval '7 days',
        pg_catalog.statement_timestamp()+interval '1 minute',
        1
    );

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '22222222-2222-4222-8222-222222222222', false);

    v_branch_options := public.get_my_visitor_followup_branch_options();
    IF pg_catalog.jsonb_array_length(v_branch_options) <> 1
       OR NOT (v_branch_options @> '[{"branch_id":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","is_primary":false}]'::jsonb) THEN
        RAISE EXCEPTION 'M2.4-G2 reports failed: worker branch options did not expose only their explicitly assigned active branch.';
    END IF;

    SELECT report.active_assignments INTO v_worker_active
      FROM public.get_my_visitor_followup_report(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        pg_catalog.statement_timestamp()-interval '7 days',
        pg_catalog.statement_timestamp()+interval '1 minute'
      ) AS report;

    IF v_worker_active <> 1 THEN
        RAISE EXCEPTION 'M2.4-G2 reports failed: worker report included the wrong branch or another worker''s assignments.';
    END IF;

    PERFORM public.record_visitor_report_export(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'my_visitor_followup',
        pg_catalog.statement_timestamp()-interval '7 days',
        pg_catalog.statement_timestamp()+interval '1 minute',
        1
    );

END;
$visitor_branch_report_access$;

-- Inspect the private audit table only as the database owner. The RPC calls
-- above were made while SET ROLE authenticated and do not grant table access.
RESET ROLE;
DO $visitor_report_audit_verified$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM private.church_report_export_audit_log AS audit
        WHERE audit.church_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
          AND audit.actor_profile_id = '11111111-1111-4111-8111-111111111111'
          AND audit.report_type = 'visitor_followup'
    ) THEN
        RAISE EXCEPTION 'M2.4-G2 reports failed: aggregate visitor export audit did not record the explicitly selected branch.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.church_report_export_audit_log AS audit
        WHERE audit.church_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
          AND audit.actor_profile_id = '22222222-2222-4222-8222-222222222222'
          AND audit.report_type = 'my_visitor_followup'
    ) THEN
        RAISE EXCEPTION 'M2.4-G2 reports failed: worker export audit did not record the assigned branch.';
    END IF;
END;
$visitor_report_audit_verified$;

-- Membership revocation immediately removes assigned-worker access. The
-- visitor record and assignment remain private and auditable; no profile
-- primary pointer update is involved.
RESET ROLE;
UPDATE public.branch_memberships
   SET membership_status = 'revoked'
 WHERE church_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
   AND user_id = '22222222-2222-4222-8222-222222222222';

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub',
    '22222222-2222-4222-8222-222222222222', false);
DO $visitor_revoked_worker_denied$
DECLARE
    v_visitor_id uuid := current_setting('m2.visitor_id')::uuid;
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.get_my_assigned_church_visitors(100,0)
        WHERE visitor_id = v_visitor_id
    ) THEN
        RAISE EXCEPTION 'M2.4-G2 failed: revoked branch member retained access to an assigned visitor.';
    END IF;

    BEGIN
        PERFORM public.record_my_church_visitor_followup(
            (SELECT assignment.id
             FROM private.church_visitor_assignments AS assignment
             WHERE assignment.visitor_id = v_visitor_id
               AND assignment.status = 'active'),
            'contacted',
            NULL,
            'phone',
            'contacted',
            NULL
        );
        RAISE EXCEPTION 'M2.4-G2 failed: revoked branch worker could still update visitor follow-up.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$visitor_revoked_worker_denied$;
RESET ROLE;

SELECT 'PASS: M2.4-G2 secondary-branch Visitor Branch Admin, assigned-worker and revocation privacy acceptance' AS result;
