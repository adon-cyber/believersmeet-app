-- Native-currency Reconciliation V2 runtime acceptance.
-- Run only after the canonical V4 baseline and all later repository migrations
-- have been replayed in a disposable local Supabase/PostgreSQL 17 database.
-- All synthetic Auth/profile/church/Accounting rows are rolled back at the end.

\set ON_ERROR_STOP on

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

DO $fixture_safety$
BEGIN
    IF CURRENT_USER <> 'postgres' THEN
        RAISE EXCEPTION 'Reconciliation V2 behavior test must run as postgres in a disposable database';
    END IF;

    IF EXISTS (
        SELECT 1 FROM auth.users
        WHERE id BETWEEN '30000000-0000-4000-8000-000000000101'::uuid
                     AND '30000000-0000-4000-8000-000000000106'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.churches
        WHERE id IN (
            '30000000-0000-4000-8000-000000000201'::uuid,
            '30000000-0000-4000-8000-000000000202'::uuid
        ) OR join_code IN ('RCNV2CHURCHA','RCNV2CHURCHB')
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_accounts
        WHERE id = '30000000-0000-4000-8000-000000000401'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_periods
        WHERE id = '30000000-0000-4000-8000-000000000501'::uuid
    ) THEN
        RAISE EXCEPTION 'Reconciliation V2 fixture identifiers already exist; refusing to overwrite data';
    END IF;
END;
$fixture_safety$;

-- The real Auth trigger creates the ordinary active member profiles.
INSERT INTO auth.users (
    instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
    raw_app_meta_data,raw_user_meta_data
) VALUES
    (NULL,'30000000-0000-4000-8000-000000000101','authenticated','authenticated',
     'recon-v2-preparer@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Reconciliation V2 Preparer"}'::jsonb),
    (NULL,'30000000-0000-4000-8000-000000000102','authenticated','authenticated',
     'recon-v2-viewer@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Reconciliation V2 Viewer"}'::jsonb),
    (NULL,'30000000-0000-4000-8000-000000000103','authenticated','authenticated',
     'recon-v2-cross-church-approver@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Reconciliation V2 Other Church Approver"}'::jsonb),
    (NULL,'30000000-0000-4000-8000-000000000104','authenticated','authenticated',
     'recon-v2-independent-approver@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Reconciliation V2 Independent Approver"}'::jsonb),
    (NULL,'30000000-0000-4000-8000-000000000105','authenticated','authenticated',
     'recon-v2-blocked-admin@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Reconciliation V2 Blocked Finance Admin"}'::jsonb),
    (NULL,'30000000-0000-4000-8000-000000000106','authenticated','authenticated',
     'recon-v2-fixture-platform-admin@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Reconciliation V2 Fixture Platform Admin"}'::jsonb);

DO $auth_profile_check$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM auth.users u
        LEFT JOIN public.profiles p ON p.id=u.id
        WHERE u.id BETWEEN '30000000-0000-4000-8000-000000000101'::uuid
                        AND '30000000-0000-4000-8000-000000000106'::uuid
          AND (p.id IS NULL OR p.role IS DISTINCT FROM 'member'
               OR p.status IS DISTINCT FROM 'active' OR p.is_blocked IS DISTINCT FROM false)
    ) THEN
        RAISE EXCEPTION 'Auth user creation did not create the expected active member profiles';
    END IF;
END;
$auth_profile_check$;

INSERT INTO public.churches (
    id,name,join_code,country_code,billing_currency,status,location,address,applicant_user_id
) VALUES
    ('30000000-0000-4000-8000-000000000201','Disposable Reconciliation Church A',
     'RCNV2CHURCHA','UG','UGX','approved','Test City','Test Address',NULL),
    ('30000000-0000-4000-8000-000000000202','Disposable Reconciliation Church B',
     'RCNV2CHURCHB','UG','UGX','approved','Test City','Test Address',NULL);

-- Link the fixture members through the actual guarded church-join RPC.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('RCNV2CHURCHA');

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('RCNV2CHURCHA');

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000103',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('RCNV2CHURCHB');

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('RCNV2CHURCHA');

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000105',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000105","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('RCNV2CHURCHA');
RESET ROLE;

