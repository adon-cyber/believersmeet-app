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
                     AND '30000000-0000-4000-8000-000000000108'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.churches
        WHERE id IN (
            '30000000-0000-4000-8000-000000000201'::uuid,
            '30000000-0000-4000-8000-000000000202'::uuid
        ) OR join_code IN ('RCNV2CHURCHA','RCNV2CHURCHB')
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_accounts
        WHERE id IN (
            '30000000-0000-4000-8000-000000000401'::uuid,
            '30000000-0000-4000-8000-000000000402'::uuid,
            '30000000-0000-4000-8000-000000000403'::uuid,
            '30000000-0000-4000-8000-000000000404'::uuid,
            '30000000-0000-4000-8000-000000000405'::uuid,
            '30000000-0000-4000-8000-000000000406'::uuid,
            '30000000-0000-4000-8000-000000000407'::uuid,
            '30000000-0000-4000-8000-000000000408'::uuid
        )
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_funds
        WHERE id IN (
            '30000000-0000-4000-8000-000000000601'::uuid,
            '30000000-0000-4000-8000-000000000602'::uuid
        )
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_departments
        WHERE id = '30000000-0000-4000-8000-000000000702'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_exchange_rates
        WHERE id = '30000000-0000-4000-8000-000000000703'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_settings
        WHERE church_id = '30000000-0000-4000-8000-000000000202'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_periods
        WHERE id = '30000000-0000-4000-8000-000000000501'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_periods
        WHERE church_id = '30000000-0000-4000-8000-000000000201'::uuid
          AND period_code LIKE 'RCNV2-FY2025-%'
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_fiscal_year_close_runs
        WHERE church_id = '30000000-0000-4000-8000-000000000201'::uuid
          AND fiscal_year_start = DATE '2025-01-01'
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_fund_net_asset_mappings
        WHERE church_id = '30000000-0000-4000-8000-000000000201'::uuid
          AND fund_id = '30000000-0000-4000-8000-000000000601'::uuid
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
     'recon-v2-budget-manager@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Reconciliation V2 Budget Manager"}'::jsonb),
    (NULL,'30000000-0000-4000-8000-000000000107','authenticated','authenticated',
     'recon-v2-accountant@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Reconciliation V2 Accountant"}'::jsonb),
    (NULL,'30000000-0000-4000-8000-000000000108','authenticated','authenticated',
     'recon-v2-expense-viewer@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Expense Requests Financial Viewer"}'::jsonb);

DO $auth_profile_check$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM auth.users u
        LEFT JOIN public.profiles p ON p.id=u.id
        WHERE u.id BETWEEN '30000000-0000-4000-8000-000000000101'::uuid
                        AND '30000000-0000-4000-8000-000000000108'::uuid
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
 
-- Expense-request creation and review are gated by each synthetic church's
-- current subscription entitlement, independently of its role permissions.
INSERT INTO public.church_subscriptions (
    church_id,status,trial_starts_at,trial_ends_at,currency
) VALUES
    ('30000000-0000-4000-8000-000000000201'::uuid,'trial',
     pg_catalog.clock_timestamp() - INTERVAL '1 day',
     pg_catalog.clock_timestamp() + INTERVAL '30 days','UGX'),
    ('30000000-0000-4000-8000-000000000202'::uuid,'trial',
     pg_catalog.clock_timestamp() - INTERVAL '1 day',
     pg_catalog.clock_timestamp() + INTERVAL '30 days','UGX');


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

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('RCNV2CHURCHA');

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000107',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000107","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('RCNV2CHURCHA');

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000108',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000108","role":"authenticated"}',true);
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

-- Keep an unambiguous, single-role viewer for Expense Requests acceptance.
-- User 102 is later granted Finance Administrator for the fiscal-year close
-- test, so it must not be reused to assert the viewer's effective permissions.
INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT '30000000-0000-4000-8000-000000000201'::uuid,
       '30000000-0000-4000-8000-000000000108'::uuid,r.id,
       '30000000-0000-4000-8000-000000000101'::uuid,
       'Dedicated single-role Financial Viewer for Expense Requests acceptance'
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

-- Use the same transaction-scoped one-use platform-admin authorization
-- required by the V4 profile protection trigger. This synthetic actor is the
-- disposable Budget Manager fixture (106); the Finance-role assignment remains
-- available for the later permission checks after this guarded profile update.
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

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
UPDATE public.profiles
   SET role='super_admin'
 WHERE id='30000000-0000-4000-8000-000000000106'::uuid;

UPDATE public.profiles
   SET role='church_admin'
 WHERE id='30000000-0000-4000-8000-000000000101'::uuid;

UPDATE public.profiles
   SET is_blocked=true
 WHERE id='30000000-0000-4000-8000-000000000105'::uuid;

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

