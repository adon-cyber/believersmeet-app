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
                     AND '30000000-0000-4000-8000-000000000105'::uuid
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
            '30000000-0000-4000-8000-000000000407'::uuid
        )
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_funds
        WHERE id = '30000000-0000-4000-8000-000000000601'::uuid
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
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"Reconciliation V2 Blocked Finance Admin"}'::jsonb);

DO $auth_profile_check$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM auth.users u
        LEFT JOIN public.profiles p ON p.id=u.id
        WHERE u.id BETWEEN '30000000-0000-4000-8000-000000000101'::uuid
                        AND '30000000-0000-4000-8000-000000000105'::uuid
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

UPDATE public.profiles
SET is_blocked=true
WHERE id='30000000-0000-4000-8000-000000000105'::uuid;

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
), (
    '30000000-0000-4000-8000-000000000406',
    '30000000-0000-4000-8000-000000000201',
    '310100','Reconciliation V2 Net Assets','net_assets','credit',
    'UGX',false,NULL,true,true
), (
    '30000000-0000-4000-8000-000000000407',
    '30000000-0000-4000-8000-000000000201',
    '310200','Reconciliation V2 Alternate Net Assets','net_assets','credit',
    'UGX',false,NULL,true,true
);

INSERT INTO public.accounting_funds (
    id,church_id,fund_code,fund_name,fund_type,is_default,is_active
) VALUES (
    '30000000-0000-4000-8000-000000000601',
    '30000000-0000-4000-8000-000000000201',
    'RCNV2-OPS','Reconciliation V2 Operating Fund','unrestricted',true,true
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

-- Build the remaining monthly periods for the completed historical fiscal year.
-- The first 11 months will be closed after each month has its own completed
-- zero-activity mobile-money statement; December remains open for the closing journal.
INSERT INTO public.accounting_periods (
    id,church_id,period_code,period_name,period_type,start_date,end_date,status
)
SELECT
    ('30000000-0000-4000-8000-' || pg_catalog.lpad((501+gs.month_offset)::text,12,'0'))::uuid,
    '30000000-0000-4000-8000-000000000201'::uuid,
    'RCNV2-2025-' || pg_catalog.to_char(
        (DATE '2025-01-01' + pg_catalog.make_interval(months => gs.month_offset))::date,'MM'
    ),
    pg_catalog.to_char(
        (DATE '2025-01-01' + pg_catalog.make_interval(months => gs.month_offset))::date,'FMMonth YYYY'
    ),
    'monthly',
    (DATE '2025-01-01' + pg_catalog.make_interval(months => gs.month_offset))::date,
    (DATE '2025-01-01' + pg_catalog.make_interval(months => gs.month_offset+1) - INTERVAL '1 day')::date,
    'open'
FROM generate_series(1,11) AS gs(month_offset);

-- Give the independent Financial Approver the separate Finance Administrator
-- capability needed for fiscal-year finalization and journal posting. This is
-- intentionally added only after the reconciliation role-denial tests above.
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
      SELECT 1 FROM public.church_financial_user_roles ur
      WHERE ur.church_id='30000000-0000-4000-8000-000000000201'::uuid
        AND ur.user_id='30000000-0000-4000-8000-000000000104'::uuid
        AND ur.role_id=r.id
        AND ur.revoked_at IS NULL
  );

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

DO $fiscal_year_close_lifecycle$
DECLARE
    v_church uuid:='30000000-0000-4000-8000-000000000201'::uuid;
    v_bank_profile uuid;
    v_mobile_profile uuid;
    v_net_asset uuid:='30000000-0000-4000-8000-000000000406'::uuid;
    v_period_id uuid;
    v_statement_id uuid;
    v_reconciliation_id uuid;
    v_close_run_id uuid;
    v_journal_id uuid;
    v_month_start date;
    v_month_end date;
    v_denied boolean:=false;
    v_item_count integer;
    v_journal_status text;
    v_created_by uuid;
    v_approved_by uuid;
    v_run_status text;
    v_closed_by uuid;
    v_tampered_lines jsonb;
    v_error_message text;
