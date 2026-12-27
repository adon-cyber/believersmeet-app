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


-- A separate zero-activity fiscal year exercises the complete period-close
-- sequence without inventing balances or requiring a closing journal.
CREATE TEMP TABLE bm_fiscal_year_test_state (
    close_run_id uuid NOT NULL,
    final_period_id uuid NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT ON pg_temp.bm_fiscal_year_test_state TO authenticated;

DO $fiscal_year_fixture_safety$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.accounting_periods
         WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
           AND period_code LIKE 'RCNV2-FY24-%'
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_fiscal_year_close_runs
         WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
           AND fiscal_year_start=DATE '2024-01-01'
    ) THEN
        RAISE EXCEPTION 'Fiscal-year close fixture identifiers already exist; refusing to overwrite data';
    END IF;
END;
$fiscal_year_fixture_safety$;

-- The independent finalizer receives the Finance Administrator role, while
-- the existing preparer remains the user who owns the reconciliation fixture.
INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT
    '30000000-0000-4000-8000-000000000201'::uuid,
    '30000000-0000-4000-8000-000000000104'::uuid,
    r.id,
    '30000000-0000-4000-8000-000000000101'::uuid,
    'Disposable independent fiscal-year finalizer fixture'
FROM public.church_financial_roles r
WHERE r.role_code='finance_administrator'
  AND r.is_active IS TRUE
  AND NOT EXISTS (
      SELECT 1 FROM public.church_financial_user_roles existing
       WHERE existing.church_id='30000000-0000-4000-8000-000000000201'::uuid
         AND existing.user_id='30000000-0000-4000-8000-000000000104'::uuid
         AND existing.role_id=r.id
         AND existing.revoked_at IS NULL
  );

-- Deactivate the completed bank reconciliation account so the isolated year
-- has no active cash/bank account whose statement would need to cover 2024-12-31.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $deactivate_completed_reconciliation_account$
DECLARE
    v_account uuid;
BEGIN
    SELECT r.reconciliation_account_id INTO v_account
      FROM public.accounting_reconciliations r
      JOIN pg_temp.bm_reconciliation_v2_test_state st
        ON st.reconciliation_id=r.id;

    IF v_account IS NULL THEN
        RAISE EXCEPTION 'Completed reconciliation account fixture was not found';
    END IF;

    PERFORM public.accounting_update_reconciliation_account_v2(
        v_account,'Test Operating Bank','Disposable Test Bank','1234',FALSE,
        'Deactivate disposable account for fiscal-year close acceptance'
    );
END;
$deactivate_completed_reconciliation_account$;
RESET ROLE;

-- Build the 12 monthly periods for a completed historical fiscal year.
-- The supported close RPC will close the first 11; December remains open for
-- the controlled fiscal-year finalization transition.
INSERT INTO public.accounting_periods (
    id,church_id,period_code,period_name,period_type,start_date,end_date,status
)
SELECT
    ('40000000-0000-4000-8000-' || pg_catalog.lpad((1001+gs.month_offset)::text,12,'0'))::uuid,
    '30000000-0000-4000-8000-000000000201'::uuid,
    'RCNV2-FY24-' || pg_catalog.lpad((gs.month_offset+1)::text,2,'0'),
    'Reconciliation V2 FY2024 Month ' || pg_catalog.lpad((gs.month_offset+1)::text,2,'0'),
    'monthly',
    (DATE '2024-01-01' + pg_catalog.make_interval(months => gs.month_offset))::date,
    ((DATE '2024-01-01' + pg_catalog.make_interval(months => gs.month_offset))
        + INTERVAL '1 month' - INTERVAL '1 day')::date,
    'open'
FROM pg_catalog.generate_series(0,11) AS gs(month_offset);

