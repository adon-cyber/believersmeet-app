\set ON_ERROR_STOP on

-- Rehearse the complete M2/P3, organisation-registration and additional-branch
-- chain before testing affiliation between two already approved organisations.
-- This script runs only in the disposable PostgreSQL 17 GitHub Actions service.
\ir m2-organization-registration.postgres.sql
\ir ../supabase/migrations/20261231120000_m2_organization_affiliation_review.sql

-- Create a second, independently registered church. The established M2 church
-- provisioning and approval triggers create its own organisation, primary
-- branch, billing account, memberships and initial Owner.
INSERT INTO public.profiles (
    id, church_id, role, status, is_blocked, is_approved,
    username, full_name, display_name, email
)
VALUES (
    '20000000-0000-4000-8000-000000000098',
    NULL, 'member', 'active', false, false,
    'source-owner', 'Source Church Owner', 'Source Church Owner', 'source-owner@example.test'
);

INSERT INTO public.churches (
    id, name, status, applicant_user_id, country_code, billing_currency,
    subscription_status, location, address, join_code
)
VALUES (
    '20000000-0000-4000-8000-000000000097',
    'St Mark Independent Church',
    'pending',
    '20000000-0000-4000-8000-000000000098',
    'UG',
    'UGX',
    'pending_trial',
    'Jinja',
    'Plot 7 Main Street, Jinja',
    'STMARK097'
);

UPDATE public.profiles
   SET church_id = '20000000-0000-4000-8000-000000000097',
       role = 'church_admin',
       is_approved = true
 WHERE id = '20000000-0000-4000-8000-000000000098';

UPDATE public.churches
   SET status = 'approved'
 WHERE id = '20000000-0000-4000-8000-000000000097';

SELECT branch.organization_id AS id
  FROM public.church_organization_branches AS branch
 WHERE branch.church_id = '20000000-0000-4000-8000-000000000097'
\gset affiliation_source_

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.church_organizations AS organization
       JOIN public.church_organization_branches AS branch
         ON branch.organization_id = organization.id
        AND branch.church_id = organization.primary_church_id
       JOIN public.organization_billing_accounts AS account
         ON account.organization_id = organization.id
        AND account.bill_to_church_id = organization.primary_church_id
      WHERE organization.id = :'affiliation_source_id'::uuid
        AND organization.status = 'active'
        AND organization.primary_church_id = '20000000-0000-4000-8000-000000000097'
        AND branch.branch_status = 'approved'),
    'the source independent church has its own active organisation, primary branch and billing anchor before requesting affiliation'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.organization_role_assignments AS assignment
      WHERE assignment.organization_id = :'affiliation_source_id'::uuid
        AND assignment.user_id = '20000000-0000-4000-8000-000000000098'::uuid
        AND assignment.role_code = 'owner'
        AND assignment.assignment_status = 'active'
        AND assignment.revoked_at IS NULL)
    AND (SELECT count(*) = 1
           FROM public.organization_role_assignments AS assignment
          WHERE assignment.organization_id = :'registered_organization_id'::uuid
            AND assignment.user_id = '20000000-0000-4000-8000-000000000099'::uuid
            AND assignment.role_code = 'owner'
            AND assignment.assignment_status = 'active'
            AND assignment.revoked_at IS NULL),
    'both source and target organisations have a separate active Organisation Owner'
);

CREATE TEMP TABLE m2_affiliation_org_snapshot AS
SELECT id, primary_church_id, billing_currency, status
  FROM public.church_organizations
 WHERE id IN (
       :'affiliation_source_id'::uuid,
       :'registered_organization_id'::uuid
 );

CREATE TEMP TABLE m2_affiliation_billing_snapshot AS
SELECT organization_id, bill_to_church_id, billing_contact_user_id, billing_currency
  FROM public.organization_billing_accounts
 WHERE organization_id IN (
       :'affiliation_source_id'::uuid,
       :'registered_organization_id'::uuid
 );

CREATE TEMP TABLE m2_affiliation_branch_snapshot AS
SELECT organization_id, church_id, branch_code, branch_status
  FROM public.church_organization_branches
 WHERE organization_id IN (
       :'affiliation_source_id'::uuid,
       :'registered_organization_id'::uuid
 );

CREATE TEMP TABLE m2_affiliation_org_member_snapshot AS
SELECT organization_id, user_id, membership_status, membership_source, joined_at
  FROM public.organization_memberships
 WHERE organization_id IN (
       :'affiliation_source_id'::uuid,
       :'registered_organization_id'::uuid
 );