BEGIN
    -- Move the active reconciliation requirement to a clean, zero-activity
    -- mobile-money account. The bank profile used by the earlier matching test
    -- is safely deactivated only after its reconciliation has completed.
    SELECT id INTO v_bank_profile
      FROM public.accounting_reconciliation_accounts
     WHERE church_id=v_church AND ledger_account_id='30000000-0000-4000-8000-000000000401'::uuid;
    SELECT id INTO v_mobile_profile
      FROM public.accounting_reconciliation_accounts
     WHERE church_id=v_church AND ledger_account_id='30000000-0000-4000-8000-000000000403'::uuid;
    IF v_bank_profile IS NULL OR v_mobile_profile IS NULL THEN
        RAISE EXCEPTION 'Fiscal-year fixture could not locate bank/mobile reconciliation profiles';
    END IF;

    PERFORM public.accounting_update_reconciliation_account_v2(
        v_bank_profile,'Test Operating Bank Updated','Updated Disposable Test Bank','9876',false,
        'Bank profile is inactive for the separate fiscal-year test'
    );
    PERFORM public.accounting_update_reconciliation_account_v2(
        v_mobile_profile,'Test Mobile Money Wallet','Test Provider',NULL,true,NULL
    );

    PERFORM public.accounting_set_fund_net_asset_mapping(
        v_church,'30000000-0000-4000-8000-000000000601'::uuid,v_net_asset,
        'Map the unrestricted test fund to its credit-normal year-end net asset account'
    );

    -- Each month has a complete statement and independent reconciliation.
    -- The annual balance remains zero on this isolated wallet, so monthly
    -- statements have no transaction rows and retain exact opening/closing continuity.
    FOR v_month_start IN
        SELECT (DATE '2025-01-01' + pg_catalog.make_interval(months => gs.month_offset))::date
        FROM generate_series(0,11) AS gs(month_offset)
        ORDER BY gs.month_offset
    LOOP
        v_month_end:=(v_month_start + INTERVAL '1 month' - INTERVAL '1 day')::date;
        SELECT id INTO v_period_id
          FROM public.accounting_periods
         WHERE church_id=v_church
           AND period_type='monthly'
           AND start_date=v_month_start
           AND end_date=v_month_end
           AND status='open';
        IF v_period_id IS NULL THEN
            RAISE EXCEPTION 'Expected open monthly fiscal period % to exist',v_month_start;
        END IF;

        v_statement_id:=public.accounting_import_reconciliation_statement_v2(
            v_church,v_mobile_profile,'mobile_money_statement',
            'RCNV2-FY-2025-' || pg_catalog.to_char(v_month_start,'MM'),
            v_month_start,v_month_end,0,0,'UGX',NULL,NULL,NULL,'[]'::jsonb
        );
        v_reconciliation_id:=public.accounting_create_reconciliation_v2(
            v_statement_id,v_period_id,
            'Completed zero-activity mobile-money statement for fiscal-year close acceptance'
        );
        PERFORM public.accounting_submit_reconciliation_v2(v_reconciliation_id);

        PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
        PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
        PERFORM public.accounting_approve_reconciliation_v2(v_reconciliation_id);
        PERFORM public.accounting_complete_reconciliation_v2(v_reconciliation_id);

        PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
        PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
        IF v_month_start < DATE '2025-12-01' THEN
            PERFORM public.accounting_close_period(
                v_period_id,'Completed monthly reconciliation and year-end readiness checks'
            );
        END IF;
    END LOOP;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_reconciliations
         WHERE church_id=v_church AND reconciliation_account_id=v_mobile_profile
           AND status='completed') <> 12 THEN
        RAISE EXCEPTION 'Fiscal-year mobile-money profile does not have twelve completed monthly reconciliations';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_periods
         WHERE church_id=v_church AND period_type='monthly'
           AND start_date BETWEEN DATE '2025-01-01' AND DATE '2025-11-01'
           AND status='closed') <> 11
       OR NOT EXISTS (
           SELECT 1 FROM public.accounting_periods
           WHERE church_id=v_church AND period_type='monthly'
             AND start_date=DATE '2025-12-01' AND end_date=DATE '2025-12-31'
             AND status='open'
       ) THEN
        RAISE EXCEPTION 'Fiscal-year period states must be first eleven closed and final month open before preparation';
    END IF;

    -- A different user can prepare the close only with the Finance Admin/
    -- Accountant preparation capability; the closing journal is still a draft.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_prepare_fiscal_year_close(
            v_church,DATE '2025-02-01','Invalid non-fiscal-month start date'
        );
    EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Fiscal-year preparation accepted a start date outside the configured fiscal-year start month';
    END IF;

    v_close_run_id:=public.accounting_prepare_fiscal_year_close(
        v_church,DATE '2025-01-01',
        'Prepare FY2025 closing snapshot and independently reviewed close journal'
    );
    SELECT journal_id INTO v_journal_id
      FROM public.accounting_fiscal_year_close_runs
     WHERE church_id=v_church AND id=v_close_run_id;
    IF v_journal_id IS NULL THEN
        RAISE EXCEPTION 'Nonzero fiscal-year P&L activity did not produce a closing journal';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_item_count
      FROM public.accounting_fiscal_year_close_items
     WHERE church_id=v_church AND close_run_id=v_close_run_id
       AND journal_line_id IS NOT NULL;
    IF v_item_count<>3 THEN
        RAISE EXCEPTION 'Expected three mapped fiscal-year closing snapshot lines, got %',v_item_count;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_fiscal_year_close_items
         WHERE church_id=v_church AND close_run_id=v_close_run_id
           AND account_id='30000000-0000-4000-8000-000000000404'::uuid
           AND debit_amount=1600 AND credit_amount=0
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_fiscal_year_close_items
         WHERE church_id=v_church AND close_run_id=v_close_run_id
           AND account_id='30000000-0000-4000-8000-000000000405'::uuid
           AND debit_amount=0 AND credit_amount=100
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_fiscal_year_close_items
         WHERE church_id=v_church AND close_run_id=v_close_run_id
           AND account_id=v_net_asset
           AND debit_amount=0 AND credit_amount=1500
    ) THEN
        RAISE EXCEPTION 'Fiscal-year close snapshot does not match the expected temporary-account and fund net-asset movements';
    END IF;

    -- A prepared close cannot be finalized by the same user who prepared it.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_finalize_fiscal_year_close(
            v_close_run_id,'Attempted self-finalization of fiscal-year close'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Fiscal-year preparer unexpectedly finalized their own close';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);

    -- Finalization must also wait for the generated closing journal to be posted.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_finalize_fiscal_year_close(
            v_close_run_id,'Attempted finalization before closing journal posting'
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Fiscal-year close finalized before its generated journal was posted';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);

    -- A preparer may edit their own draft through the standard journal RPC.
    -- The finalizer must reject a balanced but altered net-asset destination,
    -- even when that journal is later independently approved and posted.
    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_fiscal_year_close_items
         WHERE church_id=v_church AND close_run_id=v_close_run_id
           AND account_id=v_net_asset
    ) THEN
        RAISE EXCEPTION 'Fiscal-year close snapshot lacks the mapped net-asset line needed for tamper acceptance';
    END IF;

    SELECT final_period_id INTO v_period_id
      FROM public.accounting_fiscal_year_close_runs
     WHERE church_id=v_church AND id=v_close_run_id;

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'account_id',CASE WHEN i.account_id=v_net_asset
                THEN '30000000-0000-4000-8000-000000000407'::uuid
                ELSE i.account_id END,
            'fund_id',i.fund_id,
            'department_id',i.department_id,
            'debit_amount',i.debit_amount,
            'credit_amount',i.credit_amount,
            'description',i.line_description_snapshot
        ) ORDER BY i.line_number
    ) INTO v_tampered_lines
      FROM public.accounting_fiscal_year_close_items i
     WHERE i.church_id=v_church AND i.close_run_id=v_close_run_id;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_update_draft_journal(
            v_journal_id,v_period_id,DATE '2025-12-31',
            'Tampered fiscal-year journal snapshot acceptance',
            v_tampered_lines
        );
        PERFORM public.accounting_submit_journal(v_journal_id);

        PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
        PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
        PERFORM public.accounting_approve_journal(v_journal_id);
        PERFORM public.accounting_post_journal(v_journal_id);

        PERFORM public.accounting_finalize_fiscal_year_close(
            v_close_run_id,'Attempt finalization against an altered net-asset snapshot'
        );
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error_message=MESSAGE_TEXT;
        IF v_error_message NOT LIKE
           'Fiscal-year close finalization blocked: posted closing journal no longer matches the prepared immutable snapshot.' THEN
            RAISE;
        END IF;
        v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Fiscal-year close accepted a balanced posted journal that changed the prepared net-asset destination';
    END IF;

    -- The nested exception subtransaction must have restored the original
    -- prepared draft so the legitimate journal can still complete normally.
    SELECT status INTO v_journal_status
      FROM public.accounting_journals
     WHERE church_id=v_church AND id=v_journal_id;
    IF v_journal_status IS DISTINCT FROM 'draft' THEN
        RAISE EXCEPTION 'Rejected snapshot tampering did not restore the original draft journal';
    END IF;
    IF (SELECT status FROM public.accounting_fiscal_year_close_runs
         WHERE church_id=v_church AND id=v_close_run_id) IS DISTINCT FROM 'prepared' THEN
        RAISE EXCEPTION 'Rejected snapshot tampering changed the prepared fiscal-year close state';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000101',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
    PERFORM public.accounting_submit_journal(v_journal_id);

    -- The creator is also a Financial Approver, but must still be barred from
    -- approving this generated closing journal.
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_approve_journal(v_journal_id);
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Fiscal-year closing journal creator unexpectedly approved their own journal';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000104',true);
    PERFORM pg_catalog.set_config('request.jwt.claims','{"sub":"30000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
    PERFORM public.accounting_approve_journal(v_journal_id);
    PERFORM public.accounting_post_journal(v_journal_id);

    SELECT status,created_by,approved_by
      INTO v_journal_status,v_created_by,v_approved_by
      FROM public.accounting_journals
     WHERE church_id=v_church AND id=v_journal_id;
    IF v_journal_status IS DISTINCT FROM 'posted'
       OR v_created_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000101'::uuid
       OR v_approved_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Fiscal-year closing journal did not complete the independent submit/approve/post workflow';
    END IF;

    PERFORM public.accounting_finalize_fiscal_year_close(
        v_close_run_id,'Finalize FY2025 after approved closing journal and period checks'
    );

    SELECT status,closed_by INTO v_run_status,v_closed_by
      FROM public.accounting_fiscal_year_close_runs
     WHERE church_id=v_church AND id=v_close_run_id;
    IF v_run_status IS DISTINCT FROM 'closed'
       OR v_closed_by IS DISTINCT FROM '30000000-0000-4000-8000-000000000104'::uuid THEN
        RAISE EXCEPTION 'Fiscal-year close run did not reach closed state under an independent Finance Administrator';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_periods
         WHERE church_id=v_church
           AND id='30000000-0000-4000-8000-000000000512'::uuid
           AND status='closed'
           AND closed_by='30000000-0000-4000-8000-000000000104'::uuid
    ) THEN
        RAISE EXCEPTION 'Final monthly accounting period was not closed by the independent fiscal-year finalizer';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.accounting_journal_lines jl
        JOIN public.accounting_accounts a
          ON a.church_id=jl.church_id AND a.id=jl.account_id
        JOIN public.accounting_journals j
          ON j.church_id=jl.church_id AND j.id=jl.journal_id
       WHERE jl.church_id=v_church AND j.journal_date BETWEEN DATE '2025-01-01' AND DATE '2025-12-31'
         AND j.status IN ('posted','reversed')
         AND a.account_type IN ('income','expense')
       GROUP BY jl.account_id,jl.fund_id
      HAVING pg_catalog.sum(jl.debit_amount-jl.credit_amount)<>0
    ) THEN
        RAISE EXCEPTION 'Fiscal-year closing journal left nonzero income or expense balances';
    END IF;