-- A finance preparer is deliberately also assigned Financial Approver.
-- The same-person approval test therefore exercises the database maker-checker
-- rule even when one user accumulates multiple distinct roles.
INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT
    '30000000-0000-4000-8000-000000000201'::uuid,
    '30000000-0000-4000-8000-000000000101'::uuid,
    r.id,
    '30000000-0000-4000-8000-000000000101'::uuid,
    'Disposable Reconciliation V2 multi-role preparer fixture'
FROM public.church_financial_roles r
WHERE r.role_code IN ('finance_administrator','financial_approver')
  AND r.is_active IS TRUE;

INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT '30000000-0000-4000-8000-000000000201'::uuid,
       '30000000-0000-4000-8000-000000000102'::uuid,r.id,
       '30000000-0000-4000-8000-000000000101'::uuid,
       'Disposable read-only Reconciliation V2 viewer fixture'
FROM public.church_financial_roles r
WHERE r.role_code='financial_viewer' AND r.is_active IS TRUE;

INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT
    fixture.church_id,fixture.user_id,r.id,
    '30000000-0000-4000-8000-000000000101'::uuid,
    'Disposable independent or cross-church Reconciliation V2 approver fixture'
FROM (VALUES
    ('30000000-0000-4000-8000-000000000201'::uuid,'30000000-0000-4000-8000-000000000104'::uuid),
    ('30000000-0000-4000-8000-000000000202'::uuid,'30000000-0000-4000-8000-000000000103'::uuid)
) fixture(church_id,user_id)
CROSS JOIN public.church_financial_roles r
WHERE r.role_code='financial_approver' AND r.is_active IS TRUE;

INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT
    '30000000-0000-4000-8000-000000000201'::uuid,
    '30000000-0000-4000-8000-000000000105'::uuid,
    r.id,
    '30000000-0000-4000-8000-000000000101'::uuid,
    'Disposable blocked Finance Administrator fixture'
FROM public.church_financial_roles r
WHERE r.role_code='finance_administrator' AND r.is_active IS TRUE;

-- Create a temporary allowlisted platform administrator using the same
-- transaction-scoped one-use role authorization required by the V4 profile guard.
INSERT INTO private.platform_admins (user_id)
VALUES ('30000000-0000-4000-8000-000000000106'::uuid);

INSERT INTO private.profile_role_authorizations (
    backend_pid,transaction_id,actor_id,target_profile_id,new_role
) VALUES (
    pg_catalog.pg_backend_pid(),
    pg_catalog.txid_current(),
    '30000000-0000-4000-8000-000000000106'::uuid,
    '30000000-0000-4000-8000-000000000106'::uuid,
    'super_admin'
);

-- The fixture runs as database owner (CURRENT_USER=postgres) so RLS does
-- not affect fixture construction. auth.uid() is still set to the synthetic
-- allowlisted actor, and the real BEFORE UPDATE guard must authorize both writes.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
UPDATE public.profiles
   SET role='super_admin'
 WHERE id='30000000-0000-4000-8000-000000000106'::uuid;

UPDATE public.profiles
   SET role='church_admin'
 WHERE id='30000000-0000-4000-8000-000000000101'::uuid;

-- Use the newly allowlisted profile to set the blocked Finance fixture state.
UPDATE public.profiles
   SET is_blocked=true
 WHERE id='30000000-0000-4000-8000-000000000105'::uuid;

-- Clear the synthetic actor before the subsequent assertions and RPC cases.
SELECT pg_catalog.set_config('request.jwt.claim.sub','',true);
SELECT pg_catalog.set_config('request.jwt.claims','',true);


-- Exercise the restored feed/document subscription guards through their
-- authenticated entry points. The fixture creates only disposable trial
-- entitlement data, and the outer transaction rolls every row back.
INSERT INTO public.church_subscriptions (
    church_id,status,trial_starts_at,trial_ends_at,currency
) VALUES (
    '30000000-0000-4000-8000-000000000201'::uuid,
    'trial',
    pg_catalog.clock_timestamp() - INTERVAL '1 day',
    pg_catalog.clock_timestamp() + INTERVAL '30 days',
    'UGX'
);