CREATE TEMP TABLE bm_fiscal_year_test_periods (
    period_id uuid NOT NULL,
    month_offset integer NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT ON pg_temp.bm_fiscal_year_test_periods TO authenticated;
INSERT INTO pg_temp.bm_fiscal_year_test_periods(period_id,month_offset)
SELECT id, row_number() OVER (ORDER BY start_date)::integer-1
  FROM public.accounting_periods
 WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
   AND period_code LIKE 'RCNV2-FY24-%';

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $fiscal_year_close_acceptance$
DECLARE
    v_period record;
    v_final_period uuid;
    v_run uuid;
    v_denied boolean:=false;
BEGIN
    -- Close January through November through the public period-close RPC.
    FOR v_period IN
        SELECT period_id,month_offset
          FROM pg_temp.bm_fiscal_year_test_periods
         WHERE month_offset<11
         ORDER BY month_offset
    LOOP
        PERFORM public.accounting_close_period(
            v_period.period_id,
            'Disposable fiscal-year acceptance monthly close'
        );
    END LOOP;

    SELECT period_id INTO v_final_period
      FROM pg_temp.bm_fiscal_year_test_periods
     WHERE month_offset=11;

    v_run:=public.accounting_prepare_fiscal_year_close(
        '30000000-0000-4000-8000-000000000201'::uuid,
        DATE '2024-01-01',
        'Disposable zero-activity FY2024 close acceptance'
    );

    INSERT INTO pg_temp.bm_fiscal_year_test_state(close_run_id,final_period_id)
    VALUES(v_run,v_final_period);

    -- The final period belongs to the prepared close and cannot bypass it.
    BEGIN
        PERFORM public.accounting_close_period(
            v_final_period,
            'Attempt to bypass prepared fiscal-year close'
        );
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_denied:=true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'Prepared fiscal-year final period was closed outside the fiscal-year workflow';
    END IF;

    -- Preparation and finalization must be performed by different people.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_finalize_fiscal_year_close(
            v_run,'Attempt by the fiscal-year preparer'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_denied:=true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'Fiscal-year preparer unexpectedly finalized their own close';
    END IF;
END;
$fiscal_year_close_acceptance$;
RESET ROLE;

DO $fiscal_year_prepared_state_check$
DECLARE
    v_run uuid;
    v_final_period uuid;
    v_status text;
    v_journal_id uuid;
    v_period_status text;
BEGIN
    SELECT close_run_id,final_period_id
      INTO v_run,v_final_period
      FROM pg_temp.bm_fiscal_year_test_state;

    SELECT status,journal_id INTO v_status,v_journal_id
      FROM public.accounting_fiscal_year_close_runs
     WHERE id=v_run;

    SELECT status INTO v_period_status
      FROM public.accounting_periods
     WHERE id=v_final_period;

    IF v_status IS DISTINCT FROM 'prepared'
       OR v_journal_id IS NOT NULL
       OR v_period_status IS DISTINCT FROM 'open' THEN
        RAISE EXCEPTION 'Fiscal-year preparation did not preserve the expected prepared/no-journal/open-final-period state';
    END IF;

    IF (SELECT count(*) FROM public.accounting_periods
         WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
           AND period_code LIKE 'RCNV2-FY24-%' AND status='closed')<>11 THEN
        RAISE EXCEPTION 'Fiscal-year preparation did not retain the first 11 closed monthly periods';
    END IF;
END;
$fiscal_year_prepared_state_check$;

-- An independent Finance Administrator finalizes the prepared year. A
-- repeated finalization must not create a second close or duplicate audit.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $fiscal_year_independent_finalization$
DECLARE
    v_run uuid;
    v_denied boolean:=false;
BEGIN
    SELECT close_run_id INTO v_run FROM pg_temp.bm_fiscal_year_test_state;
    PERFORM public.accounting_finalize_fiscal_year_close(
        v_run,'Independent disposable fiscal-year finalization'
    );

    BEGIN
        PERFORM public.accounting_finalize_fiscal_year_close(
            v_run,'Duplicate disposable fiscal-year finalization'
        );
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_denied:=true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'A closed fiscal year was finalized a second time';
    END IF;
END;
$fiscal_year_independent_finalization$;
RESET ROLE;

DO $fiscal_year_final_state_check$
DECLARE
    v_run uuid;
    v_final_period uuid;
    v_run_status text;
    v_closed_by uuid;
    v_closed_at timestamptz;
    v_period_status text;
    v_period_closed_by uuid;
    v_run_audit_count integer;
    v_period_audit_count integer;
BEGIN
    SELECT close_run_id,final_period_id
      INTO v_run,v_final_period
      FROM pg_temp.bm_fiscal_year_test_state;

    SELECT status,closed_by,closed_at
      INTO v_run_status,v_closed_by,v_closed_at
      FROM public.accounting_fiscal_year_close_runs
     WHERE id=v_run;

    SELECT status,closed_by INTO v_period_status,v_period_closed_by
      FROM public.accounting_periods
     WHERE id=v_final_period;

    SELECT pg_catalog.count(*)::integer INTO v_run_audit_count
      FROM public.accounting_audit_log
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND entity_id=v_run AND action='fiscal_year_closed'
       AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid;

    SELECT pg_catalog.count(*)::integer INTO v_period_audit_count
      FROM public.accounting_audit_log
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND entity_id=v_final_period AND action='accounting_period_closed'
       AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid;

    IF v_run_status IS DISTINCT FROM 'closed'
       OR v_closed_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid
       OR v_closed_at IS NULL
       OR v_period_status IS DISTINCT FROM 'closed'
       OR v_period_closed_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Independent fiscal-year finalizer did not close both the run and final monthly period';
    END IF;

    IF v_run_audit_count<>1 OR v_period_audit_count<>1 THEN
        RAISE EXCEPTION 'Fiscal-year finalization did not create exactly one audit record per closed entity';
    END IF;
END;
$fiscal_year_final_state_check$;


-- FX safety acceptance: exchange rates retain independent approval, while
-- new FX valuation preparation remains blocked until the explicit feature gate
-- is enabled by a separately governed rollout.
CREATE TEMP TABLE bm_fx_rate_test_state (
    currency_code text NOT NULL,
    rate_id uuid
) ON COMMIT DROP;
GRANT SELECT, INSERT, UPDATE ON pg_temp.bm_fx_rate_test_state TO authenticated;

INSERT INTO pg_temp.bm_fx_rate_test_state(currency_code)
SELECT c.currency_code
  FROM public.accounting_currency_catalog c
 WHERE c.is_current IS TRUE
   AND c.is_platform_supported IS TRUE
   AND c.currency_code<>'UGX'
 ORDER BY CASE WHEN c.currency_code='USD' THEN 0 ELSE 1 END,c.currency_code
 LIMIT 1;

DO $fx_currency_fixture_preflight$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_temp.bm_fx_rate_test_state) THEN
        RAISE EXCEPTION 'FX runtime fixture requires at least one non-functional current supported currency';
    END IF;
END;
$fx_currency_fixture_preflight$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $fx_rate_maker_checker_acceptance$
DECLARE
    v_currency text;
    v_rate_id uuid;
    v_denied boolean:=false;
BEGIN
    SELECT currency_code INTO v_currency FROM pg_temp.bm_fx_rate_test_state;

    PERFORM public.accounting_enable_church_currency(
        '30000000-0000-4000-8000-000000000201'::uuid,
        v_currency,
        'Disposable FX rate approval fixture'
    );

    v_rate_id:=public.accounting_create_exchange_rate(
        '30000000-0000-4000-8000-000000000201'::uuid,
        v_currency,
        'UGX',
        DATE '2025-12-31',
        'closing',
        3700.000000000000,
        'runtime-test',
        'RCNV2-FX-RATE-001',
        'Disposable exchange-rate maker-checker acceptance'
    );

    BEGIN
        PERFORM public.accounting_approve_exchange_rate(v_rate_id);
    EXCEPTION WHEN insufficient_privilege THEN
        v_denied:=true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'Exchange-rate creator unexpectedly approved their own rate';
    END IF;

    UPDATE pg_temp.bm_fx_rate_test_state SET rate_id=v_rate_id;
END;
$fx_rate_maker_checker_acceptance$;
RESET ROLE;

DO $fx_rate_creator_denial_postcondition$
DECLARE
    v_rate_id uuid;
    v_status text;
    v_approved_by uuid;
BEGIN
    SELECT rate_id INTO v_rate_id FROM pg_temp.bm_fx_rate_test_state;
    SELECT status,approved_by INTO v_status,v_approved_by
      FROM public.accounting_exchange_rates
     WHERE id=v_rate_id;

    IF v_status IS DISTINCT FROM 'draft' OR v_approved_by IS NOT NULL THEN
        RAISE EXCEPTION 'Denied self-approval changed the FX exchange-rate state';
    END IF;
END;
$fx_rate_creator_denial_postcondition$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $fx_rate_independent_approval$
DECLARE
    v_rate_id uuid;
BEGIN
    SELECT rate_id INTO v_rate_id FROM pg_temp.bm_fx_rate_test_state;
    PERFORM public.accounting_approve_exchange_rate(v_rate_id);
END;
$fx_rate_independent_approval$;
RESET ROLE;

DO $fx_rate_approval_postcondition$
DECLARE
    v_rate_id uuid;
    v_status text;
    v_approved_by uuid;
    v_audit_count integer;
BEGIN
    SELECT rate_id INTO v_rate_id FROM pg_temp.bm_fx_rate_test_state;
    SELECT status,approved_by INTO v_status,v_approved_by
      FROM public.accounting_exchange_rates
     WHERE id=v_rate_id;

    SELECT pg_catalog.count(*)::integer INTO v_audit_count
      FROM public.accounting_audit_log
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND entity_id=v_rate_id AND action='exchange_rate_approved'
       AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid;

    IF v_status IS DISTINCT FROM 'approved'
       OR v_approved_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid
       OR v_audit_count<>1 THEN
        RAISE EXCEPTION 'Independent Financial Approver did not approve and audit the FX rate correctly';
    END IF;
END;
$fx_rate_approval_postcondition$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $fx_valuation_gate_denial$
DECLARE
    v_denied boolean:=false;
    v_error text;
BEGIN
    BEGIN
        PERFORM public.accounting_prepare_fx_valuation(
            '30000000-0000-4000-8000-000000000201'::uuid,
            '30000000-0000-4000-8000-000000000501'::uuid,
            'Disposable attempt while native multicurrency gate is disabled'
        );
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        GET STACKED DIAGNOSTICS v_error=MESSAGE_TEXT;
        v_denied:=true;
    END;

    IF NOT v_denied
       OR v_error IS DISTINCT FROM 'New FX valuation preparation is disabled until the church native multicurrency feature gate is enabled.' THEN
        RAISE EXCEPTION 'FX valuation preparation did not fail closed on the disabled native multicurrency gate: %',v_error;
    END IF;
END;
$fx_valuation_gate_denial$;
RESET ROLE;

DO $fx_valuation_gate_postcondition$
DECLARE
    v_count integer;
BEGIN
    IF (SELECT native_multicurrency_journals_enabled
          FROM public.accounting_settings
         WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid) IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'FX runtime test unexpectedly enabled the church native multicurrency feature gate';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_fx_valuation_runs
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND accounting_period_id='30000000-0000-4000-8000-000000000501'::uuid;

    IF v_count<>0 THEN
        RAISE EXCEPTION 'Disabled FX feature gate created a valuation run unexpectedly';
    END IF;
END;
$fx_valuation_gate_postcondition$;


-- Full FX valuation lifecycle: the church gate is enabled only inside this
-- disposable transaction. A native-currency receipt is posted at an approved
-- spot rate, then revalued at a separate approved closing rate.
CREATE TEMP TABLE bm_fx_valuation_lifecycle_state (
    currency_code text NOT NULL,
    spot_rate_id uuid,
    initial_journal_id uuid NOT NULL,
    valuation_run_id uuid,
    valuation_journal_id uuid
) ON COMMIT DROP;
GRANT SELECT, INSERT, UPDATE ON pg_temp.bm_fx_valuation_lifecycle_state TO authenticated;

INSERT INTO pg_temp.bm_fx_valuation_lifecycle_state (
    currency_code,initial_journal_id
)
SELECT currency_code,'30000000-0000-4000-8000-000000000611'::uuid
  FROM pg_temp.bm_fx_rate_test_state;

DO $fx_valuation_fixture_preflight$
DECLARE
    v_closing_rate uuid;
    v_closing_status text;
    v_currency text;
BEGIN
    SELECT currency_code,rate_id
      INTO v_currency,v_closing_rate
      FROM pg_temp.bm_fx_rate_test_state;

    SELECT status INTO v_closing_status
      FROM public.accounting_exchange_rates
     WHERE id=v_closing_rate
       AND church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND base_currency=v_currency
       AND quote_currency='UGX'
       AND effective_date=DATE '2025-12-31'
       AND rate_type='closing'
       AND rate_value=3700;

    IF v_closing_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Full FX valuation fixture requires its independently approved 2025-12-31 closing rate';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.accounting_funds
         WHERE id='30000000-0000-4000-8000-000000000301'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_accounts
         WHERE id BETWEEN '30000000-0000-4000-8000-000000000410'::uuid
                      AND '30000000-0000-4000-8000-000000000415'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_journals
         WHERE id='30000000-0000-4000-8000-000000000611'::uuid
    ) THEN
        RAISE EXCEPTION 'FX valuation fixture identifiers already exist; refusing to overwrite data';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_periods
         WHERE id='30000000-0000-4000-8000-000000000501'::uuid
           AND church_id='30000000-0000-4000-8000-000000000201'::uuid
           AND start_date=DATE '2025-01-01'
           AND end_date=DATE '2025-12-31'
           AND status='open'
    ) THEN
        RAISE EXCEPTION 'FX valuation fixture requires the existing open 2025 annual period';
    END IF;