-- Church B receives its own disposable Accounting context solely so the
-- expense workflow can prove that references from another tenant are rejected.
INSERT INTO public.accounting_settings (
    church_id,functional_currency,setup_completed_at,journal_approval_threshold
) VALUES (
    '30000000-0000-4000-8000-000000000202','UGX',pg_catalog.now(),1000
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

INSERT INTO public.accounting_church_currencies (
    church_id,currency_code,is_enabled,enabled_by
) VALUES (
    '30000000-0000-4000-8000-000000000201','USD',true,
    '30000000-0000-4000-8000-000000000101'
)
ON CONFLICT (church_id,currency_code) DO UPDATE
SET is_enabled=TRUE,
    enabled_by=EXCLUDED.enabled_by,
    enabled_at=pg_catalog.clock_timestamp(),
    disabled_by=NULL,
    disabled_at=NULL,
    disabled_reason=NULL;

INSERT INTO public.accounting_church_currencies (
    church_id,currency_code,is_enabled,enabled_by
) VALUES (
    '30000000-0000-4000-8000-000000000202','UGX',true,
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
), (
    '30000000-0000-4000-8000-000000000402',
    '30000000-0000-4000-8000-000000000201',
    '111100','Reconciliation V2 Test Cash','asset','debit',
    'UGX',true,'cash',true,true
), (
    '30000000-0000-4000-8000-000000000403',
    '30000000-0000-4000-8000-000000000201',
    '113100','Reconciliation V2 Test Mobile Money','asset','debit',
    'UGX',true,'mobile_money',true,true
), (
    '30000000-0000-4000-8000-000000000404',
    '30000000-0000-4000-8000-000000000201',
    '410100','Reconciliation V2 Test Income Offset','income','credit',
    'UGX',false,NULL,true,true
), (
    '30000000-0000-4000-8000-000000000405',
    '30000000-0000-4000-8000-000000000201',
    '510100','Reconciliation V2 Test Expense Offset','expense','debit',
    'UGX',false,NULL,true,true
);

INSERT INTO public.accounting_funds (
    id,church_id,fund_code,fund_name,fund_type,is_default,is_active
) VALUES (
    '30000000-0000-4000-8000-000000000601',
    '30000000-0000-4000-8000-000000000201',
    'RCNV2-OPS','Reconciliation V2 Operating Fund','unrestricted',true,true
), (
    '30000000-0000-4000-8000-000000000602',
    '30000000-0000-4000-8000-000000000202',
    'RCNV2-OTHER','Other Church Operating Fund','unrestricted',true,true
);

INSERT INTO public.accounting_departments (
    id,church_id,department_code,department_name,is_active
) VALUES (
    '30000000-0000-4000-8000-000000000702',
    '30000000-0000-4000-8000-000000000202',
    'OTHER-OPS','Other Church Operations',true
);

INSERT INTO public.accounting_periods (
    id,church_id,period_code,period_name,period_type,start_date,end_date,status
) VALUES (
    '30000000-0000-4000-8000-000000000501',
    '30000000-0000-4000-8000-000000000201',
    'RCNV2-2025-01','Reconciliation V2 Test Period','monthly',
    DATE '2025-01-01',DATE '2025-01-31','open'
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

-- Finance preparer creates posted native-currency ledger movements, imports
-- a bank statement, then exercises partial/split matching through the real RPCs.
DO $reconciliation_lifecycle$
DECLARE
    v_account_id uuid;
    v_cash_account_id uuid;
    v_mobile_account_id uuid;
    v_statement_id uuid;
    v_reconciliation_id uuid;
    v_denied boolean;
    v_saved_ledger uuid;
    v_saved_kind text;
    v_saved_name text;
    v_saved_institution text;
    v_saved_last4 text;
    v_saved_currency text;
    v_saved_active boolean;
    v_test_lines jsonb;
    v_test_cash_details jsonb;
    v_journal_1 uuid; v_journal_2 uuid; v_journal_3 uuid; v_journal_4 uuid;
    v_journal_line_1 uuid; v_journal_line_2 uuid; v_journal_line_3 uuid; v_journal_line_4 uuid;
    v_statement_line_1 uuid; v_statement_line_2 uuid; v_statement_line_3 uuid; v_statement_line_4 uuid;
    v_match_id_1 uuid; v_match_id_2 uuid;
    v_remaining numeric(20,4); v_match_count integer;
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

    v_account_id:=public.accounting_create_reconciliation_account_v2(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000401'::uuid,
        'bank','Test Operating Bank','Disposable Test Bank','1234','UGX'
    );
    v_cash_account_id:=public.accounting_create_reconciliation_account_v2(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000402'::uuid,
        'cash','Test Cash Float',NULL,NULL,'UGX'
    );
    v_mobile_account_id:=public.accounting_create_reconciliation_account_v2(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000403'::uuid,
        'mobile_money','Test Mobile Money Wallet','Test Provider',NULL,'UGX'
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_reconciliation_accounts
        WHERE id=v_cash_account_id AND ledger_account_id='30000000-0000-4000-8000-000000000402'::uuid
          AND account_kind='cash' AND currency='UGX'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_reconciliation_accounts
        WHERE id=v_mobile_account_id AND ledger_account_id='30000000-0000-4000-8000-000000000403'::uuid
          AND account_kind='mobile_money' AND currency='UGX'
    ) THEN
        RAISE EXCEPTION 'Cash or mobile-money reconciliation account failed to register with its native ledger mapping';
    END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_reconciliation_account_v2(
            '30000000-0000-4000-8000-000000000201'::uuid,
            '30000000-0000-4000-8000-000000000402'::uuid,
            'bank','Mismatched Ledger Kind',NULL,'1234','UGX'
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Reconciliation account creation accepted a cash ledger under the bank kind';
    END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_reconciliation_account_v2(
            '30000000-0000-4000-8000-000000000201'::uuid,
            '30000000-0000-4000-8000-000000000401'::uuid,
            'bank','Duplicate Ledger Registration','Disposable Test Bank','1234','UGX'
        );
    EXCEPTION WHEN unique_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'A ledger account was registered for reconciliation more than once'; END IF;

    -- Account details may be edited, but their ledger mapping, account kind and
    -- native currency are immutable after registration.
    PERFORM public.accounting_update_reconciliation_account_v2(
        v_account_id,'Test Operating Bank Updated','Updated Disposable Test Bank','9876',true,NULL
    );
    SELECT ledger_account_id,account_kind,display_name,institution_name,
           account_identifier_last4,currency,is_active
      INTO v_saved_ledger,v_saved_kind,v_saved_name,v_saved_institution,
           v_saved_last4,v_saved_currency,v_saved_active
      FROM public.accounting_reconciliation_accounts
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND id=v_account_id;
    IF v_saved_ledger IS DISTINCT FROM '30000000-0000-4000-8000-000000000401'::uuid
       OR v_saved_kind IS DISTINCT FROM 'bank'
       OR v_saved_name IS DISTINCT FROM 'Test Operating Bank Updated'
       OR v_saved_institution IS DISTINCT FROM 'Updated Disposable Test Bank'
       OR v_saved_last4 IS DISTINCT FROM '9876'
       OR v_saved_currency IS DISTINCT FROM 'UGX'
       OR v_saved_active IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Reconciliation account edit changed protected mapping/currency or failed to save allowed details';
    END IF;

    -- Bank identifiers remain final-four only, and invalid edits are atomic.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_update_reconciliation_account_v2(
            v_account_id,'Invalid Bank Edit','Updated Disposable Test Bank','12345',true,NULL
        );
    EXCEPTION WHEN SQLSTATE '22023' THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Reconciliation account accepted an invalid bank identifier'; END IF;

    -- A permitted manager can deactivate and reactivate an unused account.
    PERFORM public.accounting_update_reconciliation_account_v2(
        v_account_id,'Test Operating Bank Updated','Updated Disposable Test Bank','9876',false,
        'Disposable test account maintenance'
    );
    IF (SELECT is_active FROM public.accounting_reconciliation_accounts WHERE id=v_account_id) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Reconciliation account deactivation did not persist';
    END IF;
    PERFORM public.accounting_update_reconciliation_account_v2(
        v_account_id,'Test Operating Bank Updated','Updated Disposable Test Bank','9876',true,NULL
    );

    -- Read-only viewers cannot edit a registered account.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000102',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_update_reconciliation_account_v2(
            v_account_id,'Viewer Must Not Edit','Updated Disposable Test Bank','9876',true,NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Financial Viewer unexpectedly edited a reconciliation account'; END IF;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

    -- Statement intake rejects oversized imports and duplicate source identifiers
    -- before any statement or statement-line rows are written.
    SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'line_number',g.n,
        'transaction_date','2025-01-01',
        'direction','credit',
        'description','Bounded-import test row',
        'amount',1
    ) ORDER BY g.n)
      INTO v_test_lines
      FROM generate_series(1,5001) AS g(n);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_import_reconciliation_statement_v2(
            '30000000-0000-4000-8000-000000000201'::uuid,
            v_account_id,'bank_statement','RCNV2-STATEMENT-TOO-LARGE',
            DATE '2025-01-01',DATE '2025-01-31',0,0,'UGX',
            'too-large.csv',NULL,NULL,v_test_lines
        );
    EXCEPTION WHEN SQLSTATE '22023' THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Statement import accepted more than 5,000 transaction lines'; END IF;

    v_test_lines:=pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('line_number',1,'transaction_date','2025-01-01','direction','credit','description','Duplicate line one','amount',1),
        pg_catalog.jsonb_build_object('line_number',1,'transaction_date','2025-01-02','direction','debit','description','Duplicate line two','amount',1)
    );
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_import_reconciliation_statement_v2(
            '30000000-0000-4000-8000-000000000201'::uuid,
            v_account_id,'bank_statement','RCNV2-STATEMENT-DUP-LINE',
            DATE '2025-01-01',DATE '2025-01-31',0,0,'UGX',
            'duplicate-line-number.csv',NULL,NULL,v_test_lines
        );
    EXCEPTION WHEN SQLSTATE '22023' THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Statement import accepted duplicate line numbers'; END IF;

    v_test_lines:=pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('line_number',1,'transaction_date','2025-01-01','direction','credit','description','Duplicate source key one','amount',1,'source_line_key','DUPLICATE-SOURCE'),
        pg_catalog.jsonb_build_object('line_number',2,'transaction_date','2025-01-02','direction','debit','description','Duplicate source key two','amount',1,'source_line_key','DUPLICATE-SOURCE')
    );
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_import_reconciliation_statement_v2(
            '30000000-0000-4000-8000-000000000201'::uuid,
            v_account_id,'bank_statement','RCNV2-STATEMENT-DUP-KEY',
            DATE '2025-01-01',DATE '2025-01-31',0,0,'UGX',
            'duplicate-source-key.csv',NULL,NULL,v_test_lines
        );
    EXCEPTION WHEN SQLSTATE '22023' THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Statement import accepted duplicate source line keys'; END IF;

    SELECT pg_catalog.jsonb_build_object(
        'items',pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('denomination',g.n,'quantity',0) ORDER BY g.n)
    ) INTO v_test_cash_details
      FROM generate_series(1,101) AS g(n);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_import_reconciliation_statement_v2(
            '30000000-0000-4000-8000-000000000201'::uuid,
            v_cash_account_id,'cash_count','RCNV2-CASH-TOO-MANY-DENOMINATIONS',
            DATE '2025-02-01',DATE '2025-02-01',0,0,'UGX',
            NULL,NULL,v_test_cash_details,'[]'::jsonb
        );
    EXCEPTION WHEN SQLSTATE '22023' THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Cash count accepted more than 100 denomination rows'; END IF;

    -- The cash and mobile-money profiles are not the subject of this bank
    -- reconciliation. Deactivate them so the period-end test can prove that
    -- the only remaining active profile (the bank) must be fully completed.
    PERFORM public.accounting_update_reconciliation_account_v2(
        v_cash_account_id,'Test Cash Float',NULL,NULL,false,
        'No cash statement in period-end fixture'
    );
    PERFORM public.accounting_update_reconciliation_account_v2(
        v_mobile_account_id,'Test Mobile Money Wallet','Test Provider',NULL,false,
        'No mobile statement in period-end fixture'
    );

    -- Create four real posted journals through the standard journal RPC pipeline.
    -- The first three are bank inflows; the fourth is a bank outflow.
    v_journal_1:=public.accounting_create_journal(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000501'::uuid,
        DATE '2025-01-05','Matching fixture bank inflow 800',
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object('account_id','30000000-0000-4000-8000-000000000401','fund_id','30000000-0000-4000-8000-000000000601','debit_amount',800,'credit_amount',0,'description','Bank inflow'),
            pg_catalog.jsonb_build_object('account_id','30000000-0000-4000-8000-000000000404','fund_id','30000000-0000-4000-8000-000000000601','debit_amount',0,'credit_amount',800,'description','Income offset')
        )
    );
    PERFORM public.accounting_submit_journal(v_journal_1);
    PERFORM public.accounting_post_journal(v_journal_1);

    v_journal_2:=public.accounting_create_journal(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000501'::uuid,
        DATE '2025-01-06','Matching fixture bank inflow 400 A',
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object('account_id','30000000-0000-4000-8000-000000000401','fund_id','30000000-0000-4000-8000-000000000601','debit_amount',400,'credit_amount',0,'description','Bank inflow'),
            pg_catalog.jsonb_build_object('account_id','30000000-0000-4000-8000-000000000404','fund_id','30000000-0000-4000-8000-000000000601','debit_amount',0,'credit_amount',400,'description','Income offset')
        )
    );
    PERFORM public.accounting_submit_journal(v_journal_2);
    PERFORM public.accounting_post_journal(v_journal_2);

    v_journal_3:=public.accounting_create_journal(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000501'::uuid,
        DATE '2025-01-07','Matching fixture bank inflow 400 B',
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object('account_id','30000000-0000-4000-8000-000000000401','fund_id','30000000-0000-4000-8000-000000000601','debit_amount',400,'credit_amount',0,'description','Bank inflow'),
            pg_catalog.jsonb_build_object('account_id','30000000-0000-4000-8000-000000000404','fund_id','30000000-0000-4000-8000-000000000601','debit_amount',0,'credit_amount',400,'description','Income offset')
        )
    );
    PERFORM public.accounting_submit_journal(v_journal_3);
    PERFORM public.accounting_post_journal(v_journal_3);

    v_journal_4:=public.accounting_create_journal(
        '30000000-0000-4000-8000-000000000201'::uuid,
        '30000000-0000-4000-8000-000000000501'::uuid,
        DATE '2025-01-08','Matching fixture bank outflow 100',
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object('account_id','30000000-0000-4000-8000-000000000401','fund_id','30000000-0000-4000-8000-000000000601','debit_amount',0,'credit_amount',100,'description','Bank outflow'),
            pg_catalog.jsonb_build_object('account_id','30000000-0000-4000-8000-000000000405','fund_id','30000000-0000-4000-8000-000000000601','debit_amount',100,'credit_amount',0,'description','Expense offset')
        )
    );
    PERFORM public.accounting_submit_journal(v_journal_4);
    PERFORM public.accounting_post_journal(v_journal_4);

    SELECT id INTO v_journal_line_1 FROM public.accounting_journal_lines
     WHERE journal_id=v_journal_1 AND account_id='30000000-0000-4000-8000-000000000401'::uuid;
    SELECT id INTO v_journal_line_2 FROM public.accounting_journal_lines
     WHERE journal_id=v_journal_2 AND account_id='30000000-0000-4000-8000-000000000401'::uuid;
    SELECT id INTO v_journal_line_3 FROM public.accounting_journal_lines
     WHERE journal_id=v_journal_3 AND account_id='30000000-0000-4000-8000-000000000401'::uuid;
    SELECT id INTO v_journal_line_4 FROM public.accounting_journal_lines
     WHERE journal_id=v_journal_4 AND account_id='30000000-0000-4000-8000-000000000401'::uuid;
    IF v_journal_line_1 IS NULL OR v_journal_line_2 IS NULL
       OR v_journal_line_3 IS NULL OR v_journal_line_4 IS NULL THEN
        RAISE EXCEPTION 'Posted matching fixture journal lines were not created';
    END IF;

    v_test_lines:=pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('line_number',1,'transaction_date','2025-01-05','direction','credit','description','Bank receipt part A','amount',300),
        pg_catalog.jsonb_build_object('line_number',2,'transaction_date','2025-01-06','direction','credit','description','Bank receipt part B','amount',500),
        pg_catalog.jsonb_build_object('line_number',3,'transaction_date','2025-01-07','direction','credit','description','Grouped bank receipts','amount',700),
        pg_catalog.jsonb_build_object('line_number',4,'transaction_date','2025-01-08','direction','debit','description','Bank payment','amount',100)
    );
    v_statement_id:=public.accounting_import_reconciliation_statement_v2(
        '30000000-0000-4000-8000-000000000201'::uuid,
        v_account_id,'bank_statement','RCNV2-STATEMENT-MATCHING-001',
        DATE '2025-01-01',DATE '2025-01-31',0,1400,'UGX',
        'reconciliation-v2-matching.csv',NULL,NULL,v_test_lines
    );
    SELECT id INTO v_statement_line_1 FROM public.accounting_reconciliation_statement_lines WHERE statement_id=v_statement_id AND line_number=1;
    SELECT id INTO v_statement_line_2 FROM public.accounting_reconciliation_statement_lines WHERE statement_id=v_statement_id AND line_number=2;
    SELECT id INTO v_statement_line_3 FROM public.accounting_reconciliation_statement_lines WHERE statement_id=v_statement_id AND line_number=3;
    SELECT id INTO v_statement_line_4 FROM public.accounting_reconciliation_statement_lines WHERE statement_id=v_statement_id AND line_number=4;
    IF v_statement_line_1 IS NULL OR v_statement_line_2 IS NULL OR v_statement_line_3 IS NULL OR v_statement_line_4 IS NULL THEN
        RAISE EXCEPTION 'Statement matching fixture lines were not imported';
    END IF;

    -- An account with an imported statement cannot be deactivated until the
    -- statement workflow has been completed, cancelled or voided.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_update_reconciliation_account_v2(
            v_account_id,'Test Operating Bank Updated','Updated Disposable Test Bank','9876',false,
            'Attempted while statement remains imported'
        );
    EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Account with an imported statement was unexpectedly deactivated'; END IF;

    v_reconciliation_id:=public.accounting_create_reconciliation_v2(
        v_statement_id,'30000000-0000-4000-8000-000000000501'::uuid,
        'Disposable split-allocation and independent-review bank reconciliation fixture'
    );

    -- Read-only viewer and approver-only roles cannot create or remove matches.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000102',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_match_reconciliation_line_v2(v_reconciliation_id,v_statement_line_1,v_journal_line_1,1);
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Financial Viewer unexpectedly created a reconciliation match'; END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_match_reconciliation_line_v2(v_reconciliation_id,v_statement_line_1,v_journal_line_1,1);
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Financial Approver unexpectedly received reconciliation-manage capability for matching'; END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

    -- Partial allocation: a statement row can be allocated across multiple
    -- ledger lines, and a single ledger line can serve multiple statement rows.
    v_match_id_1:=public.accounting_match_reconciliation_line_v2(
        v_reconciliation_id,v_statement_line_1,v_journal_line_1,200
    );

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_match_reconciliation_line_v2(
            v_reconciliation_id,v_statement_line_1,v_journal_line_1,50
        );
    EXCEPTION WHEN unique_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'The same statement/journal pair accepted a duplicate match row'; END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_match_reconciliation_line_v2(
            v_reconciliation_id,v_statement_line_1,v_journal_line_1,101
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Statement matching accepted an allocation beyond the remaining statement-line amount'; END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_match_reconciliation_line_v2(
            v_reconciliation_id,v_statement_line_1,v_journal_line_4,1
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Statement credit matched to a same-account ledger credit movement'; END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_match_reconciliation_line_v2(
            v_reconciliation_id,v_statement_line_1,v_journal_line_1,0.5
        );
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'UGX reconciliation match accepted fractional minor units'; END IF;

    -- A single statement line is split across two posted ledger movements.
    PERFORM public.accounting_match_reconciliation_line_v2(
        v_reconciliation_id,v_statement_line_1,v_journal_line_2,100
    );
    -- A single journal line is split across two statement transactions.
    v_match_id_2:=public.accounting_match_reconciliation_line_v2(
        v_reconciliation_id,v_statement_line_2,v_journal_line_1,500
    );
    PERFORM public.accounting_match_reconciliation_line_v2(
        v_reconciliation_id,v_statement_line_3,v_journal_line_2,300
    );
    PERFORM public.accounting_match_reconciliation_line_v2(
        v_reconciliation_id,v_statement_line_3,v_journal_line_3,400
    );
    -- Bank outflow is represented by a statement debit and a native ledger credit.
    PERFORM public.accounting_match_reconciliation_line_v2(
        v_reconciliation_id,v_statement_line_4,v_journal_line_4,100
    );

    SELECT pg_catalog.count(*)::integer INTO v_match_count
      FROM public.accounting_reconciliation_matches
     WHERE reconciliation_id=v_reconciliation_id;
    IF v_match_count<>6 THEN
        RAISE EXCEPTION 'Expected six split/partial reconciliation match rows, got %',v_match_count;
    END IF;

    SELECT remaining_amount_native INTO v_remaining
      FROM public.accounting_list_reconciliation_candidate_lines_v2(v_reconciliation_id,500,0)
     WHERE journal_line_id=v_journal_line_1;
    IF v_remaining IS DISTINCT FROM 100 THEN
        RAISE EXCEPTION 'Split journal line did not retain its exact 100 native-unit remainder; got %',v_remaining;
    END IF;

    -- Removing a match must release capacity and leave a separate audit event.
    PERFORM public.accounting_unmatch_reconciliation_line_v2(v_match_id_2);
    SELECT remaining_amount_native INTO v_remaining
      FROM public.accounting_list_reconciliation_candidate_lines_v2(v_reconciliation_id,500,0)
     WHERE journal_line_id=v_journal_line_1;
    IF v_remaining IS DISTINCT FROM 600 THEN
        RAISE EXCEPTION 'Removing a partial match did not release 500 native units of journal capacity; got %',v_remaining;
    END IF;
    v_match_id_2:=public.accounting_match_reconciliation_line_v2(
        v_reconciliation_id,v_statement_line_2,v_journal_line_1,500
    );

    SELECT pg_catalog.count(*)::integer INTO v_match_count
      FROM public.accounting_reconciliation_matches
     WHERE reconciliation_id=v_reconciliation_id;
    IF v_match_count<>6 THEN
        RAISE EXCEPTION 'Match restoration did not return the reconciliation to six active rows';
    END IF;

    -- The posted ledger closing balance is 1,500 while the statement closes at
    -- 1,400. The remaining 100 is an explicit, signed unmatched ledger item.
    PERFORM public.accounting_submit_reconciliation_v2(v_reconciliation_id);

    -- Matching is locked once the preparer submits for independent review.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_unmatch_reconciliation_line_v2(v_match_id_2);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Submitted reconciliation unexpectedly allowed a match to be removed'; END IF;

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

    -- A preparer who also holds the Financial Approver role still cannot
    -- return their own submitted reconciliation.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_return_reconciliation_v2(
            v_reconciliation_id,'Attempted return by the preparer'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'The preparer/submitter unexpectedly returned their own reconciliation';
    END IF;

    -- Independent approval can return the item, but a short reason is rejected.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_return_reconciliation_v2(v_reconciliation_id,'Too short');
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Reconciliation return accepted a reason shorter than ten characters';
    END IF;
    PERFORM public.accounting_return_reconciliation_v2(
        v_reconciliation_id,'Please attach the missing bank confirmation evidence.'
    );

    -- A returned reconciliation is editable again. The preparer replaces one
    -- split allocation, then resubmits the complete reconciliation for review.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
    IF (SELECT status FROM public.accounting_reconciliations WHERE id=v_reconciliation_id)
       IS DISTINCT FROM 'returned' THEN
        RAISE EXCEPTION 'Independent review did not return the reconciliation to the preparer';
    END IF;
    PERFORM public.accounting_unmatch_reconciliation_line_v2(v_match_id_2);
    v_match_id_2:=public.accounting_match_reconciliation_line_v2(
        v_reconciliation_id,v_statement_line_2,v_journal_line_1,500
    );
    PERFORM public.accounting_submit_reconciliation_v2(v_reconciliation_id);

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

-- Period-end control must remain blocked while the active bank reconciliation
-- has only been approved. Approval is not completion.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

DO $period_close_waits_for_completion$
DECLARE
    v_denied boolean:=false;
BEGIN
    BEGIN
        PERFORM public.accounting_close_period(
            '30000000-0000-4000-8000-000000000501'::uuid,
            'Attempt period close before reconciliation completion'
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Period close unexpectedly passed before active bank reconciliation completion';
    END IF;
    IF (SELECT status FROM public.accounting_periods
         WHERE id='30000000-0000-4000-8000-000000000501'::uuid) IS DISTINCT FROM 'open' THEN
        RAISE EXCEPTION 'Rejected period close changed the accounting period status';
    END IF;
END;
$period_close_waits_for_completion$;

-- The independent Financial Approver (who approved the reconciliation) may
-- complete it, but neither the original preparer nor a repeated completion is
-- permitted.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);

DO $independent_completion$
DECLARE
    v_reconciliation uuid;
    v_match_id uuid;
    v_denied boolean:=false;
BEGIN
    SELECT reconciliation_id INTO v_reconciliation
    FROM pg_temp.bm_reconciliation_v2_test_state;

    PERFORM public.accounting_complete_reconciliation_v2(v_reconciliation);

    SELECT id INTO v_match_id
      FROM public.accounting_reconciliation_matches
     WHERE reconciliation_id=v_reconciliation
       AND statement_line_id=(
           SELECT id FROM public.accounting_reconciliation_statement_lines
            WHERE statement_id=(SELECT statement_id FROM pg_temp.bm_reconciliation_v2_test_state)
              AND line_number=2
       )
       AND matched_amount=500
     LIMIT 1;
    IF v_match_id IS NULL THEN
        RAISE EXCEPTION 'Expected completed reconciliation match row was not found';
    END IF;

    -- Use a reconciliation manager here so the denial proves the completed
    -- workflow-state lock rather than an Approver role lacking manage access.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_unmatch_reconciliation_line_v2(v_match_id);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Completed reconciliation unexpectedly allowed a match to be removed';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_complete_reconciliation_v2(v_reconciliation);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'An already completed reconciliation was completed a second time';
    END IF;
END;
$independent_completion$;

RESET ROLE;

-- Period closing is now allowed because every active reconciliation profile has
-- a completed statement covering the monthly period end. Reopening must be
-- performed by a different authorized user from the period closer.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

DO $period_close_and_self_reopen$
DECLARE
    v_denied boolean:=false;
BEGIN
    PERFORM public.accounting_close_period(
        '30000000-0000-4000-8000-000000000501'::uuid,
        'Approved reconciliations completed for period close'
    );
    IF (SELECT status FROM public.accounting_periods
         WHERE id='30000000-0000-4000-8000-000000000501'::uuid) IS DISTINCT FROM 'closed' THEN
        RAISE EXCEPTION 'Accounting period did not close after reconciliation completion';
    END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_reopen_period(
            '30000000-0000-4000-8000-000000000501'::uuid,
            'The closing user must not reopen their own period'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'The user who closed an accounting period unexpectedly reopened it';
    END IF;
END;
$period_close_and_self_reopen$;

-- A separate authorized reviewer can reopen the period with an audited reason.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);

DO $independent_period_reopen$
DECLARE
    v_denied boolean:=false;
BEGIN
    PERFORM public.accounting_reopen_period(
        '30000000-0000-4000-8000-000000000501'::uuid,
        'Independent period correction review approved'
    );
    IF (SELECT status FROM public.accounting_periods
         WHERE id='30000000-0000-4000-8000-000000000501'::uuid) IS DISTINCT FROM 'open' THEN
        RAISE EXCEPTION 'Independent period reopen did not restore the period to open';
    END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_reopen_period(
            '30000000-0000-4000-8000-000000000501'::uuid,
            'Attempt repeated period reopen'
        );
    EXCEPTION WHEN object_not_in_prerequisite_state THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'An already reopened accounting period was reopened a second time';
    END IF;
END;
$independent_period_reopen$;

RESET ROLE;

DO $final_fixture_integrity$
DECLARE
    v_reconciliation uuid;
    v_statement uuid;
    v_approved_by uuid;
    v_completed_by uuid;
    v_status text;
    v_period_status text;
    v_audit_count integer;
BEGIN
    SELECT reconciliation_id,statement_id
      INTO v_reconciliation,v_statement
      FROM pg_temp.bm_reconciliation_v2_test_state;

    SELECT status,approved_by,completed_by
      INTO v_status,v_approved_by,v_completed_by
      FROM public.accounting_reconciliations
     WHERE id=v_reconciliation;

    IF v_status IS DISTINCT FROM 'completed'
       OR v_approved_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid
       OR v_completed_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Independent Financial Approver did not approve and complete the reconciliation correctly';
    END IF;

    SELECT status INTO v_period_status
      FROM public.accounting_periods
     WHERE id='30000000-0000-4000-8000-000000000501'::uuid;
    IF v_period_status IS DISTINCT FROM 'open' THEN
        RAISE EXCEPTION 'Independently reopened period did not remain open after final checks';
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
          AND status NOT IN ('completed')
    ) THEN
        RAISE EXCEPTION 'Unexpected reconciliation fixture state after successful workflow';
    END IF;