SET LOCAL ROLE authenticated;
DO $subscription_access_helper_runtime$
DECLARE
    v_feed_access boolean;
    v_document_management boolean;
BEGIN
    -- Church Admin on a currently entitled, approved church.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
    SELECT public.can_access_feed_church('30000000-0000-4000-8000-000000000201')
      INTO v_feed_access;
    SELECT public.can_manage_important_documents('30000000-0000-4000-8000-000000000201'::uuid)
      INTO v_document_management;
    IF v_feed_access IS NOT TRUE OR v_document_management IS NOT TRUE THEN
        RAISE EXCEPTION 'Entitled active Church Admin must pass feed and important-document authorization (feed %, documents %).',
            v_feed_access,v_document_management;
    END IF;

    -- Ordinary active member retains feed access but cannot manage documents.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000102',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
    SELECT public.can_access_feed_church('30000000-0000-4000-8000-000000000201')
      INTO v_feed_access;
    SELECT public.can_manage_important_documents('30000000-0000-4000-8000-000000000201'::uuid)
      INTO v_document_management;
    IF v_feed_access IS NOT TRUE OR v_document_management IS NOT FALSE THEN
        RAISE EXCEPTION 'Entitled active member must pass feed access but fail document management (feed %, documents %).',
            v_feed_access,v_document_management;
    END IF;

    -- An approved church without a subscription row has no feed entitlement.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000103',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
    SELECT public.can_access_feed_church('30000000-0000-4000-8000-000000000202')
      INTO v_feed_access;
    SELECT public.can_manage_important_documents('30000000-0000-4000-8000-000000000202'::uuid)
      INTO v_document_management;
    IF v_feed_access IS NOT FALSE OR v_document_management IS NOT FALSE THEN
        RAISE EXCEPTION 'Church without a subscription entitlement must fail feed and document authorization (feed %, documents %).',
            v_feed_access,v_document_management;
    END IF;
END;
$subscription_access_helper_runtime$;
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub','',true);
SELECT pg_catalog.set_config('request.jwt.claims','',true);

DO $permission_fixture_check$
DECLARE
    v_assignments integer;
BEGIN
    SELECT pg_catalog.count(*)::integer INTO v_assignments
    FROM public.church_financial_user_roles ur
    JOIN public.church_financial_roles r ON r.id=ur.role_id
    WHERE ur.church_id='30000000-0000-4000-8000-000000000201'::uuid
      AND ur.user_id='30000000-0000-4000-8000-000000000101'::uuid
      AND ur.revoked_at IS NULL
      AND r.role_code IN ('finance_administrator','financial_approver')
      AND r.is_active IS TRUE;
    IF v_assignments<>2 THEN
        RAISE EXCEPTION 'Expected the preparer fixture to hold both Finance Administrator and Financial Approver roles';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
        WHERE r.role_code='finance_administrator'
          AND rp.permission_key='accounting.reconciliation.manage'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
        WHERE r.role_code='financial_approver'
          AND rp.permission_key='accounting.reconciliation.approve'
    ) THEN
        RAISE EXCEPTION 'Required reconciliation manage/approve role permissions are missing';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions rp ON rp.role_id=r.id
        WHERE r.role_code IN ('financial_viewer','financial_approver')
          AND rp.permission_key='accounting.reconciliation.manage'
    ) THEN
        RAISE EXCEPTION 'Financial Viewer or Financial Approver unexpectedly received reconciliation-manage permission';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.profiles
        WHERE id='30000000-0000-4000-8000-000000000105'::uuid
          AND is_blocked IS TRUE
    ) THEN
        RAISE EXCEPTION 'Blocked Finance Administrator fixture was not blocked';
    END IF;
END;
$permission_fixture_check$;