END;
$fx_valuation_fixture_preflight$;

INSERT INTO public.accounting_funds (
    id,church_id,fund_code,fund_name,fund_type,is_default
) VALUES (
    '30000000-0000-4000-8000-000000000301',
    '30000000-0000-4000-8000-000000000201',
    'FX-TEST','Disposable FX Valuation Fund','unrestricted',FALSE
);

INSERT INTO public.accounting_accounts (
    id,church_id,account_code,account_name,account_type,normal_balance,
    currency_code,is_monetary_account,monetary_account_kind,
    allow_direct_posting,is_active
) VALUES
    ('30000000-0000-4000-8000-000000000410','30000000-0000-4000-8000-000000000201',
     'FX-TST-BANK','Disposable Foreign Currency Bank','asset','debit',
     'UGX',FALSE,NULL,TRUE,TRUE),
    ('30000000-0000-4000-8000-000000000411','30000000-0000-4000-8000-000000000201',
     'FX-TST-RG','Disposable Realized FX Gain','income','credit',
     'UGX',FALSE,NULL,TRUE,TRUE),
    ('30000000-0000-4000-8000-000000000412','30000000-0000-4000-8000-000000000201',
     'FX-TST-RL','Disposable Realized FX Loss','expense','debit',
     'UGX',FALSE,NULL,TRUE,TRUE),
    ('30000000-0000-4000-8000-000000000413','30000000-0000-4000-8000-000000000201',
     'FX-TST-UG','Disposable Unrealized FX Gain','income','credit',
     'UGX',FALSE,NULL,TRUE,TRUE),
    ('30000000-0000-4000-8000-000000000414','30000000-0000-4000-8000-000000000201',
     'FX-TST-UL','Disposable Unrealized FX Loss','expense','debit',
     'UGX',FALSE,NULL,TRUE,TRUE),
    ('30000000-0000-4000-8000-000000000415','30000000-0000-4000-8000-000000000201',
     'FX-TST-INC','Disposable FX Test Receipt Income','income','credit',
     'UGX',FALSE,NULL,TRUE,TRUE);

-- The test turns this feature gate on only for the disposable CI church inside
-- the outer transaction; ROLLBACK restores the original disabled state.
UPDATE public.accounting_settings
   SET native_multicurrency_journals_enabled=TRUE
 WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $fx_spot_rate_and_mapping_setup$
DECLARE
    v_currency text;
    v_rate_id uuid;