END;
$final_fixture_integrity$;

DO $reconciliation_audit_vocabulary_postconditions$
DECLARE
    v_church_id uuid := '30000000-0000-4000-8000-000000000201'::uuid;
BEGIN
    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_account_created'
           AND entity_type='reconciliation_account') <> 3 THEN
        RAISE EXCEPTION 'Expected three append-only reconciliation account creation audit records';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_account_updated'
           AND entity_type='reconciliation_account') <> 2 THEN
        RAISE EXCEPTION 'Expected account detail edit and reactivation audit records';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_account_deactivated'
           AND entity_type='reconciliation_account') <> 3 THEN
        RAISE EXCEPTION 'Expected one reconciliation account deactivation audit record';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_match_created'
           AND entity_type='reconciliation_match') <> 8 THEN
        RAISE EXCEPTION 'Expected seven append-only match creation audit events (including one restored allocation)';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_match_removed'
           AND entity_type='reconciliation_match') <> 2 THEN
        RAISE EXCEPTION 'Expected one append-only match removal audit event';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_audit_log
        WHERE church_id=v_church_id
          AND action='reconciliation_statement_imported'
          AND entity_type='reconciliation_statement'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_audit_log
        WHERE church_id=v_church_id
          AND action='reconciliation_created'
          AND entity_type='reconciliation'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_audit_log
        WHERE church_id=v_church_id
          AND action='reconciliation_submitted'
          AND entity_type='reconciliation'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_audit_log
        WHERE church_id=v_church_id
          AND action='reconciliation_approved'
          AND entity_type='reconciliation'
    ) THEN
        RAISE EXCEPTION 'One or more statement/reconciliation lifecycle audit events were not recorded';
    END IF;
END;
$reconciliation_audit_vocabulary_postconditions$;

DO $review_completion_period_audit_postconditions$
DECLARE
    v_church_id uuid := '30000000-0000-4000-8000-000000000201'::uuid;
BEGIN
    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_returned'
           AND entity_type='reconciliation'
           AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid) <> 1 THEN
        RAISE EXCEPTION 'Expected one audited independent return event';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_submitted'
           AND entity_type='reconciliation') <> 2 THEN
        RAISE EXCEPTION 'Expected initial submission and one resubmission audit event';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_completed'
           AND entity_type='reconciliation'
           AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid) <> 1 THEN
        RAISE EXCEPTION 'Expected one independent reconciliation completion audit event';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='accounting_period_closed'
           AND entity_type='accounting_period'
           AND actor_user_id='30000000-0000-4000-8000-000000000101'::uuid) <> 1 THEN
        RAISE EXCEPTION 'Expected one period close audit event from the authorized Finance Administrator';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='accounting_period_reopened'
           AND entity_type='accounting_period'
           AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid) <> 1 THEN
        RAISE EXCEPTION 'Expected one independent accounting-period reopen audit event';
    END IF;
END;
$review_completion_period_audit_postconditions$;

-- Fiscal-year close acceptance: all prior months closed, final month open,
-- a completed year-end bank reconciliation, explicit fund net-asset mapping,
-- standard journal maker-checker approval, independent posting/finalization.
CREATE TEMP TABLE bm_reconciliation_v2_fiscal_year_state (
    close_run_id uuid NOT NULL,
    journal_id uuid NOT NULL
) ON COMMIT DROP;
GRANT SELECT, INSERT ON pg_temp.bm_reconciliation_v2_fiscal_year_state TO authenticated;

