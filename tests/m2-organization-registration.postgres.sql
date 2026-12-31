\set ON_ERROR_STOP on

-- Disposable PostgreSQL 17 organisation-registration acceptance.
-- Builds the M2/P3 candidate chain locally; never connects to a live project.
\ir p3-release-migration-chain.postgres.sql

ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS admin_feedback text;
-- Supply the church identity/location fields used by the real registration
-- and branch-provisioning RPCs in this compact disposable M2/P3 fixture.
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS location text;
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS address text;
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS logo_url text;
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS join_code text;
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS code text;

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM private.platform_admins AS administrator
         WHERE administrator.user_id = auth.uid()
    );
$function$;

-- Test-only stand-in for the existing, OTP-verified church application RPC.
-- It preserves the essential insert path so the real M2 trigger provisions
-- the organisation and its primary branch before the wrapper attaches details.
CREATE OR REPLACE FUNCTION public.submit_church_application(
    p_name text,
    p_location text,
    p_address text,
    p_logo_url text,
    p_admin_position text,
    p_country_code text,
    p_billing_currency text,
    p_admin_phone text
)
RETURNS TABLE(church_id uuid, join_code text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church uuid := gen_random_uuid();
BEGIN
    IF v_actor IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.profiles AS profile
         WHERE profile.id = v_actor
           AND profile.role = 'member'
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
           AND profile.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Test applicant is not eligible.' USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.churches (
        id, name, status, applicant_user_id, country_code, billing_currency,
        subscription_status
    )
    VALUES (
        v_church, pg_catalog.btrim(p_name), 'pending', v_actor,
        pg_catalog.upper(pg_catalog.btrim(p_country_code)),
        pg_catalog.upper(pg_catalog.btrim(p_billing_currency)),
        'pending_trial'
    );

    UPDATE public.profiles
       SET church_id = v_church,
           is_approved = false
     WHERE id = v_actor;

    RETURN QUERY SELECT v_church, NULL::text;
END;
$function$;

INSERT INTO public.profiles (
    id, church_id, role, status, is_blocked, is_approved, username, full_name, display_name, email
)
VALUES (
    '20000000-0000-4000-8000-000000000099',
    NULL, 'member', 'active', false, false,
    'org-applicant', 'Organisation Applicant', 'Organisation Applicant', 'org-applicant@example.test'
);

\ir ../supabase/migrations/20261231100000_m2_organization_registration_applications.sql
\ir ../supabase/migrations/20261231110000_m2_additional_branch_onboarding.sql
\ir ../supabase/migrations/20261231120000_m2_existing_church_organization_affiliations.sql

CREATE OR REPLACE FUNCTION pg_temp.assert_true(p_condition boolean, p_message text)
RETURNS void LANGUAGE plpgsql AS $function$
BEGIN
    IF p_condition IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Organisation registration assertion failed: %', p_message;
    END IF;
END;
$function$;

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT *
  FROM public.submit_organization_church_application(
      'Grace Fellowship Network',
      'church_network',
      'UG-NGO-1042',
      'https://grace-network.example.org',
      'General Secretary',
      'Jane Doe',
      'Grace Fellowship Main Church',
      'Kampala',
      'Plot 12 Main Street',
      NULL,
      'Church Administrator',
      'UG',
      'UGX',
      '+256700000099'
  )
\gset registered_

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_registration_applications AS application
      WHERE application.id = :'registered_organization_application_id'::uuid
        AND application.organization_id = :'registered_organization_id'::uuid
        AND application.primary_church_id = :'registered_church_id'::uuid
        AND application.applicant_user_id = '20000000-0000-4000-8000-000000000099'
        AND application.application_status = 'pending'),
    'organisation application is persisted against the primary church and authenticated applicant'
);

SELECT pg_temp.assert_true(
    (SELECT organization.name = 'Grace Fellowship Network'
       FROM public.church_organizations AS organization
      WHERE organization.id = :'registered_organization_id'::uuid)
    AND
    (SELECT branch.church_id = :'registered_church_id'::uuid
       FROM public.church_organization_branches AS branch
      WHERE branch.organization_id = :'registered_organization_id'::uuid
        AND branch.church_id = :'registered_church_id'::uuid),
    'the registered parent organisation owns the first church as its primary branch'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.get_my_organization_registration_application() AS application
      WHERE application.organization_name = 'Grace Fellowship Network'
        AND application.organization_type = 'church_network'
        AND application.registration_number = 'UG-NGO-1042'
        AND application.representative_full_name = 'Jane Doe'
        AND application.representative_title = 'General Secretary'),
    'applicant can read their own organisation application'
);