-- The accounts/currency/period fixtures are built by postgres, not through
-- browser table writes. The actual reconciliation lifecycle below runs as
-- authenticated synthetic users through the production RPC entry points.
INSERT INTO public.accounting_settings (
    church_id,functional_currency,setup_completed_at,journal_approval_threshold
) VALUES (
    '30000000-0000-4000-8000-000000000201','UGX',pg_catalog.now(),1000
);

DO $currency_catalog_preflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_currency_catalog
        WHERE currency_code='UGX' AND is_current IS TRUE AND is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'UGX must exist as a current platform-supported Accounting currency for this fixture';
    END IF;
END;
$currency_catalog_preflight$;

INSERT INTO public.accounting_church_currencies (
    church_id,currency_code,is_enabled,enabled_by
) VALUES (
    '30000000-0000-4000-8000-000000000201','UGX',true,
    '30000000-0000-4000-8000-000000000101'
)
ON CONFLICT (church_id,currency_code) DO UPDATE
SET is_enabled=TRUE,
    enabled_by=EXCLUDED.enabled_by,
    enabled_at=pg_catalog.clock_timestamp(),
    disabled_by=NULL,
    disabled_at=NULL,
    disabled_reason=NULL;

INSERT INTO public.accounting_accounts (
    id,church_id,account_code,account_name,account_type,normal_balance,
    currency_code,is_monetary_account,monetary_account_kind,
    allow_direct_posting,is_active
) VALUES (
    '30000000-0000-4000-8000-000000000401',
    '30000000-0000-4000-8000-000000000201',
    '112100','Reconciliation V2 Test Bank','asset','debit',
    'UGX',true,'bank',true,true
);

INSERT INTO public.accounting_periods (
    id,church_id,period_code,period_name,period_type,start_date,end_date,status
) VALUES (
    '30000000-0000-4000-8000-000000000501',
    '30000000-0000-4000-8000-000000000201',
    'RCNV2-2025','Reconciliation V2 Test Period','annual',
    DATE '2025-01-01',DATE '2025-12-31','open'
);