DO $fiscal_year_period_fixture$
DECLARE
    v_rows integer;
BEGIN
    UPDATE public.accounting_periods
       SET status='closed', closed_at=pg_catalog.clock_timestamp(),
           closed_by='30000000-0000-4000-8000-000000000101'::uuid
     WHERE id='30000000-0000-4000-8000-000000000501'::uuid
       AND status='open';
    GET DIAGNOSTICS v_rows=ROW_COUNT;
    IF v_rows<>1 THEN
        RAISE EXCEPTION 'Fiscal-year fixture could not close its January period';
    END IF;
END;
$fiscal_year_period_fixture$;

INSERT INTO public.accounting_periods (
    church_id,period_code,period_name,period_type,start_date,end_date,
    status,closed_at,closed_by
)
SELECT
    '30000000-0000-4000-8000-000000000201'::uuid,
    'RCNV2-FY2025-'||pg_catalog.lpad((gs.month_offset+1)::text,2,'0'),
    'Reconciliation V2 FY2025 month '||pg_catalog.lpad((gs.month_offset+1)::text,2,'0'),
    'monthly',
    (DATE '2025-01-01'+pg_catalog.make_interval(months=>gs.month_offset))::date,
    (DATE '2025-01-01'+pg_catalog.make_interval(months=>gs.month_offset+1)-INTERVAL '1 day')::date,
    CASE WHEN gs.month_offset=11 THEN 'open' ELSE 'closed' END,
    CASE WHEN gs.month_offset=11 THEN NULL ELSE pg_catalog.clock_timestamp() END,
    CASE WHEN gs.month_offset=11 THEN NULL ELSE '30000000-0000-4000-8000-000000000101'::uuid END
FROM generate_series(1,11) AS gs(month_offset);

DO $fiscal_year_statement_fixture$
DECLARE
    v_rows integer;
    v_statement_id uuid;
BEGIN
    SELECT statement_id INTO v_statement_id
      FROM pg_temp.bm_reconciliation_v2_test_state;
    UPDATE public.accounting_reconciliation_statements
       SET statement_start_date=DATE '2025-01-01',
           statement_end_date=DATE '2025-12-31'
     WHERE id=v_statement_id AND status='reconciled';
    GET DIAGNOSTICS v_rows=ROW_COUNT;
    IF v_rows<>1 THEN
        RAISE EXCEPTION 'Fiscal-year fixture could not extend the completed statement coverage to year end';
    END IF;
END;
$fiscal_year_statement_fixture$;

INSERT INTO public.accounting_accounts (
    id,church_id,account_code,account_name,account_type,normal_balance,
    currency_code,is_monetary_account,monetary_account_kind,
    allow_direct_posting,is_active
) VALUES (
    '30000000-0000-4000-8000-000000000406',
    '30000000-0000-4000-8000-000000000201',
    '399900','Reconciliation V2 Test Fund Net Assets','net_assets','credit',
    'UGX',false,NULL,true,true
);

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

DO $fiscal_year_elapsed_guard$
DECLARE
    v_denied boolean:=false;
    v_message text;
BEGIN
    BEGIN
        PERFORM public.accounting_prepare_fiscal_year_close(
            '30000000-0000-4000-8000-000000000201'::uuid,
            DATE '2026-01-01',
            'Reject a fiscal year whose final date has not elapsed'
        );
    EXCEPTION WHEN check_violation THEN
        v_denied:=true;
        v_message:=SQLERRM;
    END;
    IF NOT v_denied OR v_message NOT LIKE '%after its end date has fully elapsed%' THEN
        RAISE EXCEPTION 'Fiscal-year preparation did not enforce the church-local elapsed year-end guard';
    END IF;
END;
$fiscal_year_elapsed_guard$;

DO $fiscal_year_mapping_guard$
DECLARE
    v_denied boolean:=false;
    v_message text;
BEGIN
    BEGIN
        PERFORM public.accounting_prepare_fiscal_year_close(
            '30000000-0000-4000-8000-000000000201'::uuid,
            DATE '2025-01-01',
            'Attempt preparation before mapping the operating fund net assets'
        );
    EXCEPTION WHEN check_violation THEN
        v_denied:=true;
        v_message:=SQLERRM;
    END;
    IF NOT v_denied OR v_message NOT LIKE '%valid explicit net-asset mapping%' THEN
        RAISE EXCEPTION 'Fiscal-year preparation did not block a fund without its explicit net-asset mapping';
    END IF;
END;
$fiscal_year_mapping_guard$;

SELECT public.accounting_set_fund_net_asset_mapping(
    '30000000-0000-4000-8000-000000000201'::uuid,
    '30000000-0000-4000-8000-000000000601'::uuid,
    '30000000-0000-4000-8000-000000000406'::uuid,
    'Configure the operating fund net-asset destination for annual close'
);

DO $fiscal_year_prepare$
DECLARE
    v_run_id uuid;
    v_journal_id uuid;
    v_item_count integer;
    v_line_count integer;
    v_debits numeric;
    v_credits numeric;
    v_approval_required boolean;
BEGIN
    v_run_id:=public.accounting_prepare_fiscal_year_close(
        '30000000-0000-4000-8000-000000000201'::uuid,
        DATE '2025-01-01',
        'Prepare FY2025 closing entries after reconciliation and monthly close checks'
    );
    SELECT journal_id INTO v_journal_id
      FROM public.accounting_fiscal_year_close_runs
     WHERE id=v_run_id AND status='prepared';
    IF v_journal_id IS NULL THEN
        RAISE EXCEPTION 'Fiscal-year preparation did not generate its standard closing journal';
    END IF;
    SELECT pg_catalog.count(*)::integer INTO v_item_count
      FROM public.accounting_fiscal_year_close_items
     WHERE close_run_id=v_run_id;
    IF v_item_count<>3 THEN
        RAISE EXCEPTION 'Expected three deterministic close snapshot lines, received %',v_item_count;
    END IF;
    SELECT pg_catalog.count(*)::integer,
           pg_catalog.sum(debit_amount),pg_catalog.sum(credit_amount)
      INTO v_line_count,v_debits,v_credits
      FROM public.accounting_journal_lines
     WHERE journal_id=v_journal_id;
    SELECT approval_required INTO v_approval_required
      FROM public.accounting_journals WHERE id=v_journal_id;
    IF v_line_count<>3 OR v_debits<>1600 OR v_credits<>1600
       OR v_approval_required IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Fiscal-year close journal is not the expected balanced, independently approved three-line journal';
    END IF;
    INSERT INTO pg_temp.bm_reconciliation_v2_fiscal_year_state(close_run_id,journal_id)
    VALUES(v_run_id,v_journal_id);
END;
$fiscal_year_prepare$;

DO $fiscal_year_duplicate_prepare_guard$
DECLARE
    v_run_id uuid;
    v_denied boolean:=false;
BEGIN
    SELECT close_run_id INTO v_run_id
      FROM pg_temp.bm_reconciliation_v2_fiscal_year_state;
    BEGIN
        PERFORM public.accounting_prepare_fiscal_year_close(
            '30000000-0000-4000-8000-000000000201'::uuid,
            DATE '2025-01-01',
            'Duplicate fiscal-year preparation must not create a second close run'
        );
    EXCEPTION WHEN unique_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Fiscal-year preparation accepted a duplicate close run';
    END IF;
END;
$fiscal_year_duplicate_prepare_guard$;

DO $fiscal_year_preparer_cannot_finalize$
DECLARE
    v_run_id uuid;
    v_denied boolean:=false;
BEGIN
    SELECT close_run_id INTO v_run_id
      FROM pg_temp.bm_reconciliation_v2_fiscal_year_state;
    BEGIN
        PERFORM public.accounting_finalize_fiscal_year_close(
            v_run_id,'The fiscal-year preparer must not finalize their own close'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Fiscal-year close preparer unexpectedly finalized their own close';
    END IF;
END;
$fiscal_year_preparer_cannot_finalize$;

DO $fiscal_year_approver_cannot_finalize$
DECLARE
    v_run_id uuid;
    v_denied boolean:=false;
BEGIN
    SELECT close_run_id INTO v_run_id
      FROM pg_temp.bm_reconciliation_v2_fiscal_year_state;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
    BEGIN
        PERFORM public.accounting_finalize_fiscal_year_close(
            v_run_id,'A journal approver cannot act as fiscal-year finalizer'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Financial Approver without fiscal-year-close permission unexpectedly finalized the year';
    END IF;
END;
$fiscal_year_approver_cannot_finalize$;

-- The preparer submits the generated journal through the ordinary journal RPC.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $fiscal_year_submit_journal$
DECLARE
    v_journal_id uuid;
BEGIN
    SELECT journal_id INTO v_journal_id
      FROM pg_temp.bm_reconciliation_v2_fiscal_year_state;
    PERFORM public.accounting_submit_journal(v_journal_id);
    IF (SELECT status FROM public.accounting_journals WHERE id=v_journal_id) IS DISTINCT FROM 'submitted' THEN
        RAISE EXCEPTION 'Fiscal-year closing journal did not enter the normal submitted state';
    END IF;
END;
$fiscal_year_submit_journal$;

DO $fiscal_year_preparer_cannot_approve_own_journal$
DECLARE
    v_journal_id uuid;
    v_denied boolean:=false;
BEGIN
    SELECT journal_id INTO v_journal_id
      FROM pg_temp.bm_reconciliation_v2_fiscal_year_state;
    BEGIN
        PERFORM public.accounting_approve_journal(v_journal_id);
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Fiscal-year preparer with an additional Financial Approver role unexpectedly approved their own closing journal';
    END IF;
END;
$fiscal_year_preparer_cannot_approve_own_journal$;

-- A separate Financial Approver approves; approval does not grant year-close authority.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $fiscal_year_approve_journal$
DECLARE
    v_run_id uuid;
    v_journal_id uuid;
BEGIN
    SELECT close_run_id,journal_id INTO v_run_id,v_journal_id
      FROM pg_temp.bm_reconciliation_v2_fiscal_year_state;
    PERFORM public.accounting_approve_journal(v_journal_id);
    IF (SELECT approved_by FROM public.accounting_journals WHERE id=v_journal_id)
       IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Closing journal was not approved by the independent Financial Approver';
    END IF;
END;
$fiscal_year_approve_journal$;

-- A viewer with no finalization role remains denied until explicitly granted
-- the Finance Administrator role in this disposable fixture.
DO $fiscal_year_viewer_cannot_finalize$
DECLARE
    v_run_id uuid;
    v_journal_id uuid;
    v_finalize_denied boolean:=false;
    v_post_denied boolean:=false;
BEGIN
    SELECT close_run_id,journal_id INTO v_run_id,v_journal_id
      FROM pg_temp.bm_reconciliation_v2_fiscal_year_state;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000102',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
    BEGIN
        PERFORM public.accounting_post_journal(v_journal_id);
    EXCEPTION WHEN insufficient_privilege THEN v_post_denied:=true;
    END;
    BEGIN
        PERFORM public.accounting_finalize_fiscal_year_close(
            v_run_id,'Viewer cannot finalize a fiscal-year close'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_finalize_denied:=true;
    END;
    IF NOT v_post_denied THEN
        RAISE EXCEPTION 'Financial Viewer unexpectedly posted the approved closing journal';
    END IF;
    IF NOT v_finalize_denied THEN
        RAISE EXCEPTION 'Financial Viewer unexpectedly finalized a fiscal-year close';
    END IF;
END;
$fiscal_year_viewer_cannot_finalize$;

RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT
    '30000000-0000-4000-8000-000000000201'::uuid,
    '30000000-0000-4000-8000-000000000102'::uuid,
    r.id,
    '30000000-0000-4000-8000-000000000101'::uuid,
    'Disposable independent fiscal-year posting and finalization fixture'
FROM public.church_financial_roles r
WHERE r.role_code='finance_administrator' AND r.is_active IS TRUE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
DO $fiscal_year_post_and_finalize$
DECLARE
    v_run_id uuid;
    v_journal_id uuid;
BEGIN
    SELECT close_run_id,journal_id INTO v_run_id,v_journal_id
      FROM pg_temp.bm_reconciliation_v2_fiscal_year_state;
    PERFORM public.accounting_post_journal(v_journal_id);
    PERFORM public.accounting_finalize_fiscal_year_close(
        v_run_id,'Independent Finance Administrator finalized the approved FY2025 closing journal'
    );
END;
$fiscal_year_post_and_finalize$;

RESET ROLE;

DO $fiscal_year_close_postconditions$
DECLARE
    v_church_id uuid:='30000000-0000-4000-8000-000000000201'::uuid;
    v_run_id uuid;
    v_journal_id uuid;
    v_run_status text;
    v_prepared_by uuid;
    v_closed_by uuid;
    v_journal_status text;
    v_created_by uuid;
    v_approved_by uuid;
    v_posted_by uuid;
    v_period_count integer;
    v_item_count integer;
BEGIN
    SELECT close_run_id,journal_id INTO v_run_id,v_journal_id
      FROM pg_temp.bm_reconciliation_v2_fiscal_year_state;
    SELECT status,prepared_by,closed_by
      INTO v_run_status,v_prepared_by,v_closed_by
      FROM public.accounting_fiscal_year_close_runs WHERE id=v_run_id;
    SELECT status,created_by,approved_by,posted_by
      INTO v_journal_status,v_created_by,v_approved_by,v_posted_by
      FROM public.accounting_journals WHERE id=v_journal_id;
    IF v_run_status<>'closed'
       OR v_prepared_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000101'::uuid
       OR v_closed_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000102'::uuid THEN
        RAISE EXCEPTION 'Fiscal-year close run did not preserve independent preparer/finalizer identities';
    END IF;
    IF v_journal_status<>'posted'
       OR v_created_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000101'::uuid
       OR v_approved_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid
       OR v_posted_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000102'::uuid THEN
        RAISE EXCEPTION 'Fiscal-year closing journal did not follow creator/approver/poster separation';
    END IF;
    SELECT pg_catalog.count(*)::integer INTO v_period_count
      FROM public.accounting_periods
     WHERE church_id=v_church_id AND period_type='monthly'
       AND start_date>=DATE '2025-01-01' AND end_date<=DATE '2025-12-31'
       AND status='closed';
    IF v_period_count<>12 THEN
        RAISE EXCEPTION 'Fiscal-year finalization did not leave all 12 monthly periods closed';
    END IF;
    SELECT pg_catalog.count(*)::integer INTO v_item_count
      FROM public.accounting_fiscal_year_close_items
     WHERE close_run_id=v_run_id AND journal_line_id IS NOT NULL;
    IF v_item_count<>3 THEN
        RAISE EXCEPTION 'Fiscal-year closing snapshot was not linked to all three posted journal lines';
    END IF;
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l ON l.church_id=j.church_id AND l.journal_id=j.id
          JOIN public.accounting_accounts a ON a.church_id=l.church_id AND a.id=l.account_id
         WHERE j.church_id=v_church_id
           AND j.journal_date BETWEEN DATE '2025-01-01' AND DATE '2025-12-31'
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id,l.fund_id
        HAVING pg_catalog.sum(l.debit_amount-l.credit_amount)<>0
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization left a nonzero income/expense balance';
    END IF;
    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id AND action='fund_net_asset_mapping_updated'
           AND entity_type='fund_net_asset_mapping'
           AND actor_user_id='30000000-0000-4000-8000-000000000101'::uuid)<>1 THEN
        RAISE EXCEPTION 'Expected one audited fund net-asset mapping change';
    END IF;
    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id AND entity_id=v_run_id
           AND action='fiscal_year_close_prepared'
           AND entity_type='fiscal_year_close'
           AND actor_user_id='30000000-0000-4000-8000-000000000101'::uuid)<>1 THEN
        RAISE EXCEPTION 'Expected one fiscal-year preparation audit record';
    END IF;
    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id AND entity_id=v_run_id
           AND action='fiscal_year_closed'
           AND entity_type='fiscal_year_close'
           AND actor_user_id='30000000-0000-4000-8000-000000000102'::uuid)<>1 THEN
        RAISE EXCEPTION 'Expected one independently finalized fiscal-year audit record';
    END IF;
    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND entity_id=(SELECT final_period_id FROM public.accounting_fiscal_year_close_runs WHERE id=v_run_id)
           AND action='accounting_period_closed'
           AND entity_type='accounting_period'
           AND actor_user_id='30000000-0000-4000-8000-000000000102'::uuid)<>1 THEN
        RAISE EXCEPTION 'Expected the fiscal-year final month close to be audited by the independent finalizer';
    END IF;