SELECT pg_temp.assert_true(
    has_function_privilege('authenticated', 'public.submit_organization_church_application(text,text,text,text,text,text,text,text,text,text,text,text,text,text)', 'EXECUTE')
    AND has_function_privilege('authenticated', 'public.get_my_organization_registration_application()', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'public.submit_organization_church_application(text,text,text,text,text,text,text,text,text,text,text,text,text,text)', 'EXECUTE')
    AND NOT has_table_privilege('authenticated', 'private.organization_registration_applications', 'SELECT'),
    'application entry points are authenticated RPCs and the private table is not directly exposed'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000002',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 0 FROM public.get_my_organization_registration_application()),
    'a different signed-in profile cannot read another applicant organisation details'
);

DO $unauthorized_super_admin_list$
BEGIN
    PERFORM * FROM public.super_admin_list_organization_registration_applications();
    RAISE EXCEPTION 'Non-Super Admin unexpectedly listed organisation applications.';
EXCEPTION WHEN insufficient_privilege THEN
    NULL;
END;
$unauthorized_super_admin_list$;

INSERT INTO private.platform_admins (user_id)
VALUES ('20000000-0000-4000-8000-000000000001')
ON CONFLICT DO NOTHING;

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.super_admin_list_organization_registration_applications()
      WHERE primary_church_id = :'registered_church_id'::uuid
        AND organization_name = 'Grace Fellowship Network'
        AND representative_full_name = 'Jane Doe'),
    'Super Admin review RPC exposes organisation details to the existing church approval queue'
);

UPDATE public.churches
   SET status = 'changes requested',
       admin_feedback = 'Please attach the network authorisation letter.'
 WHERE id = :'registered_church_id'::uuid;

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.get_my_organization_registration_application()
      WHERE application_status = 'changes_requested'
        AND review_feedback = 'Please attach the network authorisation letter.'),
    'existing Super Admin church review decisions synchronize to the parent organisation application'
);

-- The existing Super Admin approval RPC promotes its verified primary
-- applicant to Church Admin before setting the church status to approved.
UPDATE public.profiles
   SET role = 'church_admin',
       is_approved = true
 WHERE id = '20000000-0000-4000-8000-000000000099';

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001',
    false
);

UPDATE public.churches
   SET status = 'approved',
       admin_feedback = NULL
 WHERE id = :'registered_church_id'::uuid;

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_registration_applications AS application
      WHERE application.id = :'registered_organization_application_id'::uuid
        AND application.application_status = 'approved'
        AND application.reviewed_at IS NOT NULL
        AND application.reviewed_by = '20000000-0000-4000-8000-000000000001'::uuid),
    'Super Admin primary-church approval transitions the parent organisation application to approved'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.organization_role_assignments AS assignment
      WHERE assignment.organization_id = :'registered_organization_id'::uuid
        AND assignment.user_id = '20000000-0000-4000-8000-000000000099'::uuid
        AND assignment.role_code = 'owner'
        AND assignment.assignment_status = 'active'
        AND assignment.revoked_at IS NULL),
    'approval of the primary church creates exactly one active Organisation Owner'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.get_my_organization_registration_application()
      WHERE application_status = 'approved'
        AND organization_name = 'Grace Fellowship Network'),
    'the applicant status page reflects the final organisation approval'
);

-- An active Owner requests a second church branch under this existing
-- organisation. The request must not create a church or a second org yet.
CREATE TEMP TABLE m2_organization_count_before_branch AS
SELECT count(*)::integer AS organization_count
  FROM public.church_organizations;

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT *
  FROM public.create_my_organization_branch_registration_application(
      :'registered_organization_id'::uuid,
      'Grace Fellowship Entebbe',
      'Entebbe',
      'Plot 18 Main Street',
      'UG',
      'ENT-01',
      'https://grace-network.example.org/entebbe-logo.png'
  )
\gset branch_application_

