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
            '30000000-0000-4000-8000-000000000403'::uuid
        )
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

    v_statement_id:=public.accounting_import_reconciliation_statement_v2(
        '30000000-0000-4000-8000-000000000201'::uuid,
        v_account_id,'bank_statement','RCNV2-STATEMENT-001',
        DATE '2025-01-01',DATE '2025-01-31',0,0,'UGX',
        'reconciliation-v2-empty-statement.csv',NULL,NULL,'[]'::jsonb
    );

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
           AND entity_type='reconciliation_account') <> 1 THEN
        RAISE EXCEPTION 'Expected one reconciliation account deactivation audit record';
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

ROLLBACK;