END;
$fiscal_year_close_postconditions$;


-- Budget workflow acceptance: creator/submitter/reviewer separation, completeness,
-- return/revision/rejection/approval, append-only decisions and no ledger posting.
INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT
    '30000000-0000-4000-8000-000000000201'::uuid,
    '30000000-0000-4000-8000-000000000106'::uuid,
    r.id,
    '30000000-0000-4000-8000-000000000101'::uuid,
    'Disposable Budget Manager role for annual budget workflow acceptance'
FROM public.church_financial_roles r
WHERE r.role_code='budget_manager' AND r.is_active IS TRUE;

INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT
    '30000000-0000-4000-8000-000000000201'::uuid,
    '30000000-0000-4000-8000-000000000107'::uuid,
    r.id,
    '30000000-0000-4000-8000-000000000101'::uuid,
    'Disposable Accountant submitter for Expense Requests V1 acceptance'
FROM public.church_financial_roles r
WHERE r.role_code='accountant' AND r.is_active IS TRUE;

INSERT INTO public.accounting_accounts (
    id,church_id,account_code,account_name,account_type,normal_balance,
    currency_code,is_monetary_account,monetary_account_kind,
    allow_direct_posting,is_active
) VALUES (
    '30000000-0000-4000-8000-000000000407',
    '30000000-0000-4000-8000-000000000201',
    '520100','Budget Workflow Test Expense','expense','debit',
    'UGX',false,NULL,true,true
);

INSERT INTO public.accounting_accounts (
    id,church_id,account_code,account_name,account_type,normal_balance,
    currency_code,is_monetary_account,monetary_account_kind,
    allow_direct_posting,is_active
) VALUES (
    '30000000-0000-4000-8000-000000000408',
    '30000000-0000-4000-8000-000000000202',
    '520200','Other Church Expense','expense','debit',
    'UGX',false,NULL,true,true
);

CREATE TEMP TABLE bm_accounting_budget_test_state (
    budget_one uuid NOT NULL,
    budget_two uuid,
    budget_three uuid,
    line_one uuid NOT NULL,
    journal_count_before bigint NOT NULL
) ON COMMIT DROP;
GRANT SELECT,INSERT,UPDATE ON pg_temp.bm_accounting_budget_test_state TO authenticated;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $budget_fixture_permissions$
BEGIN
    IF NOT public.has_church_financial_permission(
        '30000000-0000-4000-8000-000000000201'::uuid,
        'accounting.budgets.manage'
    ) THEN
        RAISE EXCEPTION 'Finance Administrator fixture lost budget-manage permission';
    END IF;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
    IF NOT public.has_church_financial_permission(
        '30000000-0000-4000-8000-000000000201'::uuid,
        'accounting.budgets.manage'
    ) OR NOT public.has_church_financial_permission(
        '30000000-0000-4000-8000-000000000201'::uuid,
        'accounting.budgets.submit'
    ) OR public.has_church_financial_permission(
        '30000000-0000-4000-8000-000000000201'::uuid,
        'accounting.budgets.approve'
    ) THEN
        RAISE EXCEPTION 'Budget Manager role must manage/submit but must not approve budgets';
    END IF;
END;
$budget_fixture_permissions$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $budget_create_and_incomplete_guard$
DECLARE
    v_budget_id uuid;
    v_denied boolean:=false;
    v_message text;
    v_journal_count bigint;
BEGIN
    SELECT pg_catalog.count(*) INTO v_journal_count
      FROM public.accounting_journals
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid;
    v_budget_id:=public.accounting_create_budget(
        '30000000-0000-4000-8000-000000000201'::uuid,
        'FY2025 Budget Workflow Acceptance',
        DATE '2025-01-01'
    );
    INSERT INTO pg_temp.bm_accounting_budget_test_state(
        budget_one,line_one,journal_count_before
    ) VALUES (
        v_budget_id,'00000000-0000-0000-0000-000000000000'::uuid,v_journal_count
    );
    BEGIN
        PERFORM public.accounting_create_budget(
            '30000000-0000-4000-8000-000000000201'::uuid,
            'Duplicate FY2025 Budget',DATE '2025-01-01'
        );
    EXCEPTION WHEN unique_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'A second initial budget was created for the same church/fiscal year';
    END IF;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
    BEGIN
        PERFORM public.accounting_submit_budget(v_budget_id);
    EXCEPTION WHEN check_violation THEN
        v_denied:=true;
        GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
    END;
    IF NOT v_denied OR v_message NOT LIKE '%at least one line%' THEN
        RAISE EXCEPTION 'An empty budget unexpectedly passed submission completeness checks';
    END IF;
END;
$budget_create_and_incomplete_guard$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $budget_line_and_allocation_fixture$
DECLARE
    v_budget_id uuid;
    v_line_id uuid;
    v_period record;
    v_months integer:=0;
    v_denied boolean:=false;
    v_message text;
    v_jan_id uuid;
    v_allocation_id uuid;
    v_allocation_count integer;