SELECT pg_temp.assert_true(
    :'branch_application_application_status' = 'pending'
    AND EXISTS (
        SELECT 1
          FROM private.organization_branch_registration_applications AS application
         WHERE application.id = :'branch_application_application_id'::uuid
           AND application.organization_id = :'registered_organization_id'::uuid
           AND application.requested_by = '20000000-0000-4000-8000-000000000099'::uuid
           AND application.application_status = 'pending'
           AND application.branch_church_id IS NULL
    ),
    'Owner branch request is stored as pending and does not create the church until approval'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = (SELECT organization_count FROM m2_organization_count_before_branch)
       FROM public.church_organizations)
    AND NOT EXISTS (
        SELECT 1 FROM public.churches AS church
         WHERE church.name = 'Grace Fellowship Entebbe'
    ),
    'submitting an additional-branch application does not create another church or organization before review'
);

-- A non-Owner cannot submit another branch request for the organization.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000002',
    false
);

DO $deny_non_owner_branch_request$
DECLARE
    v_organization_id uuid;
BEGIN
    SELECT application.organization_id
      INTO v_organization_id
      FROM private.organization_registration_applications AS application
     WHERE application.applicant_user_id = '20000000-0000-4000-8000-000000000099'
     LIMIT 1;

    BEGIN
        PERFORM * FROM public.create_my_organization_branch_registration_application(
            v_organization_id,
            'Unauthorized Branch',
            'Kampala',
            'Unauthorised Road',
            'UG',
            'NO-01',
            NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        RETURN;
    END;

    RAISE EXCEPTION 'Non-Owner unexpectedly submitted an additional branch application.';
END;
$deny_non_owner_branch_request$;

-- The Super Admin sees the pending request and asks for a branch-code change.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.super_admin_list_organization_branch_registration_applications()
      WHERE application_id = :'branch_application_application_id'::uuid
        AND organization_id = :'registered_organization_id'::uuid
        AND branch_name = 'Grace Fellowship Entebbe'),
    'Super Admin branch review RPC lists the requested branch with its target organization'
);

SELECT public.super_admin_review_organization_branch_registration_application(
    :'branch_application_application_id'::uuid,
    'request_changes',
    'Please confirm the branch code and provide the final physical location.'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT pg_temp.assert_true(
    NOT EXISTS (
        SELECT 1
          FROM private.organization_branch_provisioning_authorizations AS branch_auth
         WHERE branch_auth.backend_pid = pg_catalog.pg_backend_pid()
           AND branch_auth.transaction_id = pg_catalog.txid_current()
    )
    AND (SELECT count(*) = 1
       FROM public.list_my_organization_branch_registration_applications(
           :'registered_organization_id'::uuid
       ) AS application
      WHERE application.application_id = :'branch_application_application_id'::uuid
        AND application.application_status = 'changes_requested'
        AND application.review_feedback = 'Please confirm the branch code and provide the final physical location.'),
    'Owner can see Super Admin feedback on the branch application'
);

SELECT *
  FROM public.update_my_organization_branch_registration_application(
      :'branch_application_application_id'::uuid,
      'Grace Fellowship Entebbe',
      'Entebbe Municipality',
      'Plot 18 Main Street, Entebbe',
      'UG',
      'ENT-02',
      'https://grace-network.example.org/entebbe-logo.png'
  );

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_branch_registration_applications AS application
      WHERE application.id = :'branch_application_application_id'::uuid
        AND application.application_status = 'pending'
        AND application.review_feedback IS NULL
        AND application.branch_code = 'ENT-02'
        AND application.address = 'Plot 18 Main Street, Entebbe'),
    'Owner can revise a changes-requested branch application and resubmit it'
);

-- Super Admin approval provisions the church under the target organization,
-- leaves the existing billing anchor unchanged, and does not create a second
-- organization or another Owner.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001',
    false
);