END;
$fiscal_year_close_lifecycle$;

RESET ROLE;

DO $fiscal_year_close_audit_postconditions$
DECLARE
    v_church uuid:='30000000-0000-4000-8000-000000000201'::uuid;
BEGIN
    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church AND action='fiscal_year_close_prepared'
           AND entity_type='fiscal_year_close') <> 1 THEN
        RAISE EXCEPTION 'Expected one fiscal-year close preparation audit event';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church AND action='fiscal_year_closed'
           AND entity_type='fiscal_year_close'
           AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid) <> 1 THEN
        RAISE EXCEPTION 'Expected one independently finalized fiscal-year close audit event';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_audit_log
         WHERE church_id=v_church AND action='accounting_period_closed'
           AND entity_type='accounting_period'
           AND entity_id='30000000-0000-4000-8000-000000000512'::uuid
    ) THEN
        RAISE EXCEPTION 'Final fiscal-year period close audit event is missing';
    END IF;
END;
$fiscal_year_close_audit_postconditions$;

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
           AND entity_type='reconciliation_account') <> 3 THEN
        RAISE EXCEPTION 'Expected account detail edit, original reactivation and fiscal-year profile reactivation audit records';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_account_deactivated'
           AND entity_type='reconciliation_account') <> 4 THEN
        RAISE EXCEPTION 'Expected four reconciliation account deactivation audit records, including the inactive bank profile for year-end coverage';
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
           AND entity_type='reconciliation') <> 14 THEN
        RAISE EXCEPTION 'Expected initial submission, one resubmission and twelve monthly fiscal-year submission audit events';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='reconciliation_completed'
           AND entity_type='reconciliation'
           AND actor_user_id='30000000-0000-4000-8000-000000000104'::uuid) <> 13 THEN
        RAISE EXCEPTION 'Expected one original and twelve monthly independently completed reconciliation audit events';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM public.accounting_audit_log
         WHERE church_id=v_church_id
           AND action='accounting_period_closed'
           AND entity_type='accounting_period'
           AND actor_user_id='30000000-0000-4000-8000-000000000101'::uuid) <> 12 THEN
        RAISE EXCEPTION 'Expected the initial period close plus eleven monthly period closes from the authorized Finance Administrator';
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

ROLLBACK;