BEGIN
    SELECT currency_code INTO v_currency
      FROM pg_temp.bm_fx_valuation_lifecycle_state;

    PERFORM public.accounting_configure_monetary_account(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000410'::uuid,
        v_currency,
        'bank',
        'Configure disposable foreign currency bank for FX acceptance'
    );

    PERFORM public.accounting_upsert_fx_account_config(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000301'::uuid,
        '30000000-0000-4000-8000-000000000411'::uuid,
        '30000000-0000-4000-8000-000000000412'::uuid,
        '30000000-0000-4000-8000-000000000413'::uuid,
        '30000000-0000-4000-8000-000000000414'::uuid,
        'Disposable realized and unrealized FX mapping acceptance'
    );

    v_rate_id:=public.accounting_create_exchange_rate(
        '30000000-0000-4000-8000-000000000201'::uuid,
        v_currency,
        'UGX',
        DATE '2025-12-31',
        'spot',
        3600.000000000000,
        'runtime-test',
        'RCNV2-FX-SPOT-001',
        'Disposable 2025-12-31 spot rate for native currency position'
    );

    UPDATE pg_temp.bm_fx_valuation_lifecycle_state
       SET spot_rate_id=v_rate_id;
END;
$fx_spot_rate_and_mapping_setup$;
RESET ROLE;

-- The spot-rate creator cannot approve it. A distinct Financial Approver does.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $fx_spot_rate_independent_approval$
DECLARE
    v_rate_id uuid;
BEGIN
    SELECT spot_rate_id INTO v_rate_id
      FROM pg_temp.bm_fx_valuation_lifecycle_state;
    PERFORM public.accounting_approve_exchange_rate(v_rate_id);
END;
$fx_spot_rate_independent_approval$;
RESET ROLE;

-- Create the manual journal header as disposable fixture data; line construction,
-- submission, approval and posting all go through the secured application RPCs.
INSERT INTO public.accounting_journals (
    id,church_id,journal_number,period_id,journal_date,description,
    functional_currency,status,total_debits,total_credits,approval_required,created_by
) VALUES (
    '30000000-0000-4000-8000-000000000611',
    '30000000-0000-4000-8000-000000000201',
    'FX-RT-2025-001',
    '30000000-0000-4000-8000-000000000501',
    DATE '2025-12-31',
    'Disposable native foreign currency receipt before period-end valuation',
    'UGX','draft',0,0,FALSE,
    '30000000-0000-4000-8000-000000000101'
);

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $fx_native_receipt_journal_workflow$
DECLARE
    v_journal uuid;
    v_lines jsonb;
BEGIN
    SELECT initial_journal_id INTO v_journal
      FROM pg_temp.bm_fx_valuation_lifecycle_state;

    v_lines:=pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object(
            'account_id','30000000-0000-4000-8000-000000000410',
            'fund_id','30000000-0000-4000-8000-000000000301',
            'description','USD bank receipt at approved spot rate',
            'debit_amount',0,
            'credit_amount',0,
            'account_debit_amount',10,
            'account_credit_amount',0,
            'transaction_reference','RCNV2-FX-NATIVE-RECEIPT-001'
        ),
        pg_catalog.jsonb_build_object(
            'account_id','30000000-0000-4000-8000-000000000415',
            'fund_id','30000000-0000-4000-8000-000000000301',
            'description','Disposable native currency receipt source',
            'debit_amount',0,
            'credit_amount',36000
        )
    );

    PERFORM public.accounting_update_draft_journal(
        v_journal,
        '30000000-0000-4000-8000-000000000501'::uuid,
        DATE '2025-12-31',
        'Disposable 10-unit native currency receipt',
        v_lines
    );
    PERFORM public.accounting_submit_journal(v_journal);

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_journals
         WHERE id=v_journal AND status='submitted' AND approval_required IS TRUE
           AND total_debits=36000 AND total_credits=36000
    ) THEN
        RAISE EXCEPTION 'Native-currency receipt journal did not submit with its server-calculated functional amount and approval requirement';
    END IF;
END;
$fx_native_receipt_journal_workflow$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $fx_native_receipt_journal_approval$
DECLARE
    v_journal uuid;
BEGIN
    SELECT initial_journal_id INTO v_journal
      FROM pg_temp.bm_fx_valuation_lifecycle_state;
    PERFORM public.accounting_approve_journal(v_journal);
END;
$fx_native_receipt_journal_approval$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $fx_native_receipt_journal_posting$
DECLARE
    v_journal uuid;
BEGIN
    SELECT initial_journal_id INTO v_journal
      FROM pg_temp.bm_fx_valuation_lifecycle_state;
    PERFORM public.accounting_post_journal(v_journal);
END;
$fx_native_receipt_journal_posting$;
RESET ROLE;

DO $fx_native_position_postcondition$
DECLARE
    v_currency text;
    v_native numeric(20,4);
    v_carrying numeric(20,4);
    v_status text;
    v_spot_rate uuid;
BEGIN
    SELECT currency_code,spot_rate_id
      INTO v_currency,v_spot_rate
      FROM pg_temp.bm_fx_valuation_lifecycle_state;

    SELECT native_balance,functional_carrying_amount
      INTO v_native,v_carrying
      FROM public.accounting_fx_account_fund_positions
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND ledger_account_id='30000000-0000-4000-8000-000000000410'::uuid
       AND fund_id='30000000-0000-4000-8000-000000000301'::uuid
       AND currency_code=v_currency;

    SELECT status INTO v_status
      FROM public.accounting_exchange_rates
     WHERE id=v_spot_rate;

    IF v_native IS DISTINCT FROM 10::numeric
       OR v_carrying IS DISTINCT FROM 36000::numeric
       OR v_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Posted native receipt did not establish the expected 10-unit position at the approved spot carrying value';
    END IF;
END;
$fx_native_position_postcondition$;

-- Prepare, calculate and submit as the original preparer. The preparer is also
-- assigned the approver role, so the database maker-checker rule is tested
-- against accumulated multi-role membership.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $fx_valuation_prepare_calculate_submit$
DECLARE
    v_run uuid;
    v_item_count integer;
    v_denied boolean:=FALSE;
    v_error text;
BEGIN
    v_run:=public.accounting_prepare_fx_valuation(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000501'::uuid,
        'Disposable 2025 period-end foreign currency revaluation'
    );
    v_item_count:=public.accounting_calculate_fx_valuation(v_run);

    IF v_item_count<>1 THEN
        RAISE EXCEPTION 'Expected exactly one foreign monetary FX valuation item, found %',v_item_count;
    END IF;

    PERFORM public.accounting_submit_fx_valuation(v_run);

    BEGIN
        PERFORM public.accounting_approve_fx_valuation(v_run);
    EXCEPTION WHEN insufficient_privilege THEN
        v_denied:=TRUE;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'FX valuation preparer unexpectedly approved their own submitted run';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_fx_valuation_runs
         WHERE id=v_run AND status='submitted' AND prepared_by=auth.uid()
           AND approved_by IS NULL
    ) THEN
        RAISE EXCEPTION 'Denied FX valuation self-approval changed the submitted run state';
    END IF;

    UPDATE pg_temp.bm_fx_valuation_lifecycle_state
       SET valuation_run_id=v_run;
END;
$fx_valuation_prepare_calculate_submit$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $fx_valuation_independent_approval$
DECLARE
    v_run uuid;