BEGIN
    SELECT budget_one INTO v_budget_id FROM pg_temp.bm_accounting_budget_test_state;
    BEGIN
        PERFORM public.accounting_save_budget_line(
            v_budget_id,NULL,1,
            '30000000-0000-4000-8000-000000000401'::uuid,
            '30000000-0000-4000-8000-000000000601'::uuid,
            NULL,'An asset account must not be used as a budget line'
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Budget line accepted a bank/asset account instead of an income or expense account';
    END IF;
    v_line_id:=public.accounting_save_budget_line(
        v_budget_id,NULL,1,
        '30000000-0000-4000-8000-000000000407'::uuid,
        '30000000-0000-4000-8000-000000000601'::uuid,
        NULL,'Community programme operating expenses'
    );
    UPDATE pg_temp.bm_accounting_budget_test_state SET line_one=v_line_id;
    v_jan_id:='30000000-0000-4000-8000-000000000501'::uuid;
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_set_budget_allocation(v_line_id,v_jan_id,100000.50);
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'UGX budget allocation accepted fractional precision';
    END IF;
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_set_budget_allocation(v_line_id,v_jan_id,-1);
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Budget allocation accepted a negative amount';
    END IF;
    FOR v_period IN
        SELECT p.id,p.start_date
          FROM public.accounting_periods p
         WHERE p.church_id='30000000-0000-4000-8000-000000000201'::uuid
           AND p.period_type='monthly'
           AND p.start_date>=DATE '2025-01-01'
           AND p.end_date<=DATE '2025-12-31'
         ORDER BY p.start_date
    LOOP
        v_allocation_id:=public.accounting_set_budget_allocation(v_line_id,v_period.id,100000);
        v_months:=v_months+1;
        IF v_period.start_date=DATE '2025-01-01' THEN
            IF v_allocation_id IS NULL THEN RAISE EXCEPTION 'January allocation was not saved'; END IF;
        END IF;
    END LOOP;
    SELECT pg_catalog.count(*)::integer INTO v_allocation_count
      FROM public.accounting_budget_allocations
     WHERE budget_id=v_budget_id AND budget_line_id=v_line_id;
    IF v_months<>12 OR v_allocation_count<>12 THEN
        RAISE EXCEPTION 'Budget line requires exactly 12 monthly allocations; loop %, persisted %',v_months,v_allocation_count;
    END IF;
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_set_budget_allocation(v_line_id,v_jan_id,100000.50);
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Budget allocation precision changed unexpectedly after monthly setup';
    END IF;
END;
$budget_line_and_allocation_fixture$;

-- Budget Manager submits; the creator is deliberately also an authorized reviewer.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
DO $budget_submit_and_creator_guard$
DECLARE
    v_budget_id uuid;
    v_denied boolean:=false;
BEGIN
    SELECT budget_one INTO v_budget_id FROM pg_temp.bm_accounting_budget_test_state;
    PERFORM public.accounting_submit_budget(v_budget_id);
    IF (SELECT status FROM public.accounting_budgets WHERE id=v_budget_id) IS DISTINCT FROM 'submitted' THEN
        RAISE EXCEPTION 'Complete budget did not enter submitted state';
    END IF;
    BEGIN
        UPDATE public.accounting_budgets SET status='approved' WHERE id=v_budget_id;
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Budget Manager bypassed the secure workflow with direct table UPDATE';
    END IF;
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_approve_budget(v_budget_id);
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Budget Manager unexpectedly approved a budget without approval permission';
    END IF;
END;
$budget_submit_and_creator_guard$;

-- Original creator attempts all three review transitions despite Finance Admin
-- and Financial Approver roles; the row-level trigger must block each attempt.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $budget_creator_review_guard$
DECLARE
    v_budget_id uuid;
    v_approve_denied boolean:=false;
    v_return_denied boolean:=false;
    v_reject_denied boolean:=false;
BEGIN
    SELECT budget_one INTO v_budget_id FROM pg_temp.bm_accounting_budget_test_state;
    BEGIN PERFORM public.accounting_approve_budget(v_budget_id);
    EXCEPTION WHEN insufficient_privilege THEN v_approve_denied:=true; END;
    BEGIN PERFORM public.accounting_return_budget(v_budget_id,'Creator cannot return own submitted budget');
    EXCEPTION WHEN insufficient_privilege THEN v_return_denied:=true; END;
    BEGIN PERFORM public.accounting_reject_budget(v_budget_id,'Creator cannot reject own submitted budget');
    EXCEPTION WHEN insufficient_privilege THEN v_reject_denied:=true; END;
    IF NOT v_approve_denied OR NOT v_return_denied OR NOT v_reject_denied THEN
        RAISE EXCEPTION 'Original budget creator bypassed independent approval/return/rejection separation';
    END IF;
    IF (SELECT status FROM public.accounting_budgets WHERE id=v_budget_id) IS DISTINCT FROM 'submitted' THEN
        RAISE EXCEPTION 'Rejected creator attempts changed the submitted budget state';
    END IF;
END;
$budget_creator_review_guard$;

-- The submitter is not an approver and cannot review their own submission.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
DO $budget_submitter_review_guard$
DECLARE
    v_budget_id uuid;
    v_denied boolean:=false;
BEGIN
    SELECT budget_one INTO v_budget_id FROM pg_temp.bm_accounting_budget_test_state;
    BEGIN PERFORM public.accounting_return_budget(v_budget_id,'Submitter cannot return own budget');
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true; END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Budget submitter unexpectedly reviewed their own submission'; END IF;
END;
$budget_submitter_review_guard$;

-- Independent Financial Approver returns the budget for correction.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $budget_return_review$
DECLARE
    v_budget_id uuid;
    v_denied boolean:=false;
BEGIN
    SELECT budget_one INTO v_budget_id FROM pg_temp.bm_accounting_budget_test_state;
    BEGIN PERFORM public.accounting_return_budget(v_budget_id,'short');
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true; END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Budget return accepted a reason shorter than ten characters'; END IF;
    PERFORM public.accounting_return_budget(v_budget_id,'Please revise the monthly allocations before approval.');
    IF (SELECT status FROM public.accounting_budgets WHERE id=v_budget_id) IS DISTINCT FROM 'returned' THEN
        RAISE EXCEPTION 'Independent reviewer did not return the budget for correction';
    END IF;
END;
$budget_return_review$;

-- Budget Manager corrects January, resubmits; independent reviewer approves.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
DO $budget_resubmit$
DECLARE
    v_budget_id uuid;
    v_line_id uuid;
BEGIN
    SELECT budget_one,line_one INTO v_budget_id,v_line_id FROM pg_temp.bm_accounting_budget_test_state;
    PERFORM public.accounting_set_budget_allocation(
        v_line_id,'30000000-0000-4000-8000-000000000501'::uuid,110000
    );
    PERFORM public.accounting_submit_budget(v_budget_id);
END;
$budget_resubmit$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $budget_first_approval$
DECLARE
    v_budget_id uuid;
    v_denied boolean:=false;
    v_approved_by uuid;
BEGIN
    SELECT budget_one INTO v_budget_id FROM pg_temp.bm_accounting_budget_test_state;
    PERFORM public.accounting_approve_budget(v_budget_id);
    SELECT approved_by INTO v_approved_by FROM public.accounting_budgets WHERE id=v_budget_id;
    IF v_approved_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Budget approval did not record the independent Financial Approver';
    END IF;
    BEGIN PERFORM public.accounting_approve_budget(v_budget_id);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN v_denied:=true; END;
    IF NOT v_denied THEN RAISE EXCEPTION 'An already approved budget was approved a second time'; END IF;
END;
$budget_first_approval$;

-- Create a new revision from the approved version, then reject it independently.
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $budget_revision_two$
DECLARE
    v_budget_id uuid;
    v_source_id uuid;
    v_line_id uuid;
    v_line_count integer;
    v_allocation_count integer;
BEGIN
    SELECT budget_one INTO v_source_id FROM pg_temp.bm_accounting_budget_test_state;
    v_budget_id:=public.accounting_create_budget_revision(v_source_id,'FY2025 Budget Revision Two');
    SELECT pg_catalog.count(*)::integer INTO v_line_count FROM public.accounting_budget_lines WHERE budget_id=v_budget_id;
    SELECT pg_catalog.count(*)::integer INTO v_allocation_count FROM public.accounting_budget_allocations WHERE budget_id=v_budget_id;
    IF v_line_count<>1 OR v_allocation_count<>12 THEN
        RAISE EXCEPTION 'Budget revision did not preserve the source line and all twelve monthly allocations';
    END IF;
    UPDATE pg_temp.bm_accounting_budget_test_state SET budget_two=v_budget_id;
END;
$budget_revision_two$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
DO $budget_revision_two_submit$
DECLARE v_budget_id uuid;
BEGIN
    SELECT budget_two INTO v_budget_id FROM pg_temp.bm_accounting_budget_test_state WHERE budget_two IS NOT NULL LIMIT 1;
    PERFORM public.accounting_submit_budget(v_budget_id);
END;
$budget_revision_two_submit$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $budget_revision_two_reject$
DECLARE
    v_budget_id uuid;
BEGIN
    SELECT budget_two INTO v_budget_id FROM pg_temp.bm_accounting_budget_test_state WHERE budget_two IS NOT NULL LIMIT 1;
    PERFORM public.accounting_reject_budget(v_budget_id,'Revision two does not meet the approved programme priorities.');
    IF (SELECT status FROM public.accounting_budgets WHERE id=v_budget_id) IS DISTINCT FROM 'rejected' THEN
        RAISE EXCEPTION 'Independent rejection did not mark revision two as rejected';
    END IF;
END;
$budget_revision_two_reject$;

-- Latest rejected version can be revised; approving the new version supersedes the old approval.
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $budget_revision_three$
DECLARE
    v_source_id uuid;
    v_budget_id uuid;
    v_line_count integer;
    v_allocation_count integer;
BEGIN
    SELECT budget_two INTO v_source_id FROM pg_temp.bm_accounting_budget_test_state WHERE budget_two IS NOT NULL LIMIT 1;
    v_budget_id:=public.accounting_create_budget_revision(v_source_id,'FY2025 Budget Revision Three');
    SELECT pg_catalog.count(*)::integer INTO v_line_count FROM public.accounting_budget_lines WHERE budget_id=v_budget_id;
    SELECT pg_catalog.count(*)::integer INTO v_allocation_count FROM public.accounting_budget_allocations WHERE budget_id=v_budget_id;
    IF v_line_count<>1 OR v_allocation_count<>12 THEN
        RAISE EXCEPTION 'Revision three did not copy the rejected revision line and allocations';
    END IF;
    UPDATE pg_temp.bm_accounting_budget_test_state SET budget_three=v_budget_id;
END;
$budget_revision_three$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
DO $budget_revision_three_submit$
DECLARE v_budget_id uuid;
BEGIN
    SELECT budget_three INTO v_budget_id FROM pg_temp.bm_accounting_budget_test_state;
    PERFORM public.accounting_submit_budget(v_budget_id);
END;
$budget_revision_three_submit$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $budget_revision_three_approval$
DECLARE
    v_budget_one uuid;
    v_budget_two uuid;
    v_budget_three uuid;
    v_budgeted_total numeric;
    v_actual_total numeric;
    v_status_one text;
    v_status_two text;
    v_status_three text;
    v_journal_count bigint;
    v_journal_count_before bigint;
BEGIN
    SELECT budget_one,budget_two,budget_three,journal_count_before
      INTO v_budget_one,v_budget_two,v_budget_three,v_journal_count_before
      FROM pg_temp.bm_accounting_budget_test_state LIMIT 1;
    PERFORM public.accounting_approve_budget(v_budget_three);
    SELECT status INTO v_status_one FROM public.accounting_budgets WHERE id=v_budget_one;
    SELECT status INTO v_status_two FROM public.accounting_budgets WHERE id=v_budget_two;
    SELECT status INTO v_status_three FROM public.accounting_budgets WHERE id=v_budget_three;
    IF v_status_one<>'superseded' OR v_status_two<>'rejected' OR v_status_three<>'approved' THEN
        RAISE EXCEPTION 'Budget version chain did not retain superseded/rejected/current-approved states';
    END IF;
    SELECT COALESCE(pg_catalog.sum(budgeted_amount),0),
           COALESCE(pg_catalog.sum(actual_amount),0)
      INTO v_budgeted_total,v_actual_total
      FROM public.accounting_budget_vs_actual(v_budget_three,NULL);
    IF v_budgeted_total<>1210000 OR v_actual_total<>0 THEN
        RAISE EXCEPTION 'Approved budget vs actual returned unexpected annual totals: budget %, actual %',v_budgeted_total,v_actual_total;
    END IF;
    SELECT pg_catalog.count(*) INTO v_journal_count
      FROM public.accounting_journals
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid;
    IF v_journal_count<>v_journal_count_before THEN
        RAISE EXCEPTION 'Budget preparation/review/approval unexpectedly created accounting journals';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.accounting_journal_lines
        WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
          AND account_id='30000000-0000-4000-8000-000000000407'::uuid
    ) THEN
        RAISE EXCEPTION 'Budget approval unexpectedly posted expense ledger activity';
    END IF;
END;
$budget_revision_three_approval$;

RESET ROLE;

DO $budget_workflow_postconditions$
DECLARE
    v_budget_one uuid;
    v_budget_two uuid;
    v_budget_three uuid;
    v_approval_count integer;
    v_submitted_count integer;
    v_returned_count integer;
    v_rejected_count integer;
    v_approved_count integer;
    v_superseded_count integer;
    v_audit_submitted integer;
    v_audit_returned integer;
    v_audit_rejected integer;
    v_audit_approved integer;
    v_audit_superseded integer;
BEGIN
    SELECT budget_one,budget_two,budget_three
      INTO v_budget_one,v_budget_two,v_budget_three
      FROM pg_temp.bm_accounting_budget_test_state LIMIT 1;
    SELECT pg_catalog.count(*)::integer,
           pg_catalog.count(*) FILTER (WHERE action='submitted')::integer,
           pg_catalog.count(*) FILTER (WHERE action='returned')::integer,
           pg_catalog.count(*) FILTER (WHERE action='rejected')::integer,
           pg_catalog.count(*) FILTER (WHERE action='approved')::integer,
           pg_catalog.count(*) FILTER (WHERE action='superseded')::integer
      INTO v_approval_count,v_submitted_count,v_returned_count,v_rejected_count,
           v_approved_count,v_superseded_count
      FROM public.accounting_budget_approvals
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND budget_id IN (v_budget_one,v_budget_two,v_budget_three);
    IF v_approval_count<>9 OR v_submitted_count<>4 OR v_returned_count<>1
       OR v_rejected_count<>1 OR v_approved_count<>2 OR v_superseded_count<>1 THEN
        RAISE EXCEPTION 'Budget approval decision history is incomplete or duplicated';
    END IF;
    SELECT
        (SELECT pg_catalog.count(*)::integer FROM public.accounting_audit_log WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid AND entity_type='budget' AND action='budget_submitted' AND entity_id IN (v_budget_one,v_budget_two,v_budget_three)),
        (SELECT pg_catalog.count(*)::integer FROM public.accounting_audit_log WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid AND entity_type='budget' AND action='budget_returned' AND entity_id=v_budget_one),
        (SELECT pg_catalog.count(*)::integer FROM public.accounting_audit_log WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid AND entity_type='budget' AND action='budget_rejected' AND entity_id=v_budget_two),
        (SELECT pg_catalog.count(*)::integer FROM public.accounting_audit_log WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid AND entity_type='budget' AND action='budget_approved' AND entity_id IN (v_budget_one,v_budget_three)),
        (SELECT pg_catalog.count(*)::integer FROM public.accounting_audit_log WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid AND entity_type='budget' AND action='budget_superseded' AND entity_id=v_budget_one)
      INTO v_audit_submitted,v_audit_returned,v_audit_rejected,v_audit_approved,v_audit_superseded;
    IF v_audit_submitted<>4 OR v_audit_returned<>1 OR v_audit_rejected<>1
       OR v_audit_approved<>2 OR v_audit_superseded<>1 THEN
        RAISE EXCEPTION 'Budget lifecycle audit log did not match the immutable decision history';
    END IF;
    IF (SELECT created_by FROM public.accounting_budgets WHERE id=v_budget_one)
       IS DISTINCT FROM '30000000-0000-4000-8000-000000000101'::uuid
       OR (SELECT submitted_by FROM public.accounting_budgets WHERE id=v_budget_one)
       IS DISTINCT FROM '30000000-0000-4000-8000-000000000106'::uuid
       OR (SELECT approved_by FROM public.accounting_budgets WHERE id=v_budget_three)
       IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Budget creator/submitter/approver identities were not preserved';
    END IF;