CREATE TEMP TABLE m2_affiliation_branch_member_snapshot AS
SELECT organization_id, church_id, user_id, membership_status, membership_source,
       is_approved, is_billable_member, joined_at
  FROM public.branch_memberships
 WHERE organization_id IN (
       :'affiliation_source_id'::uuid,
       :'registered_organization_id'::uuid
 );

CREATE TEMP TABLE m2_affiliation_subscription_snapshot AS
SELECT id, organization_id, church_id, currency, status
  FROM public.church_subscriptions
 WHERE organization_id IN (
       :'affiliation_source_id'::uuid,
       :'registered_organization_id'::uuid
 );

-- Source Owner explicitly requests a directory-only relationship.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000098',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.search_my_organization_affiliation_targets(
           :'affiliation_source_id'::uuid,
           'Grace Fellowship'
       ) AS target
      WHERE target.target_organization_id = :'registered_organization_id'::uuid
        AND target.target_organization_name = 'Grace Fellowship Network'),
    'source Owner can search active network organisations without receiving private member or financial details'
);

SELECT *
  FROM public.create_my_organization_affiliation_application(
      :'affiliation_source_id'::uuid,
      :'registered_organization_id'::uuid,
      'church_network_member',
      'St Mark seeks a directory-only relationship with Grace Fellowship Network for ministry coordination and public network identification.',
      true
  )
\gset affiliation_application_

SELECT pg_temp.assert_true(
    :'affiliation_application_application_status' = 'pending_target_consent'
    AND (SELECT count(*) = 1
           FROM private.organization_affiliation_applications AS application
          WHERE application.id = :'affiliation_application_application_id'::uuid
            AND application.source_organization_id = :'affiliation_source_id'::uuid
            AND application.target_organization_id = :'registered_organization_id'::uuid
            AND application.source_owner_consent_by = '20000000-0000-4000-8000-000000000098'::uuid
            AND application.directory_sharing_consent IS TRUE
            AND application.application_status = 'pending_target_consent'),
    'source Owner consent is recorded and the request waits for target Owner consent'
);

SELECT pg_temp.assert_true(
    NOT EXISTS (
        SELECT 1 FROM private.organization_affiliations AS affiliation
         WHERE affiliation.source_organization_id = :'affiliation_source_id'::uuid
            OR affiliation.target_organization_id = :'registered_organization_id'::uuid
    ),
    'submitting a request does not create an affiliation before target and platform consent'
);

-- An unrelated profile cannot accept the target organisation's affiliation.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000002',
    false
);

DO $deny_unrelated_affiliation_response$
DECLARE
    v_application_id uuid;
BEGIN
    SELECT application.id
      INTO v_application_id
      FROM private.organization_affiliation_applications AS application
     WHERE application.reason LIKE 'St Mark seeks a directory-only relationship%';

    BEGIN
        PERFORM public.respond_my_organization_affiliation_application(
            v_application_id,
            'approve',
            'Unauthorised consent attempt.'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        RETURN;
    END;

    RAISE EXCEPTION 'An unrelated profile unexpectedly approved the target organisation affiliation.';
END;
$deny_unrelated_affiliation_response$;

-- Source Owner cannot give consent on behalf of the target network.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000098',
    false
);

DO $deny_source_owner_target_consent$
DECLARE
    v_application_id uuid;
BEGIN
    SELECT application.id
      INTO v_application_id
      FROM private.organization_affiliation_applications AS application
     WHERE application.reason LIKE 'St Mark seeks a directory-only relationship%';

    BEGIN
        PERFORM public.respond_my_organization_affiliation_application(
            v_application_id,
            'approve',
            NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        RETURN;
    END;

    RAISE EXCEPTION 'The source Owner unexpectedly approved the target network consent step.';
END;
$deny_source_owner_target_consent$;

-- Target Owner accepts. The request moves only to platform review.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT public.respond_my_organization_affiliation_application(
    :'affiliation_application_application_id'::uuid,
    'approve',
    'The network accepts a directory-only affiliation; no private records or finances are shared.'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_affiliation_applications AS application
      WHERE application.id = :'affiliation_application_application_id'::uuid
        AND application.application_status = 'pending_platform_review'
        AND application.target_owner_consent_by = '20000000-0000-4000-8000-000000000099'::uuid
        AND application.target_owner_consent_at IS NOT NULL),
    'target Owner consent is recorded separately and routes the application to Super Admin review'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.list_my_organization_affiliation_applications(
           :'registered_organization_id'::uuid
       ) AS application
      WHERE application.application_id = :'affiliation_application_application_id'::uuid
        AND application.viewer_side = 'target'
        AND application.application_status = 'pending_platform_review'),
    'target Owner can see the consented affiliation request in the network organisation'
);