BEGIN
    SELECT valuation_run_id INTO v_run
      FROM pg_temp.bm_fx_valuation_lifecycle_state
     WHERE valuation_run_id IS NOT NULL;
    PERFORM public.accounting_approve_fx_valuation(v_run);
END;
$fx_valuation_independent_approval$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $fx_valuation_generate_and_post$
DECLARE
    v_run uuid;
    v_journal uuid;
BEGIN
    SELECT valuation_run_id INTO v_run
      FROM pg_temp.bm_fx_valuation_lifecycle_state
     WHERE valuation_run_id IS NOT NULL;

    v_journal:=public.accounting_create_fx_valuation_journal(v_run);
    UPDATE pg_temp.bm_fx_valuation_lifecycle_state
       SET valuation_journal_id=v_journal
     WHERE valuation_run_id=v_run;

    PERFORM public.accounting_post_journal(v_journal);
END;
$fx_valuation_generate_and_post$;
RESET ROLE;

DO $fx_valuation_full_lifecycle_postcondition$
DECLARE
    v_currency text;
    v_run uuid;
    v_journal uuid;
    v_run_status text;
    v_journal_status text;
    v_prepared_by uuid;
    v_submitted_by uuid;
    v_approved_by uuid;
    v_native numeric(20,4);
    v_carrying numeric(20,4);
    v_adjustment numeric(20,4);
    v_target numeric(20,4);
    v_valuation_audit_count integer;
    v_posted_audit_count integer;
BEGIN
    SELECT currency_code,valuation_run_id,valuation_journal_id
      INTO v_currency,v_run,v_journal
      FROM pg_temp.bm_fx_valuation_lifecycle_state
     WHERE valuation_run_id IS NOT NULL;

    SELECT status,prepared_by,submitted_by,approved_by
      INTO v_run_status,v_prepared_by,v_submitted_by,v_approved_by
      FROM public.accounting_fx_valuation_runs
     WHERE id=v_run;

    SELECT status INTO v_journal_status
      FROM public.accounting_journals
     WHERE id=v_journal AND fx_valuation_run_id=v_run;

    SELECT native_balance,functional_carrying_amount
      INTO v_native,v_carrying
      FROM public.accounting_fx_account_fund_positions
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND ledger_account_id='30000000-0000-4000-8000-000000000410'::uuid
       AND fund_id='30000000-0000-4000-8000-000000000301'::uuid
       AND currency_code=v_currency;

    SELECT adjustment_amount,target_functional_amount
      INTO v_adjustment,v_target
      FROM public.accounting_fx_valuation_items
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND valuation_run_id=v_run;

    SELECT pg_catalog.count(*)::integer INTO v_valuation_audit_count
      FROM public.accounting_audit_log
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND entity_id=v_run AND action='fx_valuation_posted'
       AND actor_user_id='30000000-0000-4000-8000-000000000101'::uuid;

    SELECT pg_catalog.count(*)::integer INTO v_posted_audit_count
      FROM public.accounting_audit_log
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND entity_id=v_journal AND action='journal_posted'
       AND actor_user_id='30000000-0000-4000-8000-000000000101'::uuid;

    IF v_run_status IS DISTINCT FROM 'posted'
       OR v_prepared_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000101'::uuid
       OR v_submitted_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000101'::uuid
       OR v_approved_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid
       OR v_journal_status IS DISTINCT FROM 'posted'
       OR v_native IS DISTINCT FROM 10::numeric
       OR v_carrying IS DISTINCT FROM 37000::numeric
       OR v_target IS DISTINCT FROM 37000::numeric
       OR v_adjustment IS DISTINCT FROM 1000::numeric THEN
        RAISE EXCEPTION 'FX valuation did not complete independent approval, journal posting and the expected 1,000 UGX carrying-value adjustment';
    END IF;

    IF v_valuation_audit_count<>1 OR v_posted_audit_count<>1 THEN
        RAISE EXCEPTION 'FX valuation/journal posting did not create exactly one audit record for each completed transition';
    END IF;
END;
$fx_valuation_full_lifecycle_postcondition$;


-- Complete event-ticket deferred-revenue and delivery-recognition lifecycle.
-- The test creates a valid paid-event/order/verified-payment identity, captures
-- the payment through the service-role processor, and posts both journals
-- through the ordinary independent Finance approval/posting RPCs.
CREATE TEMP TABLE bm_event_ticket_accounting_state (
    event_id uuid NOT NULL,
    order_id uuid NOT NULL,
    transaction_id uuid NOT NULL,
    current_period_id uuid,
    receipt_event_id uuid,
    receipt_journal_id uuid,
    revenue_event_id uuid,
    revenue_journal_id uuid,
    delivery_confirmation_id uuid
) ON COMMIT DROP;
GRANT SELECT, INSERT, UPDATE ON pg_temp.bm_event_ticket_accounting_state TO authenticated, service_role;

DO $event_ticket_fixture_preflight$
DECLARE
    v_timezone text;
    v_local_date date;
    v_period_count integer;
    v_period_id uuid;
BEGIN
    IF EXISTS (SELECT 1 FROM public.events WHERE id='30000000-0000-4000-8000-000000000801'::uuid)
       OR EXISTS (SELECT 1 FROM public.event_ticket_orders WHERE id='30000000-0000-4000-8000-000000000802'::uuid)
       OR EXISTS (SELECT 1 FROM public.transactions WHERE id='30000000-0000-4000-8000-000000000803'::uuid)
       OR EXISTS (SELECT 1 FROM public.accounting_accounts WHERE id BETWEEN
            '30000000-0000-4000-8000-000000000416'::uuid AND
            '30000000-0000-4000-8000-000000000418'::uuid)
       OR EXISTS (SELECT 1 FROM public.accounting_event_ticket_mappings
                  WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid) THEN
        RAISE EXCEPTION 'Event-ticket accounting fixture identifiers or mapping already exist; refusing to overwrite data';
    END IF;

    SELECT timezone_name INTO v_timezone
      FROM public.accounting_settings
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND setup_completed_at IS NOT NULL;

    IF NOT FOUND OR v_timezone IS NULL THEN
        RAISE EXCEPTION 'Event-ticket acceptance requires completed church Accounting settings and timezone';
    END IF;

    v_local_date:=pg_catalog.timezone(v_timezone,pg_catalog.clock_timestamp())::date;

    SELECT pg_catalog.count(*)::integer
      INTO v_period_count
      FROM public.accounting_periods
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND status='open'
       AND start_date<=v_local_date
       AND end_date>=v_local_date;

    IF v_period_count=1 THEN
        SELECT id INTO v_period_id
          FROM public.accounting_periods
         WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
           AND status='open'
           AND start_date<=v_local_date
           AND end_date>=v_local_date
         LIMIT 1;
    END IF;

    IF v_period_count>1 THEN
        RAISE EXCEPTION 'Event-ticket delivery date is covered by more than one open Accounting period';
    ELSIF v_period_count=0 THEN
        IF EXISTS (SELECT 1 FROM public.accounting_periods
                    WHERE id='30000000-0000-4000-8000-000000000504'::uuid) THEN
            RAISE EXCEPTION 'Disposable event-ticket delivery period identifier already exists';
        END IF;

        INSERT INTO public.accounting_periods (
            id,church_id,period_code,period_name,period_type,start_date,end_date,status
        ) VALUES (
            '30000000-0000-4000-8000-000000000504'::uuid,
            '30000000-0000-4000-8000-000000000201'::uuid,
            'EVT-DELIVERY-'||pg_catalog.to_char(v_local_date,'YYYYMMDD'),
            'Disposable Event Ticket Delivery Recognition Period',
            'monthly',
            pg_catalog.date_trunc('month',v_local_date::timestamp)::date,
            (pg_catalog.date_trunc('month',v_local_date::timestamp)+INTERVAL '1 month'-INTERVAL '1 day')::date,
            'open'
        );
        v_period_id:='30000000-0000-4000-8000-000000000504'::uuid;
    END IF;

    INSERT INTO pg_temp.bm_event_ticket_accounting_state (
        event_id,order_id,transaction_id,current_period_id
    ) VALUES (
        '30000000-0000-4000-8000-000000000801'::uuid,
        '30000000-0000-4000-8000-000000000802'::uuid,
        '30000000-0000-4000-8000-000000000803'::uuid,
        v_period_id
    );