END;
$budget_workflow_postconditions$;



-- ============================================================================
-- Expense Requests V1 runtime acceptance (same disposable transaction).
-- Approval is not payment or posting. UGX and USD exercise ISO precision and
-- approved native-to-functional currency snapshots.
-- ============================================================================
DO $expense_usd_catalog_preflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_currency_catalog
        WHERE currency_code='USD' AND is_current IS TRUE AND is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'USD must be current and platform-supported for Expense Requests V1 currency acceptance.';
    END IF;
END;
$expense_usd_catalog_preflight$;

-- Expense accounts are nominal ledger accounts and remain denominated in the
-- church functional currency. The request retains USD as its native source
-- currency and carries a server-calculated UGX functional-currency snapshot.

-- Approved rate fixture: the approver differs from the rate creator.
INSERT INTO public.accounting_exchange_rates (
    id,church_id,base_currency,quote_currency,effective_date,rate_type,rate_value,
    rate_source,source_reference,revision_no,status,created_by
) VALUES (
    '30000000-0000-4000-8000-000000000701',
    '30000000-0000-4000-8000-000000000201',
    'USD','UGX',DATE '2025-01-01','spot',3600.5,
    'Disposable Expense Request acceptance','EXPENSE-RATE-2025-01',1,'draft',
    '30000000-0000-4000-8000-000000000101'
);

UPDATE public.accounting_exchange_rates
   SET status='approved',
       approved_by='30000000-0000-4000-8000-000000000104',
       approved_at=pg_catalog.clock_timestamp()
 WHERE church_id='30000000-0000-4000-8000-000000000201'
   AND id='30000000-0000-4000-8000-000000000701';

CREATE TEMP TABLE bm_accounting_expense_test_state (
    ugx_request_id uuid,
    usd_request_id uuid,
    rejected_request_id uuid,
    journal_count_before bigint NOT NULL
) ON COMMIT DROP;
GRANT SELECT,INSERT,UPDATE ON pg_temp.bm_accounting_expense_test_state TO authenticated;

INSERT INTO pg_temp.bm_accounting_expense_test_state(journal_count_before)
SELECT pg_catalog.count(*) FROM public.accounting_journals
WHERE church_id='30000000-0000-4000-8000-000000000201';

-- Role matrix: install JWT claims before each DO statement. The shared
-- permission helper and auth.uid() are STABLE within a SQL statement, so
-- changing request claims inside the DO block itself is too late for evaluation.
SET LOCAL ROLE authenticated;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000107',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000107","role":"authenticated"}',true);
DO $expense_accountant_permissions$
BEGIN
    IF NOT public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.create')
       OR NOT public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.submit')
       OR public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.approve') THEN
        RAISE EXCEPTION 'Accountant Expense Requests permissions must allow prepare/submit but not approve.';
    END IF;
END;
$expense_accountant_permissions$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $expense_approver_permissions$
BEGIN
    IF NOT public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.approve')
       OR public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.create') THEN
        RAISE EXCEPTION 'Financial Approver must approve but not prepare Expense Requests.';
    END IF;
END;
$expense_approver_permissions$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000106',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000106","role":"authenticated"}',true);
DO $expense_budget_manager_permissions$
BEGIN
    IF NOT public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.read')
       OR public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.create')
       OR public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.submit')
       OR public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.approve') THEN
        RAISE EXCEPTION 'Budget Manager must remain read-only for Expense Requests.';
    END IF;
END;
$expense_budget_manager_permissions$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000108',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000108","role":"authenticated"}',true);
DO $expense_viewer_permissions$
DECLARE
    v_uid uuid;
    v_jwt jsonb;
    v_roles text;
    v_read boolean;
    v_create boolean;
    v_submit boolean;
    v_approve boolean;
BEGIN
    v_uid:=auth.uid();
    v_jwt:=auth.jwt();
    SELECT pg_catalog.string_agg(DISTINCT r.role_code, ',' ORDER BY r.role_code)
      INTO v_roles
      FROM public.church_financial_user_roles ur
      JOIN public.church_financial_roles r ON r.id=ur.role_id
     WHERE ur.church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND ur.user_id=v_uid
       AND ur.revoked_at IS NULL;
    v_read:=public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.read');
    v_create:=public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.create');
    v_submit:=public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.submit');
    v_approve:=public.has_church_financial_permission('30000000-0000-4000-8000-000000000201'::uuid,'accounting.expenses.approve');
    RAISE NOTICE 'Expense Viewer runtime identity: auth.uid=%, jwt.sub=%, roles=%, read=%, create=%, setting.sub=%, setting.claims=%',
        v_uid,v_jwt->>'sub',v_roles,v_read,v_create,
        pg_catalog.current_setting('request.jwt.claim.sub',true),
        pg_catalog.current_setting('request.jwt.claims',true);
    IF NOT v_read THEN
        RAISE EXCEPTION 'Financial Viewer is missing effective accounting.expenses.read permission.';
    END IF;
    IF v_create OR v_submit OR v_approve THEN
        RAISE EXCEPTION 'Financial Viewer unexpectedly has a write or review permission (create %, submit %, approve %).',v_create,v_submit,v_approve;
    END IF;
END;
$expense_viewer_permissions$;

-- The browser-facing authenticated role must be SELECT-only on both tables.
-- Test INSERT/UPDATE/DELETE privileges directly; lifecycle writes must use RPCs.
DO $expense_direct_table_write_denial$
DECLARE
    v_denied boolean;
BEGIN
    v_denied:=false;
    BEGIN
        INSERT INTO public.accounting_expense_requests(id)
        SELECT pg_catalog.gen_random_uuid() WHERE false;
        RAISE EXCEPTION 'Direct INSERT into accounting_expense_requests unexpectedly succeeded.';
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Expense request table unexpectedly granted direct INSERT.'; END IF;

    v_denied:=false;
    BEGIN
        UPDATE public.accounting_expense_requests SET description='Unauthorized update' WHERE false;
        RAISE EXCEPTION 'Direct UPDATE on accounting_expense_requests unexpectedly succeeded.';
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Expense request table unexpectedly granted direct UPDATE.'; END IF;

    v_denied:=false;
    BEGIN
        DELETE FROM public.accounting_expense_requests WHERE false;
        RAISE EXCEPTION 'Direct DELETE from accounting_expense_requests unexpectedly succeeded.';
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Expense request table unexpectedly granted direct DELETE.'; END IF;

    v_denied:=false;
    BEGIN
        INSERT INTO public.accounting_expense_request_decisions(id)
        SELECT pg_catalog.gen_random_uuid() WHERE false;
        RAISE EXCEPTION 'Direct INSERT into accounting_expense_request_decisions unexpectedly succeeded.';
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Expense decision table unexpectedly granted direct INSERT.'; END IF;

    v_denied:=false;
    BEGIN
        UPDATE public.accounting_expense_request_decisions SET reason='Unauthorized update' WHERE false;
        RAISE EXCEPTION 'Direct UPDATE on accounting_expense_request_decisions unexpectedly succeeded.';
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Expense decision table unexpectedly granted direct UPDATE.'; END IF;

    v_denied:=false;
    BEGIN
        DELETE FROM public.accounting_expense_request_decisions WHERE false;
        RAISE EXCEPTION 'Direct DELETE from accounting_expense_request_decisions unexpectedly succeeded.';
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Expense decision table unexpectedly granted direct DELETE.'; END IF;
END;
$expense_direct_table_write_denial$;

-- Finance Administrator creates a UGX request. Fractional UGX and invalid
-- expense-account references are rejected by the server-side validator.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $expense_create_validation$
DECLARE
    v_request_id uuid;
    v_denied boolean;
BEGIN
    v_request_id:=public.accounting_create_expense_request(
        '30000000-0000-4000-8000-000000000201'::uuid,
        DATE '2025-01-15','Local supplier','Repair of church sound equipment',
        100000,'UGX',
        '30000000-0000-4000-8000-000000000407'::uuid,
        '30000000-0000-4000-8000-000000000601'::uuid,NULL
    );
    UPDATE pg_temp.bm_accounting_expense_test_state SET ugx_request_id=v_request_id;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_expense_request(
            '30000000-0000-4000-8000-000000000201'::uuid,
            DATE '2025-01-15','Bad amount','Fractional UGX should be blocked',
            1000.5,'UGX',
            '30000000-0000-4000-8000-000000000407'::uuid,
            '30000000-0000-4000-8000-000000000601'::uuid,NULL
        );
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Fractional UGX expense amount was accepted.'; END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_expense_request(
            '30000000-0000-4000-8000-000000000201'::uuid,
            DATE '2025-01-15','Bad account','Asset account cannot be an expense account',
            1000,'UGX',
            '30000000-0000-4000-8000-000000000401'::uuid,
            '30000000-0000-4000-8000-000000000601'::uuid,NULL
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Asset account was accepted as an expense account.'; END IF;

    -- Valid-looking resources owned by Church B must not be usable by Church A.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_expense_request(
            '30000000-0000-4000-8000-000000000201'::uuid,
            DATE '2025-01-15','Cross-church account','Other church expense account must be blocked',
            1000,'UGX',
            '30000000-0000-4000-8000-000000000408'::uuid,
            '30000000-0000-4000-8000-000000000601'::uuid,NULL
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Cross-church expense account was accepted.'; END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_expense_request(
            '30000000-0000-4000-8000-000000000201'::uuid,
            DATE '2025-01-15','Cross-church fund','Other church fund must be blocked',
            1000,'UGX',
            '30000000-0000-4000-8000-000000000407'::uuid,
            '30000000-0000-4000-8000-000000000602'::uuid,NULL
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Cross-church expense fund was accepted.'; END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_expense_request(
            '30000000-0000-4000-8000-000000000201'::uuid,
            DATE '2025-01-15','Cross-church department','Other church department must be blocked',
            1000,'UGX',
            '30000000-0000-4000-8000-000000000407'::uuid,
            '30000000-0000-4000-8000-000000000601'::uuid,
            '30000000-0000-4000-8000-000000000702'::uuid
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Cross-church expense department was accepted.'; END IF;
END;
$expense_create_validation$;

-- Accountant submits the Finance Administrator's request, creating a distinct
-- submitter identity, and also prepares/submits a USD request.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000107',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000107","role":"authenticated"}',true);
DO $expense_submit_native_currency$
DECLARE
    v_ugx_request uuid;
    v_usd_request uuid;
    v_amount numeric;
    v_functional numeric;
    v_rate numeric;
    v_currency text;
    v_rate_id uuid;
    v_denied boolean;
BEGIN
    SELECT ugx_request_id INTO v_ugx_request FROM pg_temp.bm_accounting_expense_test_state;
    PERFORM public.accounting_submit_expense_request(v_ugx_request);

    v_usd_request:=public.accounting_create_expense_request(
        '30000000-0000-4000-8000-000000000201'::uuid,
        DATE '2025-01-15','USD supplier','Replacement audio mixer cable',
        1.23,'USD',
        '30000000-0000-4000-8000-000000000407'::uuid,
        '30000000-0000-4000-8000-000000000601'::uuid,NULL
    );
    UPDATE pg_temp.bm_accounting_expense_test_state SET usd_request_id=v_usd_request;
    PERFORM public.accounting_submit_expense_request(v_usd_request);

    SELECT amount,functional_amount,exchange_rate,functional_currency,exchange_rate_id
      INTO v_amount,v_functional,v_rate,v_currency,v_rate_id
      FROM public.accounting_expense_requests WHERE id=v_usd_request;
    IF v_amount<>1.23 OR v_functional<>4429 OR v_rate<>3600.5
       OR v_currency<>'UGX'
       OR v_rate_id IS DISTINCT FROM '30000000-0000-4000-8000-000000000701'::uuid THEN
        RAISE EXCEPTION 'USD expense native amount/approved FX snapshot/functional amount mismatch: native %, functional %, rate %, currency %, rate id %',
            v_amount,v_functional,v_rate,v_currency,v_rate_id;
    END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_expense_request(
            '30000000-0000-4000-8000-000000000201'::uuid,
            DATE '2025-01-15','Bad precision','USD amount beyond ISO precision',
            1.234,'USD',
            '30000000-0000-4000-8000-000000000407'::uuid,
            '30000000-0000-4000-8000-000000000601'::uuid,NULL
        );
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'USD precision beyond two decimal places was accepted.'; END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_approve_expense_request(v_ugx_request);
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Accountant unexpectedly approved an expense request.'; END IF;
END;
$expense_submit_native_currency$;