SELECT public.super_admin_review_organization_branch_registration_application(
    :'branch_application_application_id'::uuid,
    'approve',
    NULL
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_branch_registration_applications AS application
      WHERE application.id = :'branch_application_application_id'::uuid
        AND application.application_status = 'approved'
        AND application.branch_church_id IS NOT NULL
        AND application.reviewed_by = '20000000-0000-4000-8000-000000000001'::uuid)
    AND EXISTS (
        SELECT 1
          FROM private.organization_branch_registration_applications AS application
          JOIN public.church_organization_branches AS branch
            ON branch.organization_id = application.organization_id
           AND branch.church_id = application.branch_church_id
          JOIN public.churches AS church
            ON church.id = branch.church_id
         WHERE application.id = :'branch_application_application_id'::uuid
           AND branch.branch_status = 'approved'
           AND branch.branch_code = 'ENT-02'
           AND church.status = 'approved'
           AND church.applicant_user_id IS NULL
           AND church.join_code IS NOT NULL
           AND church.subscription_status = 'active'),
    'Super Admin approval creates an approved branch, assigns its code and issues a member join code'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = (SELECT organization_count FROM m2_organization_count_before_branch)
       FROM public.church_organizations)
    AND (SELECT count(*) = 1
           FROM public.organization_billing_accounts AS account
          WHERE account.organization_id = :'registered_organization_id'::uuid
            AND account.bill_to_church_id = :'registered_church_id'::uuid)
    AND (SELECT count(*) = 1
           FROM public.organization_role_assignments AS assignment
          WHERE assignment.organization_id = :'registered_organization_id'::uuid
            AND assignment.user_id = '20000000-0000-4000-8000-000000000099'::uuid
            AND assignment.role_code = 'owner'
            AND assignment.assignment_status = 'active'
            AND assignment.revoked_at IS NULL),
    'additional branch approval reuses the existing organization billing account and creates no duplicate Owner or organization'
);

-- The owner-scoped status RPC must be checked as the organization Owner,
-- not with the Super Admin identity used for the approval decision.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT pg_temp.assert_true(
    NOT EXISTS (
        SELECT 1
          FROM private.organization_branch_provisioning_authorizations AS branch_auth
         WHERE branch_auth.backend_pid = pg_catalog.pg_backend_pid()
           AND branch_auth.transaction_id = pg_catalog.txid_current()
    )
    AND (SELECT count(*) = 1
       FROM public.list_my_organization_branch_registration_applications(
           :'registered_organization_id'::uuid
       ) AS application
      WHERE application.application_id = :'branch_application_application_id'::uuid
        AND application.application_status = 'approved'
        AND application.branch_church_id IS NOT NULL
        AND application.join_code IS NOT NULL),
    'Owner branch application status returns the join code only after approval'
);

-- Create a second, genuinely independent church organisation. The existing
-- church identity is approved under its own one-branch organisation and has an
-- active initial Owner. This is the source church requesting affiliation.
SELECT gen_random_uuid() AS source_church_id
\gset

INSERT INTO public.profiles (
    id, church_id, role, status, is_blocked, is_approved,
    username, full_name, display_name, email
)
VALUES (
    '20000000-0000-4000-8000-000000000098',
    NULL, 'church_admin', 'active', false, true,
    'independent-owner', 'Independent Church Owner', 'Independent Church Owner',
    'independent-owner@example.test'
);

INSERT INTO public.churches (
    id,
    name,
    location,
    address,
    join_code,
    code,
    applicant_user_id,
    subscription_status,
    trial_ends_at,
    logo_url,
    status,
    country_code,
    billing_currency
)
VALUES (
    :'source_church_id'::uuid,
    'Independent Hope Church',
    'Jinja',
    'Plot 4 Main Street, Jinja',
    'HOPECHURCH2026',
    'HOPECHURCH2026',
    '20000000-0000-4000-8000-000000000098'::uuid,
    'pending_trial',
    NULL,
    NULL,
    'pending',
    'UG',
    'UGX'
);

UPDATE public.profiles
   SET church_id = :'source_church_id'::uuid
 WHERE id = '20000000-0000-4000-8000-000000000098'::uuid;

UPDATE public.churches
   SET status = 'approved'
 WHERE id = :'source_church_id'::uuid;

SELECT branch.organization_id AS organization_id
  FROM public.church_organization_branches AS branch
 WHERE branch.church_id = :'source_church_id'::uuid