END;
$event_ticket_fixture_preflight$;

INSERT INTO public.accounting_accounts (
    id,church_id,account_code,account_name,account_type,normal_balance,
    currency_code,is_monetary_account,monetary_account_kind,
    allow_direct_posting,is_active
) VALUES
    ('30000000-0000-4000-8000-000000000416','30000000-0000-4000-8000-000000000201',
     'ETKT-CLR','Disposable Event Ticket Clearing','asset','debit',
     'UGX',FALSE,NULL,TRUE,TRUE),
    ('30000000-0000-4000-8000-000000000417','30000000-0000-4000-8000-000000000201',
     'ETKT-DEF','Disposable Deferred Ticket Revenue','liability','credit',
     'UGX',FALSE,NULL,TRUE,TRUE),
    ('30000000-0000-4000-8000-000000000418','30000000-0000-4000-8000-000000000201',
     'ETKT-INC','Disposable Recognized Ticket Income','income','credit',
     'UGX',FALSE,NULL,TRUE,TRUE);

-- Configure the immutable clearing/deferred/income snapshot through the actual
-- Accounting RPC. The 10,000 UGX ticket exceeds the fixture's 1,000 UGX
-- approval threshold, so both accounting journals require independent review.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $event_ticket_mapping_setup$
DECLARE
    v_result jsonb;
BEGIN
    v_result:=public.accounting_set_event_ticket_mapping(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000416'::uuid,
        '30000000-0000-4000-8000-000000000417'::uuid,
        '30000000-0000-4000-8000-000000000418'::uuid,
        '30000000-0000-4000-8000-000000000301'::uuid,
        NULL
    );

    IF v_result->>'action' IS DISTINCT FROM 'created'
       OR (v_result->>'mapping_version')::integer IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'Event-ticket deferred-revenue mapping was not created as version 1: %',v_result;
    END IF;
END;
$event_ticket_mapping_setup$;
RESET ROLE;

-- The test event is dated with the payment so the receipt journal lands in the
-- already-open 2025 test period. Delivery confirmation happens on the current
-- local date and uses the dedicated current open period created above if needed.
INSERT INTO public.events (
    id,title,description,event_date,location,church_id,created_by,
    category,host_church_id,coupon_color,user_id,pricing_type,ticket_price,currency_code,capacity
) VALUES (
    '30000000-0000-4000-8000-000000000801'::uuid,
    'Disposable Event Ticket Accounting Acceptance',
    'Rollback-only paid event used to verify deferred-revenue and recognition journals.',
    TIMESTAMPTZ '2025-12-31 15:00:00+00',
    'Disposable CI venue',
    '30000000-0000-4000-8000-000000000201'::uuid,
    '30000000-0000-4000-8000-000000000106'::uuid,
    'Conference',
    '30000000-0000-4000-8000-000000000201'::uuid,
    '#2563eb',
    '30000000-0000-4000-8000-000000000106'::uuid,
    'paid',
    10000,
    'UGX',
    NULL
);

INSERT INTO public.transactions (
    id,user_id,merchant_reference,amount,currency,payment_type,payment_method,status,
    payer_name,payer_email,description,church_id,pesapal_completed_at
) VALUES (
    '30000000-0000-4000-8000-000000000803'::uuid,
    '30000000-0000-4000-8000-000000000102'::uuid,
    'BM-TICKET-30000000-0000-4000-8000-000000000803',
    10000,'UGX','event_ticket','pesapal','COMPLETED',
    'Disposable Event Ticket Buyer','event-ticket-buyer@example.invalid',
    'Rollback-only verified Pesapal event ticket payment',
    '30000000-0000-4000-8000-000000000201'::uuid,
    TIMESTAMPTZ '2025-12-31 10:00:00+00'
);

INSERT INTO public.event_ticket_orders (
    id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,
    amount,currency_code,currency_minor_unit_exponent,payment_status,ticket_status,
    payment_completed_at,ticket_issued_at
) VALUES (
    '30000000-0000-4000-8000-000000000802'::uuid,
    '30000000-0000-4000-8000-000000000201'::uuid,
    '30000000-0000-4000-8000-000000000801'::uuid,
    '30000000-0000-4000-8000-000000000102'::uuid,
    'BM-TICKET-30000000-0000-4000-8000-000000000803',
    '30000000-0000-4000-8000-000000000803'::uuid,
    10000,'UGX',0,'COMPLETED','ISSUED',
    TIMESTAMPTZ '2025-12-31 10:00:00+00',
    pg_catalog.clock_timestamp()
);

-- Only the trusted service-role processor can capture Pesapal ticket payment
-- accounting. A second invocation must reuse the same source/snapshot/journal.
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $event_ticket_payment_capture$
DECLARE
    v_transaction uuid;
    v_result jsonb;
    v_replay jsonb;
    v_event uuid;
    v_journal uuid;