-- The platform asks for clarification. The source Owner must resubmit, which
-- clears target consent and requires the proposed network Owner to consent
-- again before final platform approval.
SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.super_admin_list_organization_affiliation_applications()
      WHERE application_id = :'affiliation_application_application_id'::uuid
        AND source_organization_id = :'affiliation_source_id'::uuid
        AND target_organization_id = :'registered_organization_id'::uuid
        AND target_consent_by = '20000000-0000-4000-8000-000000000099'::uuid),
    'Super Admin review queue lists the request only after both Owner consents are recorded'
);

SELECT public.super_admin_review_organization_affiliation_application(
    :'affiliation_application_application_id'::uuid,
    'request_changes',
    'Please clarify the public directory contact boundary and confirm that no shared member directory is requested.'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000098',
    false
);

SELECT public.resubmit_my_organization_affiliation_application(
    :'affiliation_application_application_id'::uuid,
    'church_network_member',
    'St Mark requests a public directory affiliation with Grace Fellowship Network. The relationship is limited to public organisation identity and directory listing only; it provides no member directory, administrative authority, operational data or financial access.',
    true
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_affiliation_applications AS application
      WHERE application.id = :'affiliation_application_application_id'::uuid
        AND application.application_status = 'pending_target_consent'
        AND application.target_owner_consent_by IS NULL
        AND application.target_owner_consent_at IS NULL
        AND application.source_owner_consent_by = '20000000-0000-4000-8000-000000000098'::uuid),
    'source Owner resubmission resets target consent and requires a fresh network decision'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT public.respond_my_organization_affiliation_application(
    :'affiliation_application_application_id'::uuid,
    'approve',
    'The network Owner reconfirms directory-only affiliation after the source clarification.'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001',
    false
);

SELECT public.super_admin_review_organization_affiliation_application(
    :'affiliation_application_application_id'::uuid,
    'approve',
    NULL
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_affiliations AS affiliation
      WHERE affiliation.application_id = :'affiliation_application_application_id'::uuid
        AND affiliation.source_organization_id = :'affiliation_source_id'::uuid
        AND affiliation.target_organization_id = :'registered_organization_id'::uuid
        AND affiliation.affiliation_type = 'church_network_member'
        AND affiliation.visibility_scope = 'directory_only'
        AND affiliation.affiliation_status = 'active'
        AND affiliation.approved_by = '20000000-0000-4000-8000-000000000001'::uuid)
    AND (SELECT count(*) = 1
           FROM private.organization_affiliation_applications AS application
          WHERE application.id = :'affiliation_application_application_id'::uuid
            AND application.application_status = 'approved'
            AND application.reviewed_by = '20000000-0000-4000-8000-000000000001'::uuid),
    'Super Admin approval creates an active directory-only affiliation after fresh source and target Owner consent'
);

-- The relationship has no authority to re-parent the source church or rewrite
-- any core memberships, branch assignments, organisation billing or plans.
SELECT pg_temp.assert_true(
    NOT EXISTS (
        (SELECT * FROM public.church_organization_branches
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid)
         EXCEPT
         SELECT * FROM m2_affiliation_branch_snapshot)
        UNION ALL
        (SELECT * FROM m2_affiliation_branch_snapshot
         EXCEPT
         SELECT * FROM public.church_organization_branches
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid))
    )
    AND NOT EXISTS (
        (SELECT organization_id, bill_to_church_id, billing_contact_user_id, billing_currency
           FROM public.organization_billing_accounts
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid)
         EXCEPT
         SELECT * FROM m2_affiliation_billing_snapshot)
        UNION ALL
        (SELECT * FROM m2_affiliation_billing_snapshot
         EXCEPT
         SELECT organization_id, bill_to_church_id, billing_contact_user_id, billing_currency
           FROM public.organization_billing_accounts
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid))
    )
    AND NOT EXISTS (
        (SELECT id, primary_church_id, billing_currency, status
           FROM public.church_organizations
          WHERE id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid)
         EXCEPT
         SELECT * FROM m2_affiliation_org_snapshot)
        UNION ALL
        (SELECT * FROM m2_affiliation_org_snapshot
         EXCEPT
         SELECT id, primary_church_id, billing_currency, status
           FROM public.church_organizations
          WHERE id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid))
    )
    AND NOT EXISTS (
        (SELECT * FROM public.organization_memberships
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid)
         EXCEPT
         SELECT * FROM m2_affiliation_org_member_snapshot)
        UNION ALL
        (SELECT * FROM m2_affiliation_org_member_snapshot
         EXCEPT
         SELECT * FROM public.organization_memberships
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid))
    )
    AND NOT EXISTS (
        (SELECT * FROM public.branch_memberships
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid)
         EXCEPT
         SELECT * FROM m2_affiliation_branch_member_snapshot)
        UNION ALL
        (SELECT * FROM m2_affiliation_branch_member_snapshot
         EXCEPT
         SELECT * FROM public.branch_memberships
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid))
    )
    AND NOT EXISTS (
        (SELECT * FROM public.church_subscriptions
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid)
         EXCEPT
         SELECT * FROM m2_affiliation_subscription_snapshot)
        UNION ALL
        (SELECT * FROM m2_affiliation_subscription_snapshot
         EXCEPT
         SELECT * FROM public.church_subscriptions
          WHERE organization_id IN (:'affiliation_source_id'::uuid, :'registered_organization_id'::uuid))
    ),
    'directory-only affiliation preserves source and target branches, members, memberships, subscriptions and billing anchors'
);