-- A newly approved rate effective before the expense date must not silently
-- rewrite a submitted request's snapshot. Approval must fail closed and the
-- reviewer must return the request for a fresh creator update/resubmission.
RESET ROLE;

INSERT INTO public.accounting_exchange_rates (
    id,church_id,base_currency,quote_currency,effective_date,rate_type,rate_value,
    rate_source,source_reference,revision_no,status,created_by
) VALUES (
    '30000000-0000-4000-8000-000000000703',
    '30000000-0000-4000-8000-000000000201',
    'USD','UGX',DATE '2025-01-10','spot',3650,
    'Disposable Expense Request acceptance','EXPENSE-RATE-2025-01-10',1,'draft',
    '30000000-0000-4000-8000-000000000101'
);

UPDATE public.accounting_exchange_rates
   SET status='approved',
       approved_by='30000000-0000-4000-8000-000000000104',
       approved_at=pg_catalog.clock_timestamp()
 WHERE church_id='30000000-0000-4000-8000-000000000201'
   AND id='30000000-0000-4000-8000-000000000703';

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $expense_fx_snapshot_stale_guard$
DECLARE
    v_usd_id uuid;
    v_denied boolean:=false;
    v_functional_amount numeric;
    v_rate numeric;
    v_rate_id uuid;
BEGIN
    SELECT usd_request_id INTO v_usd_id FROM pg_temp.bm_accounting_expense_test_state;
    BEGIN
        PERFORM public.accounting_approve_expense_request(v_usd_id);
    EXCEPTION WHEN serialization_failure THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Submitted USD expense was approved after a newer approved effective-date FX rate changed its snapshot.';
    END IF;

    SELECT functional_amount,exchange_rate,exchange_rate_id
      INTO v_functional_amount,v_rate,v_rate_id
      FROM public.accounting_expense_requests WHERE id=v_usd_id;
    IF (SELECT status FROM public.accounting_expense_requests WHERE id=v_usd_id)<>'submitted'
       OR v_functional_amount<>4429 OR v_rate<>3600.5
       OR v_rate_id IS DISTINCT FROM '30000000-0000-4000-8000-000000000701'::uuid THEN
        RAISE EXCEPTION 'Stale FX approval attempt mutated the submitted request snapshot or status.';
    END IF;

    PERFORM public.accounting_return_expense_request(
        v_usd_id,'A newer approved spot rate exists; refresh this claim before approval.'
    );
END;
$expense_fx_snapshot_stale_guard$;

-- The creator holds both Finance Administrator and Financial Approver, but
-- the database must still reject creator self-review.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $expense_creator_checker_guard$
DECLARE v_request_id uuid; v_denied boolean:=false;
BEGIN
    SELECT ugx_request_id INTO v_request_id FROM pg_temp.bm_accounting_expense_test_state;
    BEGIN
        PERFORM public.accounting_approve_expense_request(v_request_id);
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Original Finance Administrator creator approved their own expense request.'; END IF;
END;
$expense_creator_checker_guard$;

-- Independent Financial Approver rejects short reasons, returns the request,
-- and the creator can correct it before Accountant resubmits it.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $expense_return_reason$
DECLARE v_request_id uuid; v_denied boolean:=false;
BEGIN
    SELECT ugx_request_id INTO v_request_id FROM pg_temp.bm_accounting_expense_test_state;
    BEGIN
        PERFORM public.accounting_return_expense_request(v_request_id,'short');
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Short expense review reason was accepted.'; END IF;
    PERFORM public.accounting_return_expense_request(v_request_id,'Please correct the supplier description and attach the receipt reference');
END;
$expense_return_reason$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $expense_returned_edit$
DECLARE v_request_id uuid;
BEGIN
    SELECT ugx_request_id INTO v_request_id FROM pg_temp.bm_accounting_expense_test_state;
    PERFORM public.accounting_update_expense_request(
        v_request_id,DATE '2025-01-15','Local supplier','Repair and testing of church sound equipment',
        110000,'UGX','30000000-0000-4000-8000-000000000407'::uuid,
        '30000000-0000-4000-8000-000000000601'::uuid,NULL
    );
END;
$expense_returned_edit$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000107',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000107","role":"authenticated"}',true);
DO $expense_resubmit$
DECLARE
    v_request_id uuid;
    v_usd_id uuid;
    v_functional_amount numeric;
    v_rate numeric;
    v_rate_id uuid;
BEGIN
    SELECT ugx_request_id,usd_request_id
      INTO v_request_id,v_usd_id
      FROM pg_temp.bm_accounting_expense_test_state;
    PERFORM public.accounting_submit_expense_request(v_request_id);

    PERFORM public.accounting_update_expense_request(
        v_usd_id,DATE '2025-01-15','USD supplier','Replacement audio mixer cable - refreshed FX snapshot',
        1.23,'USD','30000000-0000-4000-8000-000000000407'::uuid,
        '30000000-0000-4000-8000-000000000601'::uuid,NULL
    );
    PERFORM public.accounting_submit_expense_request(v_usd_id);

    SELECT functional_amount,exchange_rate,exchange_rate_id
      INTO v_functional_amount,v_rate,v_rate_id
      FROM public.accounting_expense_requests WHERE id=v_usd_id;
    IF v_functional_amount<>4490 OR v_rate<>3650
       OR v_rate_id IS DISTINCT FROM '30000000-0000-4000-8000-000000000703'::uuid THEN
        RAISE EXCEPTION 'Resubmitted USD expense did not receive the current approved FX snapshot.';
    END IF;
END;
$expense_resubmit$;

-- Accountant prepares and submits a separate request that the independent
-- reviewer will reject. The reviewer never receives a preparation capability.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000107',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000107","role":"authenticated"}',true);
DO $expense_prepare_rejection_example$
DECLARE
    v_rejected_id uuid;
BEGIN
    v_rejected_id:=public.accounting_create_expense_request(
        '30000000-0000-4000-8000-000000000201'::uuid,
        DATE '2025-01-16','Local supplier','Replacement of damaged microphone cable',
        25000,'UGX','30000000-0000-4000-8000-000000000407'::uuid,
        '30000000-0000-4000-8000-000000000601'::uuid,NULL
    );
    UPDATE pg_temp.bm_accounting_expense_test_state SET rejected_request_id=v_rejected_id;
    PERFORM public.accounting_submit_expense_request(v_rejected_id);
END;
$expense_prepare_rejection_example$;

-- Reviewer independently approves both approved requests and rejects the
-- separate Accountant-submitted request with a mandatory audit reason.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $expense_approve_and_reject$
DECLARE
    v_request_id uuid;
    v_usd_id uuid;
    v_rejected_id uuid;
BEGIN
    SELECT ugx_request_id,usd_request_id,rejected_request_id
      INTO v_request_id,v_usd_id,v_rejected_id
      FROM pg_temp.bm_accounting_expense_test_state;
    PERFORM public.accounting_approve_expense_request(v_request_id);
    PERFORM public.accounting_approve_expense_request(v_usd_id);

    IF (SELECT status FROM public.accounting_expense_requests WHERE id=v_request_id)<>'approved'
       OR (SELECT approved_by FROM public.accounting_expense_requests WHERE id=v_request_id)
            IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Independent expense approval actor/status was not recorded.';
    END IF;

    PERFORM public.accounting_reject_expense_request(v_rejected_id,'Duplicate request; use the existing approved claim');
    IF (SELECT status FROM public.accounting_expense_requests WHERE id=v_rejected_id)<>'rejected' THEN
        RAISE EXCEPTION 'Expense rejection status was not recorded.';
    END IF;
END;
$expense_approve_and_reject$;

-- Financial Viewer can read same-church requests but cannot see another church.
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000108',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000108","role":"authenticated"}',true);
DO $expense_read_scope_viewer$
DECLARE v_visible integer;
BEGIN
    SELECT pg_catalog.count(*)::integer INTO v_visible
      FROM public.accounting_expense_requests
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid;
    IF v_visible<>3 THEN RAISE EXCEPTION 'Financial Viewer expected three church expense requests, found %.',v_visible; END IF;
END;
$expense_read_scope_viewer$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000103',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
DO $expense_read_scope_cross_church$
DECLARE v_visible integer;
BEGIN
    SELECT pg_catalog.count(*)::integer INTO v_visible
      FROM public.accounting_expense_requests
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid;
    IF v_visible<>0 THEN RAISE EXCEPTION 'Cross-church Financial Approver read Expense Requests from another church.'; END IF;
END;
$expense_read_scope_cross_church$;

RESET ROLE;

DO $expense_postconditions$
DECLARE
    v_ugx uuid;
    v_usd uuid;
    v_rejected uuid;
    v_journal_count_before bigint;
    v_journal_count_after bigint;
    v_decisions integer;
    v_created integer;
    v_updated integer;
    v_submitted integer;
    v_returned integer;
    v_approved integer;
    v_rejected_count integer;
    v_audit_count integer;
BEGIN
    SELECT ugx_request_id,usd_request_id,rejected_request_id,journal_count_before
      INTO v_ugx,v_usd,v_rejected,v_journal_count_before
      FROM pg_temp.bm_accounting_expense_test_state;
    SELECT pg_catalog.count(*) INTO v_journal_count_after
      FROM public.accounting_journals
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid;
    IF v_journal_count_after<>v_journal_count_before THEN
        RAISE EXCEPTION 'Expense request creation/review unexpectedly created a ledger journal.';
    END IF;

    SELECT pg_catalog.count(*)::integer,
           pg_catalog.count(*) FILTER (WHERE action='created')::integer,
           pg_catalog.count(*) FILTER (WHERE action='updated')::integer,
           pg_catalog.count(*) FILTER (WHERE action='submitted')::integer,
           pg_catalog.count(*) FILTER (WHERE action='returned')::integer,
           pg_catalog.count(*) FILTER (WHERE action='approved')::integer,
           pg_catalog.count(*) FILTER (WHERE action='rejected')::integer
      INTO v_decisions,v_created,v_updated,v_submitted,v_returned,v_approved,v_rejected_count
      FROM public.accounting_expense_request_decisions
     WHERE expense_request_id IN (v_ugx,v_usd,v_rejected);
    IF v_decisions<>15 OR v_created<>3 OR v_updated<>2 OR v_submitted<>5
       OR v_returned<>2 OR v_approved<>2 OR v_rejected_count<>1 THEN
        RAISE EXCEPTION 'Expense request decision history counts mismatch: total %, created %, updated %, submitted %, returned %, approved %, rejected %.',
            v_decisions,v_created,v_updated,v_submitted,v_returned,v_approved,v_rejected_count;
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_audit_count
      FROM public.accounting_audit_log
     WHERE church_id='30000000-0000-4000-8000-000000000201'::uuid
       AND entity_type='expense_request'
       AND entity_id IN (v_ugx,v_usd,v_rejected);
    IF v_audit_count<>15 THEN
        RAISE EXCEPTION 'Expense request audit log count mismatch: expected 15, found %.',v_audit_count;
    END IF;

    IF (SELECT created_by FROM public.accounting_expense_requests WHERE id=v_ugx)
         IS DISTINCT FROM '30000000-0000-4000-8000-000000000101'::uuid
       OR (SELECT submitted_by FROM public.accounting_expense_requests WHERE id=v_ugx)
         IS DISTINCT FROM '30000000-0000-4000-8000-000000000107'::uuid
       OR (SELECT approved_by FROM public.accounting_expense_requests WHERE id=v_ugx)
         IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Expense request creator/submitter/reviewer identities were not preserved.';
    END IF;

    -- Even a privileged maintenance-role UPDATE must fail on append-only history.
    BEGIN
        UPDATE public.accounting_expense_request_decisions
           SET reason='tampered'
         WHERE expense_request_id=v_ugx;
        RAISE EXCEPTION 'Expense request decision history unexpectedly allowed an UPDATE.';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%append-only%' THEN RAISE; END IF;
    END;
END;
$expense_postconditions$;

ROLLBACK;