-- Share generated fixture identifiers across role changes without exposing
-- accounting rows through RLS. The temp table is disposable with this transaction.
CREATE TEMP TABLE bm_reconciliation_v2_test_state (
    reconciliation_id uuid NOT NULL,
    statement_id uuid NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT ON pg_temp.bm_reconciliation_v2_test_state TO authenticated;

-- Confirm that viewer, approver-only, cross-church approver and blocked finance
-- users cannot perform a management operation before the real workflow starts.
SET LOCAL ROLE authenticated;
DO $denied_management_tests$
DECLARE
    v_denied boolean;
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000102',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_reconciliation_account_v2(
            '30000000-0000-4000-8000-000000000201'::uuid,
            '30000000-0000-4000-8000-000000000401'::uuid,
            'bank','Denied viewer account','Test Bank','1234','UGX'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Financial Viewer unexpectedly created a reconciliation account'; END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_reconciliation_account_v2(
            '30000000-0000-4000-8000-000000000201'::uuid,
            '30000000-0000-4000-8000-000000000401'::uuid,
            'bank','Denied approver account','Test Bank','1234','UGX'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Financial Approver unexpectedly received reconciliation-manage capability'; END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000105',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000105","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_reconciliation_account_v2(
            '30000000-0000-4000-8000-000000000201'::uuid,
            '30000000-0000-4000-8000-000000000401'::uuid,
            'bank','Denied blocked account','Test Bank','1234','UGX'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Blocked Finance Administrator unexpectedly managed reconciliation'; END IF;
END;
$denied_management_tests$;

-- Finance preparer creates, imports, prepares and submits a zero-activity bank
-- statement. Empty statement lines make the bank-to-ledger difference exactly 0.
DO $reconciliation_lifecycle$
DECLARE
    v_account_id uuid;
    v_statement_id uuid;
    v_reconciliation_id uuid;
    v_denied boolean;
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

    v_account_id:=public.accounting_create_reconciliation_account_v2(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000401'::uuid,
        'bank','Test Operating Bank','Disposable Test Bank','1234','UGX'
    );

    v_statement_id:=public.accounting_import_reconciliation_statement_v2(
        '30000000-0000-4000-8000-000000000201'::uuid,
        v_account_id,'bank_statement','RCNV2-STATEMENT-001',
        DATE '2025-01-01',DATE '2025-01-31',0,0,'UGX',
        'reconciliation-v2-empty-statement.csv',NULL,NULL,'[]'::jsonb
    );

    v_reconciliation_id:=public.accounting_create_reconciliation_v2(
        v_statement_id,'30000000-0000-4000-8000-000000000501'::uuid,
        'Disposable zero-activity bank reconciliation maker-checker fixture'
    );
    PERFORM public.accounting_submit_reconciliation_v2(v_reconciliation_id);

    INSERT INTO pg_temp.bm_reconciliation_v2_test_state(reconciliation_id,statement_id)
    VALUES(v_reconciliation_id,v_statement_id);

    -- Same user has both Finance Administrator and Financial Approver roles.
    -- The original preparer/submitter must still be blocked from approval.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_approve_reconciliation_v2(v_reconciliation_id);
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Multi-role preparer/submitter unexpectedly approved their own reconciliation';
    END IF;

    -- An approver from another church is not authorized for this church's item.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000103',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_approve_reconciliation_v2(v_reconciliation_id);
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Cross-church Financial Approver unexpectedly approved another church reconciliation';
    END IF;

END;
$reconciliation_lifecycle$;

RESET ROLE;

-- Check the denied cross-church approval as the disposable database owner.
DO $cross_church_denial_postcondition$
DECLARE
    v_reconciliation uuid;
    v_status text;
    v_prepared uuid;
    v_submitted uuid;
    v_approved uuid;
BEGIN
    SELECT reconciliation_id INTO v_reconciliation
    FROM pg_temp.bm_reconciliation_v2_test_state;

    SELECT status,prepared_by,submitted_by,approved_by
      INTO v_status,v_prepared,v_submitted,v_approved
      FROM public.accounting_reconciliations
     WHERE id=v_reconciliation;

    IF v_status IS DISTINCT FROM 'submitted'
       OR v_prepared IS DISTINCT FROM '30000000-0000-4000-8000-000000000101'::uuid
       OR v_submitted IS DISTINCT FROM '30000000-0000-4000-8000-000000000101'::uuid
       OR v_approved IS NOT NULL THEN
        RAISE EXCEPTION 'Denied self/cross-church approvals changed the submitted reconciliation state';
    END IF;
END;
$cross_church_denial_postcondition$;

-- The independent Financial Approver exercises the real approval RPC under
-- the authenticated role; verification is deferred until RLS is reset.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);

DO $independent_approval$
DECLARE
    v_reconciliation uuid;
    v_denied boolean:=false;
BEGIN
    SELECT reconciliation_id INTO v_reconciliation
    FROM pg_temp.bm_reconciliation_v2_test_state;

    PERFORM public.accounting_approve_reconciliation_v2(v_reconciliation);

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_approve_reconciliation_v2(v_reconciliation);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'An already approved reconciliation was approved a second time';
    END IF;
END;
$independent_approval$;

RESET ROLE;

DO $final_fixture_integrity$
DECLARE
    v_reconciliation uuid;
    v_statement uuid;
    v_approved_by uuid;
    v_status text;
    v_audit_count integer;
BEGIN
    SELECT reconciliation_id,statement_id
      INTO v_reconciliation,v_statement
      FROM pg_temp.bm_reconciliation_v2_test_state;

    SELECT status,approved_by
      INTO v_status,v_approved_by
      FROM public.accounting_reconciliations
     WHERE id=v_reconciliation;

    IF v_status IS DISTINCT FROM 'approved'
       OR v_approved_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Independent Financial Approver did not approve the reconciliation correctly';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_reconciliation_statements
        WHERE id=v_statement AND status='reconciled'
    ) THEN
        RAISE EXCEPTION 'Statement did not transition to reconciled after independent approval';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_audit_count
    FROM public.accounting_audit_log
    WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
      AND entity_id=v_reconciliation
      AND action='reconciliation_approved'
      AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid;
    IF v_audit_count<>1 THEN
        RAISE EXCEPTION 'Expected exactly one independent reconciliation approval audit record, got %',v_audit_count;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.accounting_reconciliations
        WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
          AND status NOT IN ('approved')
    ) THEN
        RAISE EXCEPTION 'Unexpected reconciliation fixture state after successful workflow';
    END IF;