SELECT pg_temp.assert_true(
    has_function_privilege('authenticated', 'public.create_my_organization_affiliation_application(uuid,uuid,text,text,boolean)', 'EXECUTE')
    AND has_function_privilege('authenticated', 'public.respond_my_organization_affiliation_application(uuid,text,text)', 'EXECUTE')
    AND has_function_privilege('authenticated', 'public.super_admin_review_organization_affiliation_application(uuid,text,text)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'public.create_my_organization_affiliation_application(uuid,uuid,text,text,boolean)', 'EXECUTE')
    AND NOT has_table_privilege('authenticated', 'private.organization_affiliation_applications', 'SELECT')
    AND NOT has_table_privilege('authenticated', 'private.organization_affiliations', 'SELECT'),
    'affiliation access is only through authenticated permission-checked RPCs; private tables are not directly exposed'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000098',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.list_my_organization_affiliation_applications(
           :'affiliation_source_id'::uuid
       ) AS application
      WHERE application.application_id = :'affiliation_application_application_id'::uuid
        AND application.viewer_side = 'source'
        AND application.application_status = 'approved'
        AND application.affiliation_status = 'active'
        AND application.visibility_scope = 'directory_only'),
    'source Owner can view the approved directory-only relationship'
);

SELECT pg_catalog.set_config(
    'request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000099',
    false
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.list_my_organization_affiliation_applications(
           :'registered_organization_id'::uuid
       ) AS application
      WHERE application.application_id = :'affiliation_application_application_id'::uuid
        AND application.viewer_side = 'target'
        AND application.affiliation_status = 'active'
        AND application.visibility_scope = 'directory_only'),
    'target Owner can view the approved directory-only relationship'
);

SELECT public.end_my_organization_affiliation(
    (SELECT affiliation.id
       FROM private.organization_affiliations AS affiliation
      WHERE affiliation.application_id = :'affiliation_application_application_id'::uuid),
    'The organisations are ending the directory-only affiliation after the acceptance exercise.'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM private.organization_affiliations AS affiliation
      WHERE affiliation.application_id = :'affiliation_application_application_id'::uuid
        AND affiliation.affiliation_status = 'ended'
        AND affiliation.ended_by = '20000000-0000-4000-8000-000000000099'::uuid
        AND affiliation.ended_at IS NOT NULL
        AND affiliation.end_reason IS NOT NULL),
    'an active Owner from either organisation can end the affiliation and retain its audited history'
);

SELECT pg_temp.assert_true(
    (SELECT count(*) = 1
       FROM public.church_organization_branches AS branch
      WHERE branch.church_id = '20000000-0000-4000-8000-000000000097'::uuid
        AND branch.organization_id = :'affiliation_source_id'::uuid
        AND branch.branch_status = 'approved')
    AND (SELECT count(*) = 1
           FROM public.organization_billing_accounts AS account
          WHERE account.organization_id = :'affiliation_source_id'::uuid
            AND account.bill_to_church_id = '20000000-0000-4000-8000-000000000097'::uuid),
    'ending the affiliation also leaves the independent church in its original organisation and billing account'
);

SELECT 'M2 organisation affiliation consent, platform review and directory-only preservation PostgreSQL 17 acceptance passed.' AS result;