\gset source_

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.churches AS church
       JOIN public.church_organization_branches AS branch
         ON branch.church_id = church.id
       JOIN public.church_organizations AS organization
         ON organization.id = branch.organization_id
      WHERE church.id = :'source_church_id'::uuid
        AND church.status = 'approved'
        AND church.join_code = 'HOPECHURCH2026'
        AND organization.id = :'source_organization_id'::uuid
        AND organization.primary_church_id = church.id
        AND organization.status = 'active')
    AND (SELECT count(*) = 1
           FROM public.church_organization_branches AS branch
          WHERE branch.organization_id = :'source_organization_id'::uuid)
    AND (SELECT count(*) = 1
           FROM public.organization_role_assignments AS assignment
          WHERE assignment.organization_id = :'source_organization_id'::uuid
            AND assignment.user_id = '20000000-0000-4000-8000-000000000098'::uuid
            AND assignment.role_code = 'owner'
            AND assignment.assignment_status = 'active'
            AND assignment.revoked_at IS NULL),
    'source is an active independent one-branch church organisation with its own verified Owner'
);

-- The receiving organisation Owner uses the existing church join code to
-- request affiliation. The relationship remains pending source consent.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT *
  FROM public.create_my_organization_affiliation_application(
      :'registered_organization_id'::uuid,
      'HOPECHURCH2026'
  )
\gset affiliation_

SELECT pg_temp.assert_true(
    :'affiliation_application_status' = 'pending_source_consent'
    AND :'affiliation_source_organization_name' = 'Independent Hope Church'
    AND :'affiliation_source_church_name' = 'Independent Hope Church'
    AND EXISTS (
        SELECT 1
          FROM private.organization_affiliation_applications AS application
         WHERE application.id = :'affiliation_application_id'::uuid
           AND application.parent_organization_id = :'registered_organization_id'::uuid
           AND application.affiliate_organization_id = :'source_organization_id'::uuid
           AND application.affiliate_church_id = :'source_church_id'::uuid
           AND application.source_consent_status = 'pending'
           AND application.application_status = 'pending_source_consent'
    ),
    'receiving Owner creates a pending affiliation request against the existing independent church organisation'
);

SELECT pg_temp.assert_true(
    NOT EXISTS (
        SELECT 1
          FROM public.organization_affiliations AS affiliation
         WHERE affiliation.affiliate_organization_id = :'source_organization_id'::uuid
    )
    AND EXISTS (
        SELECT 1
          FROM public.church_organization_branches AS branch
         WHERE branch.organization_id = :'source_organization_id'::uuid
           AND branch.church_id = :'source_church_id'::uuid
    ),
    'requesting affiliation does not move the source church or create an approved affiliation before consent'
);

-- A non-Owner cannot initiate an affiliation request.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000002',
    false
);

DO $deny_non_owner_affiliation_request$
DECLARE
    v_parent_organization_id uuid;
BEGIN
    SELECT organization.id
      INTO v_parent_organization_id
      FROM public.church_organizations AS organization
     WHERE organization.name = 'Grace Fellowship Network'
     LIMIT 1;

    BEGIN
        PERFORM *
          FROM public.create_my_organization_affiliation_application(
              v_parent_organization_id,
              'HOPECHURCH2026'
          );
    EXCEPTION WHEN insufficient_privilege THEN
        RETURN;
    END;
    RAISE EXCEPTION 'Non-Owner unexpectedly created an organisation affiliation request.';
END;
$deny_non_owner_affiliation_request$;

-- Only the existing independent church Owner can consent or decline.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000098',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.list_my_incoming_organization_affiliation_requests()
      WHERE application_id = :'affiliation_application_id'::uuid
        AND affiliate_organization_id = :'source_organization_id'::uuid
        AND parent_organization_id = :'registered_organization_id'::uuid
        AND parent_organization_name = 'Grace Fellowship Network'),
    'existing source Owner can see the incoming request before consenting'
);

SELECT public.respond_to_my_organization_affiliation_request(
    :'affiliation_application_id'::uuid,
    'accept',
    NULL
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_affiliation_applications AS application
      WHERE application.id = :'affiliation_application_id'::uuid
        AND application.source_consent_status = 'accepted'
        AND application.source_consent_by = '20000000-0000-4000-8000-000000000098'::uuid
        AND application.source_consent_at IS NOT NULL
        AND application.application_status = 'pending_platform_review'),
    'source church Owner explicitly consents and the request advances to platform review'
);

-- Super Admin final approval is a distinct, third decision.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.super_admin_list_organization_affiliation_applications()
      WHERE application_id = :'affiliation_application_id'::uuid
        AND parent_organization_id = :'registered_organization_id'::uuid
        AND affiliate_organization_id = :'source_organization_id'::uuid
        AND source_consent_status = 'accepted'
        AND source_consent_by_name = 'Independent Church Owner'),
    'Super Admin review queue requires and displays the existing church Owner consent'
);