BEGIN
    SELECT transaction_id INTO v_transaction
      FROM pg_temp.bm_event_ticket_accounting_state;

    v_result:=public.accounting_process_event_ticket_transaction(v_transaction);
    IF v_result->>'status' IS DISTINCT FROM 'journal_created'
       OR v_result->>'accounting_treatment' IS DISTINCT FROM 'deferred_ticket_revenue' THEN
        RAISE EXCEPTION 'Verified event-ticket payment did not create its deferred-revenue journal: %',v_result;
    END IF;

    v_event:=(v_result->>'event_id')::uuid;
    v_journal:=(v_result->>'journal_id')::uuid;

    IF v_event IS NULL OR v_journal IS NULL THEN
        RAISE EXCEPTION 'Deferred event-ticket capture did not return both source event and receipt journal identifiers';
    END IF;

    UPDATE pg_temp.bm_event_ticket_accounting_state
       SET receipt_event_id=v_event,receipt_journal_id=v_journal;

    v_replay:=public.accounting_process_event_ticket_transaction(v_transaction);
    IF v_replay->>'idempotent_replay' IS DISTINCT FROM 'true'
       OR v_replay->>'event_id' IS DISTINCT FROM v_event::text
       OR v_replay->>'journal_id' IS DISTINCT FROM v_journal::text THEN
        RAISE EXCEPTION 'Repeated event-ticket payment capture did not reuse its immutable source event and receipt journal: %',v_replay;
    END IF;
END;
$event_ticket_payment_capture$;
RESET ROLE;

-- A normal member and a Finance-only user cannot confirm an event they do not
-- manage. The platform Super Admin fixture is used for the authorized event
-- management lane so this test does not alter any real church profile role.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
DO $event_ticket_delivery_scope_denial$
DECLARE
    v_denied boolean:=FALSE;