END;
$final_fixture_integrity$;


-- Exercise the separate completion transition after independent approval.
-- The preparer must remain barred, while the independent approver may complete.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $preparer_completion_denial$
DECLARE
    v_reconciliation uuid;
    v_denied boolean:=false;
BEGIN
    SELECT reconciliation_id INTO v_reconciliation
      FROM pg_temp.bm_reconciliation_v2_test_state;

    BEGIN
        PERFORM public.accounting_complete_reconciliation_v2(v_reconciliation);
    EXCEPTION WHEN insufficient_privilege THEN
        v_denied:=true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'The reconciliation preparer unexpectedly completed their own approved reconciliation';
    END IF;
END;
$preparer_completion_denial$;
RESET ROLE;

DO $preparer_completion_state_check$
DECLARE
    v_reconciliation uuid;
    v_status text;
    v_completed_by uuid;
BEGIN
    SELECT reconciliation_id INTO v_reconciliation
      FROM pg_temp.bm_reconciliation_v2_test_state;
    SELECT status,completed_by INTO v_status,v_completed_by
      FROM public.accounting_reconciliations
     WHERE id=v_reconciliation;

    IF v_status IS DISTINCT FROM 'approved' OR v_completed_by IS NOT NULL THEN
        RAISE EXCEPTION 'Denied preparer completion changed the approved reconciliation state';
    END IF;
END;
$preparer_completion_state_check$;

-- The same independent Financial Approver who approved may complete; completion
-- remains a distinct, audited state transition rather than part of approval.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $reconciliation_completion_acceptance$
DECLARE
    v_reconciliation uuid;
    v_denied boolean:=false;
BEGIN
    SELECT reconciliation_id INTO v_reconciliation
      FROM pg_temp.bm_reconciliation_v2_test_state;

    PERFORM public.accounting_complete_reconciliation_v2(v_reconciliation);

    BEGIN
        PERFORM public.accounting_complete_reconciliation_v2(v_reconciliation);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_denied:=true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'A completed reconciliation was completed a second time';
    END IF;
END;
$reconciliation_completion_acceptance$;
RESET ROLE;

DO $reconciliation_completion_postcondition$
DECLARE
    v_reconciliation uuid;
    v_statement uuid;
    v_status text;
    v_completed_by uuid;
    v_completed_at timestamptz;
    v_statement_status text;
    v_audit_count integer;
BEGIN
    SELECT reconciliation_id,statement_id
      INTO v_reconciliation,v_statement
      FROM pg_temp.bm_reconciliation_v2_test_state;

    SELECT status,completed_by,completed_at
      INTO v_status,v_completed_by,v_completed_at
      FROM public.accounting_reconciliations
     WHERE id=v_reconciliation;

    SELECT status INTO v_statement_status
      FROM public.accounting_reconciliation_statements
     WHERE id=v_statement;

    SELECT pg_catalog.count(*)::integer INTO v_audit_count
      FROM public.accounting_audit_log
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND entity_id=v_reconciliation
       AND action='reconciliation_completed'
       AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid;

    IF v_status IS DISTINCT FROM 'completed'
       OR v_completed_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid
       OR v_completed_at IS NULL
       OR v_statement_status IS DISTINCT FROM 'reconciled' THEN
        RAISE EXCEPTION 'Independent approver did not complete and lock the reconciliation correctly';
    END IF;

    IF v_audit_count<>1 THEN
        RAISE EXCEPTION 'Expected exactly one reconciliation completion audit record, got %',v_audit_count;
    END IF;
END;
$reconciliation_completion_postcondition$;

ROLLBACK;