SELECT public.super_admin_review_organization_affiliation_application(
    :'affiliation_application_id'::uuid,
    'approve',
    NULL
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.organization_affiliations AS affiliation
      WHERE affiliation.parent_organization_id = :'registered_organization_id'::uuid
        AND affiliation.affiliate_organization_id = :'source_organization_id'::uuid
        AND affiliation.affiliate_church_id = :'source_church_id'::uuid
        AND affiliation.requested_by = '20000000-0000-4000-8000-000000000099'::uuid
        AND affiliation.source_consent_by = '20000000-0000-4000-8000-000000000098'::uuid
        AND affiliation.approved_by = '20000000-0000-4000-8000-000000000001'::uuid
        AND affiliation.affiliation_status = 'active')
    AND (SELECT count(*) = 1
           FROM private.organization_affiliation_applications AS application
          WHERE application.id = :'affiliation_application_id'::uuid
            AND application.application_status = 'affiliated'
            AND application.reviewed_by = '20000000-0000-4000-8000-000000000001'::uuid
            AND application.reviewed_at IS NOT NULL),
    'Super Admin approval records the three-party affiliation decision'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.church_organization_branches AS branch
      WHERE branch.organization_id = :'source_organization_id'::uuid
        AND branch.church_id = :'source_church_id'::uuid)
    AND NOT EXISTS (
        SELECT 1
          FROM public.church_organization_branches AS branch
         WHERE branch.organization_id = :'registered_organization_id'::uuid
           AND branch.church_id = :'source_church_id'::uuid
    )
    AND (SELECT count(*) = 1
           FROM public.organization_billing_accounts AS account
          WHERE account.organization_id = :'source_organization_id'::uuid
            AND account.bill_to_church_id = :'source_church_id'::uuid)
    AND (SELECT count(*) = 1
           FROM public.organization_billing_accounts AS account
          WHERE account.organization_id = :'registered_organization_id'::uuid
            AND account.bill_to_church_id = :'registered_church_id'::uuid)
    AND (SELECT count(*) = 1
           FROM public.branch_memberships AS membership
          WHERE membership.organization_id = :'source_organization_id'::uuid
            AND membership.church_id = :'source_church_id'::uuid
            AND membership.user_id = '20000000-0000-4000-8000-000000000098'::uuid
            AND membership.membership_status = 'active')
    AND (SELECT count(*) = 1
           FROM public.organization_role_assignments AS assignment
          WHERE assignment.organization_id = :'source_organization_id'::uuid
            AND assignment.user_id = '20000000-0000-4000-8000-000000000098'::uuid
            AND assignment.role_code = 'owner'
            AND assignment.assignment_status = 'active'
            AND assignment.revoked_at IS NULL),
    'approved affiliation preserves the source branch, members, Owner and both organisations original billing anchors'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.list_my_organization_affiliations(
           :'registered_organization_id'::uuid
       ) AS affiliation
      WHERE affiliation.affiliation_id = (
          SELECT id FROM public.organization_affiliations
           WHERE affiliate_organization_id = :'source_organization_id'::uuid
      )
        AND affiliation.relationship_role = 'affiliate'
        AND affiliation.related_organization_name = 'Independent Hope Church'),
    'receiving organisation Owner can see the independent church in its affiliated-organisation directory'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000098',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.list_my_organization_affiliations(
           :'source_organization_id'::uuid
       ) AS affiliation
      WHERE affiliation.relationship_role = 'parent'
        AND affiliation.related_organization_name = 'Grace Fellowship Network'),
    'existing independent church Owner can see the receiving parent organisation in its governance workspace'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_audit_log AS audit
      WHERE audit.organization_id = :'registered_organization_id'::uuid
        AND audit.action = 'organization_affiliation_approved')
    AND (SELECT count(*) = 1
           FROM private.organization_audit_log AS audit
          WHERE audit.organization_id = :'source_organization_id'::uuid
            AND audit.action = 'organization_affiliation_approved'),
    'the final platform decision is privately audited against both organisations'
);

SELECT 'M2 existing independent church organisation affiliation PostgreSQL 17 acceptance passed.' AS result;