BEGIN
    BEGIN
        PERFORM public.accounting_confirm_event_ticket_delivery(
            '30000000-0000-4000-8000-000000000801'::uuid,
            'Unauthorized attempt to confirm paid ticket delivery'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_denied:=TRUE;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'Ordinary event-ticket buyer unexpectedly confirmed delivery for the event';
    END IF;
END;
$event_ticket_delivery_scope_denial$;
RESET ROLE;

-- Confirming delivery before the deferred receipt journal is posted records
-- the immutable delivery decision but must not release ticket revenue early.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
DO $event_ticket_delivery_waits_for_receipt$
DECLARE
    v_event uuid;
    v_result jsonb;
    v_confirmation uuid;
    v_waiting integer;
BEGIN
    SELECT event_id INTO v_event FROM pg_temp.bm_event_ticket_accounting_state;
    v_result:=public.accounting_confirm_event_ticket_delivery(
        v_event,'Disposable event ticket delivery confirmed after all tickets were issued'
    );

    v_confirmation:=(v_result->>'confirmation_id')::uuid;
    v_waiting:=COALESCE((v_result->>'waiting_for_receipt_posting_or_capture')::integer,0);

    IF v_result->>'idempotent_confirmation' IS DISTINCT FROM 'false'
       OR COALESCE((v_result->>'recognition_journals_created')::integer,0)<>0
       OR v_waiting<>1
       OR COALESCE((v_result->>'requires_review')::integer,0)<>0 THEN
        RAISE EXCEPTION 'Delivery confirmation did not wait safely for the receipt journal to post: %',v_result;
    END IF;

    UPDATE pg_temp.bm_event_ticket_accounting_state
       SET delivery_confirmation_id=v_confirmation;
END;
$event_ticket_delivery_waits_for_receipt$;
RESET ROLE;

DO $event_ticket_no_early_revenue$
DECLARE
    v_event uuid;
    v_count integer;
    v_status text;
BEGIN
    SELECT event_id INTO v_event FROM pg_temp.bm_event_ticket_accounting_state;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_source_events
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND source_transaction_id='30000000-0000-4000-8000-000000000803'::uuid
       AND event_type='ticket_revenue_recognized';

    SELECT status INTO v_status
      FROM public.accounting_journals
     WHERE source_event_id IN (
         SELECT id FROM public.accounting_source_events
          WHERE source_transaction_id='30000000-0000-4000-8000-000000000803'::uuid
            AND event_type='ticket_revenue_recognized'
     );

    IF v_count<>0 OR v_status IS NOT NULL THEN
        RAISE EXCEPTION 'Ticket revenue was recognized before the deferred receipt journal posted';
    END IF;
END;
$event_ticket_no_early_revenue$;

-- Independent Financial Approver approves the receipt; Finance Administrator
-- posts it. The receipt-posted trigger should then create the recognition journal
-- because the event delivery confirmation is already recorded.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $event_ticket_receipt_independent_approval$
DECLARE
    v_journal uuid;
BEGIN
    SELECT receipt_journal_id INTO v_journal
      FROM pg_temp.bm_event_ticket_accounting_state;
    PERFORM public.accounting_approve_journal(v_journal);
END;
$event_ticket_receipt_independent_approval$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $event_ticket_receipt_posting$
DECLARE
    v_journal uuid;
BEGIN
    SELECT receipt_journal_id INTO v_journal
      FROM pg_temp.bm_event_ticket_accounting_state;
    PERFORM public.accounting_post_journal(v_journal);
END;
$event_ticket_receipt_posting$;
RESET ROLE;

DO $event_ticket_recognition_created$
DECLARE
    v_transaction uuid;
    v_receipt_event uuid;
    v_receipt_journal uuid;
    v_revenue_event uuid;
    v_revenue_journal uuid;
    v_receipt_status text;
    v_revenue_status text;
    v_approval_required boolean;
BEGIN
    SELECT transaction_id,receipt_event_id,receipt_journal_id
      INTO v_transaction,v_receipt_event,v_receipt_journal
      FROM pg_temp.bm_event_ticket_accounting_state;

    SELECT status INTO v_receipt_status
      FROM public.accounting_source_events WHERE id=v_receipt_event;

    SELECT id,status INTO v_revenue_event,v_revenue_status
      FROM public.accounting_source_events
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND source_transaction_id=v_transaction
       AND event_type='ticket_revenue_recognized';

    SELECT j.id,j.approval_required INTO v_revenue_journal,v_approval_required
      FROM public.accounting_journals j
     WHERE j.church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND j.source_type='event_ticket_revenue'
       AND j.source_event_id=v_revenue_event;

    IF v_receipt_status IS DISTINCT FROM 'journal_posted'
       OR v_revenue_status IS DISTINCT FROM 'journal_created'
       OR v_revenue_journal IS NULL
       OR v_approval_required IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Posting the deferred receipt did not create a separately submitted, approval-required ticket-revenue journal';
    END IF;

    UPDATE pg_temp.bm_event_ticket_accounting_state
       SET revenue_event_id=(
           SELECT id FROM public.accounting_source_events
            WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
              AND source_transaction_id=v_transaction
              AND event_type='ticket_revenue_recognized'
       ),
           revenue_journal_id=v_revenue_journal;
END;
$event_ticket_recognition_created$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $event_ticket_revenue_independent_approval$
DECLARE
    v_journal uuid;
BEGIN
    SELECT revenue_journal_id INTO v_journal
      FROM pg_temp.bm_event_ticket_accounting_state;
    PERFORM public.accounting_approve_journal(v_journal);
END;
$event_ticket_revenue_independent_approval$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $event_ticket_revenue_posting$
DECLARE
    v_journal uuid;
BEGIN
    SELECT revenue_journal_id INTO v_journal
      FROM pg_temp.bm_event_ticket_accounting_state;
    PERFORM public.accounting_post_journal(v_journal);
END;
$event_ticket_revenue_posting$;
RESET ROLE;

-- Repeating the delivery confirmation is idempotent: the original decision
-- remains authoritative and no duplicate ticket-revenue source event/journal is
-- created after the first recognition journal has posted.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
DO $event_ticket_delivery_idempotency$
DECLARE
    v_event uuid;
    v_result jsonb;
BEGIN
    SELECT event_id INTO v_event FROM pg_temp.bm_event_ticket_accounting_state;
    v_result:=public.accounting_confirm_event_ticket_delivery(
        v_event,'Repeated delivery confirmation must retain the first decision'
    );

    IF v_result->>'idempotent_confirmation' IS DISTINCT FROM 'true'
       OR COALESCE((v_result->>'recognition_journals_created')::integer,0)<>0 THEN
        RAISE EXCEPTION 'Repeated delivery confirmation was not idempotent: %',v_result;
    END IF;
END;
$event_ticket_delivery_idempotency$;
RESET ROLE;

DO $event_ticket_accounting_final_postconditions$
DECLARE
    v_transaction uuid;
    v_order uuid;
    v_event uuid;
    v_receipt_event uuid;
    v_receipt_journal uuid;
    v_revenue_event uuid;
    v_revenue_journal uuid;
    v_order_payment_status text;
    v_order_ticket_status text;
    v_receipt_source_status text;
    v_revenue_source_status text;
    v_receipt_journal_status text;
    v_revenue_journal_status text;
    v_snapshot_count integer;
    v_confirmation_count integer;
    v_receipt_event_count integer;
    v_revenue_event_count integer;
    v_ticket_journal_count integer;
    v_clearing_debit numeric(20,4);
    v_deferred_receipt_credit numeric(20,4);
    v_deferred_revenue_debit numeric(20,4);
    v_ticket_income_credit numeric(20,4);
    v_confirmation_actor uuid;
    v_mapping_version integer;
BEGIN
    SELECT transaction_id,order_id,event_id,receipt_event_id,receipt_journal_id,
           revenue_event_id,revenue_journal_id
      INTO v_transaction,v_order,v_event,v_receipt_event,v_receipt_journal,
           v_revenue_event,v_revenue_journal
      FROM pg_temp.bm_event_ticket_accounting_state;

    SELECT payment_status,ticket_status INTO v_order_payment_status,v_order_ticket_status
      FROM public.event_ticket_orders WHERE id=v_order;

    SELECT status INTO v_receipt_source_status FROM public.accounting_source_events WHERE id=v_receipt_event;
    SELECT status INTO v_revenue_source_status FROM public.accounting_source_events WHERE id=v_revenue_event;
    SELECT status INTO v_receipt_journal_status FROM public.accounting_journals WHERE id=v_receipt_journal;
    SELECT status INTO v_revenue_journal_status FROM public.accounting_journals WHERE id=v_revenue_journal;

    SELECT pg_catalog.count(*)::integer INTO v_snapshot_count
      FROM public.accounting_event_ticket_accounting_snapshots
     WHERE transaction_id=v_transaction
       AND church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND order_id=v_order
       AND source_amount=10000 AND source_currency='UGX'
       AND functional_currency='UGX' AND exchange_rate=1
       AND functional_amount=10000
       AND mapping_version=1;

    SELECT pg_catalog.count(*)::integer INTO v_confirmation_count
      FROM public.event_ticket_delivery_confirmations
     WHERE event_id=v_event
       AND church_id='30000000-0000-4000-8000-000000000201'::uuid;

    SELECT confirmed_by INTO v_confirmation_actor
      FROM public.event_ticket_delivery_confirmations
     WHERE event_id=v_event;

    SELECT pg_catalog.count(*)::integer INTO v_receipt_event_count
      FROM public.accounting_source_events
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND source_transaction_id=v_transaction
       AND event_type='ticket_payment_completed';

    SELECT pg_catalog.count(*)::integer INTO v_revenue_event_count
      FROM public.accounting_source_events
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND source_transaction_id=v_transaction
       AND event_type='ticket_revenue_recognized';

    SELECT pg_catalog.count(*)::integer INTO v_ticket_journal_count
      FROM public.accounting_journals
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND source_event_id IN (v_receipt_event,v_revenue_event)
       AND source_type IN ('event_ticket_payment','event_ticket_revenue');

    SELECT COALESCE(pg_catalog.sum(debit_amount),0)::numeric(20,4) INTO v_clearing_debit
      FROM public.accounting_journal_lines
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND journal_id=v_receipt_journal
       AND account_id='30000000-0000-4000-8000-000000000416'::uuid;

    SELECT COALESCE(pg_catalog.sum(credit_amount),0)::numeric(20,4) INTO v_deferred_receipt_credit
      FROM public.accounting_journal_lines
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND journal_id=v_receipt_journal
       AND account_id='30000000-0000-4000-8000-000000000417'::uuid;

    SELECT COALESCE(pg_catalog.sum(debit_amount),0)::numeric(20,4) INTO v_deferred_revenue_debit
      FROM public.accounting_journal_lines
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND journal_id=v_revenue_journal
       AND account_id='30000000-0000-4000-8000-000000000417'::uuid;

    SELECT COALESCE(pg_catalog.sum(credit_amount),0)::numeric(20,4) INTO v_ticket_income_credit
      FROM public.accounting_journal_lines
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND journal_id=v_revenue_journal
       AND account_id='30000000-0000-4000-8000-000000000418'::uuid;

    SELECT mapping_version INTO v_mapping_version
      FROM public.accounting_event_ticket_accounting_snapshots
     WHERE transaction_id=v_transaction;

    IF v_order_payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order_ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_receipt_source_status IS DISTINCT FROM 'journal_posted'
       OR v_revenue_source_status IS DISTINCT FROM 'journal_posted'
       OR v_receipt_journal_status IS DISTINCT FROM 'posted'
       OR v_revenue_journal_status IS DISTINCT FROM 'posted'
       OR v_snapshot_count<>1
       OR v_mapping_version<>1
       OR v_confirmation_count<>1
       OR v_confirmation_actor IS DISTINCT FROM '30000000-0000-4000-8000-000000000106'::uuid
       OR v_receipt_event_count<>1
       OR v_revenue_event_count<>1
       OR v_ticket_journal_count<>2
       OR v_clearing_debit IS DISTINCT FROM 10000::numeric
       OR v_deferred_receipt_credit IS DISTINCT FROM 10000::numeric
       OR v_deferred_revenue_debit IS DISTINCT FROM 10000::numeric
       OR v_ticket_income_credit IS DISTINCT FROM 10000::numeric THEN
        RAISE EXCEPTION 'Event-ticket deferred receipt, delivery recognition, ledger posting, snapshot or idempotency postconditions failed';
    END IF;
END;
$event_ticket_accounting_final_postconditions$;

ROLLBACK;
