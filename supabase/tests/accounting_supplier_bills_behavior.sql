-- Supplier Registry and Supplier Bills V1 PostgreSQL 17 behavior acceptance.
-- Run only in the disposable clean V4 CI database after every source migration.
-- Synthetic identities, supplier documents, lines, decisions, FX and audit rows
-- are all contained in one transaction and removed by the final ROLLBACK.

\set ON_ERROR_STOP on

BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='60s';

DO $fixture_safety$
BEGIN
    IF current_user<>'postgres' THEN
        RAISE EXCEPTION 'Supplier Bills behavior test must run as postgres in a disposable database';
    END IF;

    IF EXISTS (
        SELECT 1 FROM auth.users
        WHERE id BETWEEN '40000000-0000-4000-8000-000000000101'::uuid
                     AND '40000000-0000-4000-8000-000000000105'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.churches
        WHERE id IN (
            '40000000-0000-4000-8000-000000000201'::uuid,
            '40000000-0000-4000-8000-000000000202'::uuid
        ) OR join_code IN ('APV1CHURCHA','APV1CHURCHB')
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_suppliers
        WHERE id='40000000-0000-4000-8000-000000000301'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_supplier_bills
        WHERE id BETWEEN '40000000-0000-4000-8000-000000000801'::uuid
                     AND '40000000-0000-4000-8000-000000000899'::uuid
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_accounts
        WHERE id IN (
            '40000000-0000-4000-8000-000000000401'::uuid,
            '40000000-0000-4000-8000-000000000402'::uuid
        )
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_funds
        WHERE id IN (
            '40000000-0000-4000-8000-000000000601'::uuid,
            '40000000-0000-4000-8000-000000000602'::uuid
        )
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_exchange_rates
        WHERE id IN (
            '40000000-0000-4000-8000-000000000701'::uuid,
            '40000000-0000-4000-8000-000000000702'::uuid
        )
    ) THEN
        RAISE EXCEPTION 'Supplier Bills fixture identifiers already exist; refusing to overwrite data';
    END IF;
END;
$fixture_safety$;

-- Auth's real trigger creates active member profiles. Church membership is
-- established through the guarded join RPC, not by directly updating profiles.
INSERT INTO auth.users(
    instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
    raw_app_meta_data,raw_user_meta_data
) VALUES
    (NULL,'40000000-0000-4000-8000-000000000101','authenticated','authenticated',
     'apv1-finance-admin@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"AP V1 Finance Administrator"}'::jsonb),
    (NULL,'40000000-0000-4000-8000-000000000102','authenticated','authenticated',
     'apv1-accountant@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"AP V1 Accountant and Submitter"}'::jsonb),
    (NULL,'40000000-0000-4000-8000-000000000103','authenticated','authenticated',
     'apv1-approver@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"AP V1 Independent Approver"}'::jsonb),
    (NULL,'40000000-0000-4000-8000-000000000104','authenticated','authenticated',
     'apv1-viewer@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"AP V1 Financial Viewer"}'::jsonb),
    (NULL,'40000000-0000-4000-8000-000000000105','authenticated','authenticated',
     'apv1-other-church@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,'{"full_name":"AP V1 Other Church Approver"}'::jsonb);

DO $profile_fixture_check$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM auth.users u
        LEFT JOIN public.profiles p ON p.id=u.id
        WHERE u.id BETWEEN '40000000-0000-4000-8000-000000000101'::uuid
                        AND '40000000-0000-4000-8000-000000000105'::uuid
          AND (p.id IS NULL OR p.role IS DISTINCT FROM 'member'
               OR p.status IS DISTINCT FROM 'active' OR p.is_blocked IS DISTINCT FROM false)
    ) THEN
        RAISE EXCEPTION 'Auth fixture did not create the expected active member profiles';
    END IF;
END;
$profile_fixture_check$;

INSERT INTO public.churches(
    id,name,join_code,country_code,billing_currency,status,location,address,applicant_user_id
) VALUES
    ('40000000-0000-4000-8000-000000000201','Disposable AP V1 Church A',
     'APV1CHURCHA','UG','UGX','approved','Test City','Test Address',NULL),
    ('40000000-0000-4000-8000-000000000202','Disposable AP V1 Church B',
     'APV1CHURCHB','UG','UGX','approved','Test City','Test Address',NULL);

-- Supplier registry and bill-review actions require a currently entitled
-- church; the disposable churches use valid trial windows for positive paths.
INSERT INTO public.church_subscriptions (
    church_id,status,trial_starts_at,trial_ends_at,currency
) VALUES
    ('40000000-0000-4000-8000-000000000201'::uuid,'trial',
     pg_catalog.clock_timestamp() - INTERVAL '1 day',
     pg_catalog.clock_timestamp() + INTERVAL '30 days','UGX'),
    ('40000000-0000-4000-8000-000000000202'::uuid,'trial',
     pg_catalog.clock_timestamp() - INTERVAL '1 day',
     pg_catalog.clock_timestamp() + INTERVAL '30 days','UGX');


SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('APV1CHURCHA');

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('APV1CHURCHA');

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000103',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('APV1CHURCHA');

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('APV1CHURCHA');

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000105',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000105","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('APV1CHURCHB');
RESET ROLE;

-- Finance Admin prepares bills. Accountant also holds Financial Approver in
-- this fixture, deliberately testing the submitter's multi-role self-check.
INSERT INTO public.church_financial_user_roles(
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT '40000000-0000-4000-8000-000000000201'::uuid,
       '40000000-0000-4000-8000-000000000101'::uuid,r.id,
       '40000000-0000-4000-8000-000000000101'::uuid,
       'Disposable AP V1 Finance Administrator fixture'
FROM public.church_financial_roles r
WHERE r.role_code='finance_administrator' AND r.is_active IS TRUE;

INSERT INTO public.church_financial_user_roles(
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT '40000000-0000-4000-8000-000000000201'::uuid,
       '40000000-0000-4000-8000-000000000102'::uuid,r.id,
       '40000000-0000-4000-8000-000000000101'::uuid,
       'Disposable AP V1 Accountant submitter and multi-role self-review fixture'
FROM public.church_financial_roles r
WHERE r.role_code IN ('accountant','financial_approver') AND r.is_active IS TRUE;

INSERT INTO public.church_financial_user_roles(
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT '40000000-0000-4000-8000-000000000201'::uuid,
       '40000000-0000-4000-8000-000000000103'::uuid,r.id,
       '40000000-0000-4000-8000-000000000101'::uuid,
       'Disposable AP V1 independent Financial Approver fixture'
FROM public.church_financial_roles r
WHERE r.role_code='financial_approver' AND r.is_active IS TRUE;

INSERT INTO public.church_financial_user_roles(
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT '40000000-0000-4000-8000-000000000201'::uuid,
       '40000000-0000-4000-8000-000000000104'::uuid,r.id,
       '40000000-0000-4000-8000-000000000101'::uuid,
       'Disposable AP V1 read-only Financial Viewer fixture'
FROM public.church_financial_roles r
WHERE r.role_code='financial_viewer' AND r.is_active IS TRUE;

INSERT INTO public.church_financial_user_roles(
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT '40000000-0000-4000-8000-000000000202'::uuid,
       '40000000-0000-4000-8000-000000000105'::uuid,r.id,
       '40000000-0000-4000-8000-000000000101'::uuid,
       'Disposable AP V1 other-church approver fixture'
FROM public.church_financial_roles r
WHERE r.role_code='financial_approver' AND r.is_active IS TRUE;

INSERT INTO public.accounting_settings(
    church_id,functional_currency,setup_completed_at,journal_approval_threshold
) VALUES
    ('40000000-0000-4000-8000-000000000201','UGX',pg_catalog.now(),1000),
    ('40000000-0000-4000-8000-000000000202','UGX',pg_catalog.now(),1000);

DO $currency_catalog_check$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_currency_catalog
        WHERE currency_code='UGX' AND is_current IS TRUE AND is_platform_supported IS TRUE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_currency_catalog
        WHERE currency_code='USD' AND is_current IS TRUE AND is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'UGX and USD must be current supported Accounting currencies for this fixture';
    END IF;
END;
$currency_catalog_check$;

INSERT INTO public.accounting_church_currencies(church_id,currency_code,is_enabled,enabled_by)
VALUES
    ('40000000-0000-4000-8000-000000000201','UGX',true,'40000000-0000-4000-8000-000000000101'),
    ('40000000-0000-4000-8000-000000000201','USD',true,'40000000-0000-4000-8000-000000000101'),
    ('40000000-0000-4000-8000-000000000202','UGX',true,'40000000-0000-4000-8000-000000000105')
ON CONFLICT (church_id,currency_code) DO UPDATE
SET is_enabled=TRUE,enabled_by=EXCLUDED.enabled_by,
    enabled_at=pg_catalog.clock_timestamp(),disabled_by=NULL,disabled_at=NULL,disabled_reason=NULL;

INSERT INTO public.accounting_accounts(
    id,church_id,account_code,account_name,account_type,normal_balance,
    currency_code,is_monetary_account,monetary_account_kind,
    allow_direct_posting,is_active
) VALUES
    ('40000000-0000-4000-8000-000000000401','40000000-0000-4000-8000-000000000201',
     '520100','AP V1 Office Expense','expense','debit','UGX',false,NULL,true,true),
    ('40000000-0000-4000-8000-000000000402','40000000-0000-4000-8000-000000000202',
     '520200','Other Church Expense','expense','debit','UGX',false,NULL,true,true);

INSERT INTO public.accounting_funds(
    id,church_id,fund_code,fund_name,fund_type,is_default,is_active
) VALUES
    ('40000000-0000-4000-8000-000000000601','40000000-0000-4000-8000-000000000201',
     'AP-OPS','AP V1 Operating Fund','unrestricted',true,true),
    ('40000000-0000-4000-8000-000000000602','40000000-0000-4000-8000-000000000202',
     'OTHER-OPS','Other Church Operating Fund','unrestricted',true,true);

INSERT INTO public.accounting_departments(
    id,church_id,department_code,department_name,is_active
) VALUES
    ('40000000-0000-4000-8000-000000000701','40000000-0000-4000-8000-000000000201',
     'OPS','Operations',true),
    ('40000000-0000-4000-8000-000000000702','40000000-0000-4000-8000-000000000202',
     'OTHER','Other Church Department',true);

-- An approved historic USD/UGX spot rate lets the test verify the native
-- invoice amount and server-calculated functional-currency snapshot.
INSERT INTO public.accounting_exchange_rates(
    id,church_id,base_currency,quote_currency,effective_date,rate_type,rate_value,
    rate_source,source_reference,revision_no,status,created_by
) VALUES (
    '40000000-0000-4000-8000-000000000701',
    '40000000-0000-4000-8000-000000000201',
    'USD','UGX',DATE '2025-01-01','spot',3600.5,
    'Disposable AP V1 acceptance','APV1-USD-UGX-2025-01',1,'draft',
    '40000000-0000-4000-8000-000000000101'
);
UPDATE public.accounting_exchange_rates
   SET status='approved',
       approved_by='40000000-0000-4000-8000-000000000103'::uuid,
       approved_at=pg_catalog.clock_timestamp()
 WHERE id='40000000-0000-4000-8000-000000000701'::uuid;

-- A second-church supplier fixture is inserted by postgres solely to prove
-- the authenticated church-A RPC cannot use another church's supplier ID.
INSERT INTO public.accounting_suppliers(
    id,church_id,supplier_code,supplier_name,created_by,updated_by
) VALUES (
    '40000000-0000-4000-8000-000000000301',
    '40000000-0000-4000-8000-000000000202',
    'SUP-OTHER-001','Other Church Supplier',
    '40000000-0000-4000-8000-000000000105',
    '40000000-0000-4000-8000-000000000105'
);

CREATE TEMP TABLE bm_ap_v1_state(
    supplier_id uuid,
    bill_one uuid,
    bill_two uuid,
    bill_three uuid,
    bill_four uuid,
    journal_count_before bigint NOT NULL
) ON COMMIT DROP;
GRANT SELECT,INSERT,UPDATE ON pg_temp.bm_ap_v1_state TO authenticated;

INSERT INTO pg_temp.bm_ap_v1_state(journal_count_before)
SELECT pg_catalog.count(*) FROM public.accounting_journals
WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid;

-- Finance Administrator creates the supplier through the normal RPC.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $supplier_create$
DECLARE
    v_supplier uuid;
BEGIN
    v_supplier:=public.accounting_create_supplier(
        '40000000-0000-4000-8000-000000000201'::uuid,
        'Kampala Office Supplies Ltd',
        'Kampala Office Supplies Limited',
        'TIN-APV1-001',
        'Accounts Desk',
        'accounts@apv1.invalid',
        '+256700000001',
        'Test Supplier Address, Kampala'
    );
    UPDATE pg_temp.bm_ap_v1_state SET supplier_id=v_supplier;
    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_suppliers
        WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid
          AND id=v_supplier AND supplier_code LIKE 'SUP-%'
          AND is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'Supplier RPC did not create the expected active church-scoped supplier.';
    END IF;
END;
$supplier_create$;

-- A Financial Approver and Financial Viewer cannot create or edit suppliers.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000103',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
DO $approver_cannot_manage_supplier$
DECLARE v_denied boolean:=false;
BEGIN
    BEGIN
        PERFORM public.accounting_create_supplier(
            '40000000-0000-4000-8000-000000000201'::uuid,
            'Denied Approver Supplier'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Financial Approver unexpectedly created a supplier.'; END IF;
END;
$approver_cannot_manage_supplier$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $viewer_cannot_manage_supplier$
DECLARE v_denied boolean:=false;
BEGIN
    BEGIN
        PERFORM public.accounting_create_supplier(
            '40000000-0000-4000-8000-000000000201'::uuid,
            'Denied Viewer Supplier'
        );
    EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Financial Viewer unexpectedly created a supplier.'; END IF;
END;
$viewer_cannot_manage_supplier$;

-- Finance Admin records an invoice in UGX with two expense allocations.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $bill_create_and_duplicate$
DECLARE
    v_supplier uuid;
    v_bill uuid;
    v_duplicate_denied boolean:=false;
    v_total numeric;
    v_functional numeric;
    v_lines integer;
BEGIN
    SELECT supplier_id INTO v_supplier FROM pg_temp.bm_ap_v1_state;
    v_bill:=public.accounting_create_supplier_bill(
        '40000000-0000-4000-8000-000000000201'::uuid,
        v_supplier,
        'INV-APV1-001',
        DATE '2025-01-15',
        DATE '2025-02-15',
        'UGX',
        'Office supplies for the January operating period',
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'description','Printer paper and stationery',
                'expense_account_id','40000000-0000-4000-8000-000000000401',
                'fund_id','40000000-0000-4000-8000-000000000601',
                'department_id','40000000-0000-4000-8000-000000000701',
                'amount',100000
            ),
            pg_catalog.jsonb_build_object(
                'description','Small office consumables',
                'expense_account_id','40000000-0000-4000-8000-000000000401',
                'fund_id','40000000-0000-4000-8000-000000000601',
                'department_id',NULL,
                'amount',50000
            )
        )
    );
    UPDATE pg_temp.bm_ap_v1_state SET bill_one=v_bill;

    SELECT total_amount,functional_amount
      INTO v_total,v_functional
      FROM public.accounting_supplier_bills
     WHERE id=v_bill;
    SELECT pg_catalog.count(*)::integer INTO v_lines
      FROM public.accounting_supplier_bill_lines WHERE supplier_bill_id=v_bill;

    IF v_total<>150000 OR v_functional<>150000 OR v_lines<>2
       OR (SELECT pg_catalog.sum(native_amount) FROM public.accounting_supplier_bill_lines WHERE supplier_bill_id=v_bill)<>v_total
       OR (SELECT pg_catalog.sum(functional_amount) FROM public.accounting_supplier_bill_lines WHERE supplier_bill_id=v_bill)<>v_functional THEN
        RAISE EXCEPTION 'Supplier bill header totals do not reconcile to its line allocations.';
    END IF;

    BEGIN
        PERFORM public.accounting_create_supplier_bill(
            '40000000-0000-4000-8000-000000000201'::uuid,
            v_supplier,
            'inv-apv1-001',
            DATE '2025-01-16',
            DATE '2025-02-16',
            'UGX',
            'Duplicate supplier invoice case-insensitive check',
            pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object(
                    'description','Duplicate invoice line',
                    'expense_account_id','40000000-0000-4000-8000-000000000401',
                    'fund_id','40000000-0000-4000-8000-000000000601',
                    'amount',1000
                )
            )
        );
    EXCEPTION WHEN unique_violation THEN
        v_duplicate_denied:=true;
    END;
    IF NOT v_duplicate_denied THEN
        RAISE EXCEPTION 'Duplicate supplier invoice number was accepted despite case differences.';
    END IF;
END;
$bill_create_and_duplicate$;

-- Cross-church supplier and expense-account references are rejected.
DO $cross_church_references$
DECLARE
    v_supplier uuid;
    v_denied boolean;
BEGIN
    SELECT supplier_id INTO v_supplier FROM pg_temp.bm_ap_v1_state;
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_supplier_bill(
            '40000000-0000-4000-8000-000000000201'::uuid,
            '40000000-0000-4000-8000-000000000301'::uuid,
            'OTHER-SUPPLIER-INV-1',DATE '2025-01-15',NULL,'UGX',
            'Cross-church supplier should fail',
            pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object(
                    'description','Invalid supplier allocation',
                    'expense_account_id','40000000-0000-4000-8000-000000000401',
                    'fund_id','40000000-0000-4000-8000-000000000601',
                    'amount',1000
                )
            )
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Cross-church supplier reference was accepted.'; END IF;

    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_supplier_bill(
            '40000000-0000-4000-8000-000000000201'::uuid,
            v_supplier,
            'CROSS-CHURCH-ACCOUNT-1',DATE '2025-01-15',NULL,'UGX',
            'Cross-church expense account should fail',
            pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object(
                    'description','Invalid cross-church account',
                    'expense_account_id','40000000-0000-4000-8000-000000000402',
                    'fund_id','40000000-0000-4000-8000-000000000601',
                    'amount',1000
                )
            )
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Cross-church expense account was accepted.'; END IF;
END;
$cross_church_references$;

-- An independent Accountant/Financial Approver submits the first bill.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
DO $bill_one_submit$
DECLARE v_bill uuid;
BEGIN
    SELECT bill_one INTO v_bill FROM pg_temp.bm_ap_v1_state;
    PERFORM public.accounting_submit_supplier_bill(v_bill);
    IF (SELECT status FROM public.accounting_supplier_bills WHERE id=v_bill)<>'submitted'
       OR (SELECT submitted_by FROM public.accounting_supplier_bills WHERE id=v_bill)
          IS DISTINCT FROM '40000000-0000-4000-8000-000000000102'::uuid THEN
        RAISE EXCEPTION 'Supplier bill submission did not record the submitter identity.';
    END IF;
END;
$bill_one_submit$;

-- Both the creator (Finance Administrator) and submitter (also Financial
-- Approver) hold approval permission, but neither can review their own bill.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $creator_cannot_review$
DECLARE
    v_bill uuid;
    v_denied integer:=0;
BEGIN
    SELECT bill_one INTO v_bill FROM pg_temp.bm_ap_v1_state;
    BEGIN PERFORM public.accounting_approve_supplier_bill(v_bill); EXCEPTION WHEN insufficient_privilege THEN v_denied:=v_denied+1; END;
    BEGIN PERFORM public.accounting_return_supplier_bill(v_bill,'Creator must not return own bill.'); EXCEPTION WHEN insufficient_privilege THEN v_denied:=v_denied+1; END;
    BEGIN PERFORM public.accounting_reject_supplier_bill(v_bill,'Creator must not reject own bill.'); EXCEPTION WHEN insufficient_privilege THEN v_denied:=v_denied+1; END;
    IF v_denied<>3 THEN RAISE EXCEPTION 'Supplier bill creator was not denied all three review decisions.'; END IF;
END;
$creator_cannot_review$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
DO $submitter_cannot_review$
DECLARE
    v_bill uuid;
    v_denied integer:=0;
BEGIN
    SELECT bill_one INTO v_bill FROM pg_temp.bm_ap_v1_state;
    BEGIN PERFORM public.accounting_approve_supplier_bill(v_bill); EXCEPTION WHEN insufficient_privilege THEN v_denied:=v_denied+1; END;
    BEGIN PERFORM public.accounting_return_supplier_bill(v_bill,'Submitter must not return own bill.'); EXCEPTION WHEN insufficient_privilege THEN v_denied:=v_denied+1; END;
    BEGIN PERFORM public.accounting_reject_supplier_bill(v_bill,'Submitter must not reject own bill.'); EXCEPTION WHEN insufficient_privilege THEN v_denied:=v_denied+1; END;
    IF v_denied<>3 THEN RAISE EXCEPTION 'Supplier bill submitter was not denied all three review decisions despite holding multiple roles.'; END IF;
END;
$submitter_cannot_review$;

-- Financial Approver independently approves. Approval is not payment and
-- creates no journal or settlement record.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000103',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
DO $independent_approval$
DECLARE v_bill uuid;
BEGIN
    SELECT bill_one INTO v_bill FROM pg_temp.bm_ap_v1_state;
    PERFORM public.accounting_approve_supplier_bill(v_bill);
    IF (SELECT status FROM public.accounting_supplier_bills WHERE id=v_bill)<>'approved'
       OR (SELECT approved_by FROM public.accounting_supplier_bills WHERE id=v_bill)
          IS DISTINCT FROM '40000000-0000-4000-8000-000000000103'::uuid THEN
        RAISE EXCEPTION 'Independent supplier bill approval was not recorded.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.accounting_journals
        WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid
          AND description ILIKE '%supplier bill%'
    ) THEN
        RAISE EXCEPTION 'Supplier bill approval unexpectedly created a journal.';
    END IF;
    IF (SELECT journal_count_before FROM pg_temp.bm_ap_v1_state)
       <> (SELECT pg_catalog.count(*) FROM public.accounting_journals
           WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid) THEN
        RAISE EXCEPTION 'Supplier bill approval changed the church journal count.';
    END IF;
END;
$independent_approval$;

-- Bill two is returned for correction, edited by its creator, resubmitted,
-- and rejected. The prior decision remains in immutable history.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $bill_two_create$
DECLARE v_supplier uuid; v_bill uuid;
BEGIN
    SELECT supplier_id INTO v_supplier FROM pg_temp.bm_ap_v1_state;
    v_bill:=public.accounting_create_supplier_bill(
        '40000000-0000-4000-8000-000000000201'::uuid,
        v_supplier,'INV-APV1-002',DATE '2025-01-20',DATE '2025-02-20','UGX',
        'Monthly cleaning products',
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'description','Cleaning materials initial amount',
                'expense_account_id','40000000-0000-4000-8000-000000000401',
                'fund_id','40000000-0000-4000-8000-000000000601',
                'amount',25000
            )
        )
    );
    UPDATE pg_temp.bm_ap_v1_state SET bill_two=v_bill;
END;
$bill_two_create$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
DO $bill_two_submit$
BEGIN
    PERFORM public.accounting_submit_supplier_bill((SELECT bill_two FROM pg_temp.bm_ap_v1_state));
END;
$bill_two_submit$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000103',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
DO $bill_two_return$
BEGIN
    PERFORM public.accounting_return_supplier_bill(
        (SELECT bill_two FROM pg_temp.bm_ap_v1_state),
        'Please correct the billed quantity before independent approval.'
    );
END;
$bill_two_return$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $bill_two_update$
BEGIN
    PERFORM public.accounting_update_supplier_bill(
        (SELECT bill_two FROM pg_temp.bm_ap_v1_state),
        (SELECT supplier_id FROM pg_temp.bm_ap_v1_state),
        'INV-APV1-002',
        DATE '2025-01-20',
        DATE '2025-02-20',
        'UGX',
        'Monthly cleaning products corrected',
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'description','Cleaning materials corrected amount',
                'expense_account_id','40000000-0000-4000-8000-000000000401',
                'fund_id','40000000-0000-4000-8000-000000000601',
                'amount',28000
            )
        )
    );
    IF (SELECT status FROM public.accounting_supplier_bills
        WHERE id=(SELECT bill_two FROM pg_temp.bm_ap_v1_state))<>'draft' THEN
        RAISE EXCEPTION 'Returned bill edit did not reset it to draft for explicit resubmission.';
    END IF;
END;
$bill_two_update$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
DO $bill_two_resubmit$
BEGIN
    PERFORM public.accounting_submit_supplier_bill((SELECT bill_two FROM pg_temp.bm_ap_v1_state));
END;
$bill_two_resubmit$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000103',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
DO $bill_two_reject$
BEGIN
    PERFORM public.accounting_reject_supplier_bill(
        (SELECT bill_two FROM pg_temp.bm_ap_v1_state),
        'The corrected invoice still does not match the purchase approval.'
    );
END;
$bill_two_reject$;

-- Bill three proves the server retains native USD and snapshots the approved
-- effective-date rate. A newer rate after submission must invalidate approval.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $bill_three_create$
DECLARE v_supplier uuid; v_bill uuid;
BEGIN
    SELECT supplier_id INTO v_supplier FROM pg_temp.bm_ap_v1_state;
    v_bill:=public.accounting_create_supplier_bill(
        '40000000-0000-4000-8000-000000000201'::uuid,
        v_supplier,'INV-APV1-003',DATE '2025-01-15',DATE '2025-02-15','USD',
        'Imported microphone equipment',
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'description','Microphone equipment imported',
                'expense_account_id','40000000-0000-4000-8000-000000000401',
                'fund_id','40000000-0000-4000-8000-000000000601',
                'amount',1.23
            )
        )
    );
    UPDATE pg_temp.bm_ap_v1_state SET bill_three=v_bill;
    IF (SELECT total_amount FROM public.accounting_supplier_bills WHERE id=v_bill)<>1.23
       OR (SELECT functional_amount FROM public.accounting_supplier_bills WHERE id=v_bill)<>4429
       OR (SELECT exchange_rate FROM public.accounting_supplier_bills WHERE id=v_bill)<>3600.5 THEN
        RAISE EXCEPTION 'Native USD amount and UGX functional snapshot were not calculated from the approved spot rate.';
    END IF;
END;
$bill_three_create$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
DO $bill_three_submit$
BEGIN
    PERFORM public.accounting_submit_supplier_bill((SELECT bill_three FROM pg_temp.bm_ap_v1_state));
END;
$bill_three_submit$;

-- The latest approved USD/UGX rate changes after submission. The approver
-- cannot accept the stale functional-currency snapshot.
RESET ROLE;
INSERT INTO public.accounting_exchange_rates(
    id,church_id,base_currency,quote_currency,effective_date,rate_type,rate_value,
    rate_source,source_reference,revision_no,status,created_by
) VALUES (
    '40000000-0000-4000-8000-000000000702',
    '40000000-0000-4000-8000-000000000201',
    'USD','UGX',DATE '2025-01-10','spot',3601,
    'Disposable AP V1 acceptance','APV1-USD-UGX-2025-02',1,'draft',
    '40000000-0000-4000-8000-000000000101'
);
UPDATE public.accounting_exchange_rates
   SET status='approved',
       approved_by='40000000-0000-4000-8000-000000000103'::uuid,
       approved_at=pg_catalog.clock_timestamp()
 WHERE id='40000000-0000-4000-8000-000000000702'::uuid;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000103',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
DO $stale_fx_approval_denial$
DECLARE v_denied boolean:=false; v_bill uuid;
BEGIN
    SELECT bill_three INTO v_bill FROM pg_temp.bm_ap_v1_state;
    BEGIN
        PERFORM public.accounting_approve_supplier_bill(v_bill);
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Supplier bill with stale approved-FX snapshot was approved.'; END IF;
    IF (SELECT status FROM public.accounting_supplier_bills WHERE id=v_bill)<>'submitted'
       OR (SELECT exchange_rate FROM public.accounting_supplier_bills WHERE id=v_bill)<>3600.5 THEN
        RAISE EXCEPTION 'Stale-FX approval denial mutated the submitted supplier bill.';
    END IF;
END;
$stale_fx_approval_denial$;

-- The reviewer returns the stale bill; creator updates and resubmits; approval
-- now stores the latest approved rate snapshot.
DO $bill_three_return$
BEGIN
    PERFORM public.accounting_return_supplier_bill(
        (SELECT bill_three FROM pg_temp.bm_ap_v1_state),
        'The approved exchange rate changed. Please refresh and resubmit this bill.'
    );
END;
$bill_three_return$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $bill_three_refresh$
BEGIN
    PERFORM public.accounting_update_supplier_bill(
        (SELECT bill_three FROM pg_temp.bm_ap_v1_state),
        (SELECT supplier_id FROM pg_temp.bm_ap_v1_state),
        'INV-APV1-003',
        DATE '2025-01-15',
        DATE '2025-02-15',
        'USD',
        'Imported microphone equipment refreshed at latest approved rate',
        pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'description','Microphone equipment imported',
                'expense_account_id','40000000-0000-4000-8000-000000000401',
                'fund_id','40000000-0000-4000-8000-000000000601',
                'amount',1.23
            )
        )
    );
    IF (SELECT exchange_rate FROM public.accounting_supplier_bills
        WHERE id=(SELECT bill_three FROM pg_temp.bm_ap_v1_state))<>3601 THEN
        RAISE EXCEPTION 'Supplier bill edit did not refresh the approved FX snapshot.';
    END IF;
END;
$bill_three_refresh$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
DO $bill_three_resubmit$
BEGIN
    PERFORM public.accounting_submit_supplier_bill((SELECT bill_three FROM pg_temp.bm_ap_v1_state));
END;
$bill_three_resubmit$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000103',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000103","role":"authenticated"}',true);
DO $bill_three_final_approval$
DECLARE v_bill uuid;
BEGIN
    SELECT bill_three INTO v_bill FROM pg_temp.bm_ap_v1_state;
    PERFORM public.accounting_approve_supplier_bill(v_bill);
    IF (SELECT status FROM public.accounting_supplier_bills WHERE id=v_bill)<>'approved'
       OR (SELECT exchange_rate FROM public.accounting_supplier_bills WHERE id=v_bill)<>3601
       OR (SELECT exchange_rate_id FROM public.accounting_supplier_bills WHERE id=v_bill)
          IS DISTINCT FROM '40000000-0000-4000-8000-000000000702'::uuid THEN
        RAISE EXCEPTION 'Supplier bill was not approved using the current effective-date FX snapshot.';
    END IF;
END;
$bill_three_final_approval$;

-- ISO precision and inactive supplier controls are enforced server-side.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $currency_precision_and_supplier_active$
DECLARE
    v_supplier uuid;
    v_denied boolean:=false;
BEGIN
    SELECT supplier_id INTO v_supplier FROM pg_temp.bm_ap_v1_state;
    BEGIN
        PERFORM public.accounting_create_supplier_bill(
            '40000000-0000-4000-8000-000000000201'::uuid,
            v_supplier,'INV-APV1-BAD-PRECISION',DATE '2025-01-15',NULL,'USD',
            'USD precision overflow',
            pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object(
                    'description','Amount with excess currency precision',
                    'expense_account_id','40000000-0000-4000-8000-000000000401',
                    'fund_id','40000000-0000-4000-8000-000000000601',
                    'amount',1.234
                )
            )
        );
    EXCEPTION WHEN SQLSTATE '22023' THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'USD supplier bill accepted more than ISO two-decimal precision.'; END IF;

    PERFORM public.accounting_update_supplier(
        v_supplier,'Kampala Office Supplies Ltd','Kampala Office Supplies Limited',
        'TIN-APV1-001','Accounts Desk','accounts@apv1.invalid',
        '+256700000001','Test Supplier Address, Kampala',false
    );
    v_denied:=false;
    BEGIN
        PERFORM public.accounting_create_supplier_bill(
            '40000000-0000-4000-8000-000000000201'::uuid,
            v_supplier,'INV-INACTIVE-SUPPLIER',DATE '2025-01-15',NULL,'UGX',
            'Inactive supplier should not accept new bills',
            pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object(
                    'description','Inactive supplier line',
                    'expense_account_id','40000000-0000-4000-8000-000000000401',
                    'fund_id','40000000-0000-4000-8000-000000000601',
                    'amount',1000
                )
            )
        );
    EXCEPTION WHEN check_violation THEN v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Inactive supplier accepted a new bill.'; END IF;
END;
$currency_precision_and_supplier_active$;

-- Authenticated readers can read their own church's supplier records, bills,
-- allocations and decisions. Direct table writes remain revoked.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000104',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000104","role":"authenticated"}',true);
DO $viewer_read_and_direct_write_denial$
DECLARE
    v_supplier uuid;
    v_bill uuid;
    v_count integer;
BEGIN
    SELECT supplier_id,bill_one INTO v_supplier,v_bill FROM pg_temp.bm_ap_v1_state;
    IF NOT public.has_church_financial_permission(
        '40000000-0000-4000-8000-000000000201'::uuid,'accounting.bills.read'
    ) THEN
        RAISE EXCEPTION 'Financial Viewer is missing supplier bill read permission.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_suppliers
     WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid AND id=v_supplier;
    IF v_count<>1 THEN RAISE EXCEPTION 'Financial Viewer could not read same-church supplier.'; END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_supplier_bills
     WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid AND id=v_bill;
    IF v_count<>1 THEN RAISE EXCEPTION 'Financial Viewer could not read same-church supplier bill.'; END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_supplier_bill_lines
     WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid AND supplier_bill_id=v_bill;
    IF v_count<>2 THEN RAISE EXCEPTION 'Financial Viewer could not read supplier bill allocations.'; END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_supplier_bill_decisions
     WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid AND supplier_bill_id=v_bill;
    IF v_count<3 THEN RAISE EXCEPTION 'Financial Viewer could not read immutable decision history.'; END IF;

    IF has_table_privilege('authenticated','public.accounting_suppliers','INSERT')
       OR has_table_privilege('authenticated','public.accounting_suppliers','UPDATE')
       OR has_table_privilege('authenticated','public.accounting_suppliers','DELETE')
       OR has_table_privilege('authenticated','public.accounting_supplier_bills','INSERT')
       OR has_table_privilege('authenticated','public.accounting_supplier_bills','UPDATE')
       OR has_table_privilege('authenticated','public.accounting_supplier_bills','DELETE')
       OR has_table_privilege('authenticated','public.accounting_supplier_bill_lines','INSERT')
       OR has_table_privilege('authenticated','public.accounting_supplier_bill_lines','UPDATE')
       OR has_table_privilege('authenticated','public.accounting_supplier_bill_lines','DELETE')
       OR has_table_privilege('authenticated','public.accounting_supplier_bill_decisions','INSERT')
       OR has_table_privilege('authenticated','public.accounting_supplier_bill_decisions','UPDATE')
       OR has_table_privilege('authenticated','public.accounting_supplier_bill_decisions','DELETE') THEN
        RAISE EXCEPTION 'Authenticated role unexpectedly received direct supplier bill table writes.';
    END IF;

    IF has_table_privilege('anon','public.accounting_suppliers','SELECT')
       OR has_table_privilege('anon','public.accounting_supplier_bills','SELECT')
       OR has_table_privilege('anon','public.accounting_supplier_bill_lines','SELECT')
       OR has_table_privilege('anon','public.accounting_supplier_bill_decisions','SELECT') THEN
        RAISE EXCEPTION 'Anonymous role unexpectedly received supplier bill table reads.';
    END IF;
END;
$viewer_read_and_direct_write_denial$;

-- A Financial Approver from another church cannot read church A suppliers,
-- bill headers, lines or decisions through the direct SELECT surface.
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000105',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"40000000-0000-4000-8000-000000000105","role":"authenticated"}',true);
DO $cross_church_read_isolation$
DECLARE v_count integer;
BEGIN
    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_suppliers
     WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid;
    IF v_count<>0 THEN RAISE EXCEPTION 'Other church approver read church A supplier rows.'; END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_supplier_bills
     WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid;
    IF v_count<>0 THEN RAISE EXCEPTION 'Other church approver read church A bill rows.'; END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_supplier_bill_lines
     WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid;
    IF v_count<>0 THEN RAISE EXCEPTION 'Other church approver read church A bill lines.'; END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.accounting_supplier_bill_decisions
     WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid;
    IF v_count<>0 THEN RAISE EXCEPTION 'Other church approver read church A decision history.'; END IF;
END;
$cross_church_read_isolation$;

RESET ROLE;

-- Append-only decision history cannot be altered by maintenance SQL either.
DO $decision_history_append_only$
DECLARE
    v_bill uuid;
    v_denied boolean:=false;
BEGIN
    SELECT bill_one INTO v_bill FROM pg_temp.bm_ap_v1_state;
    BEGIN
        UPDATE public.accounting_supplier_bill_decisions
           SET reason='tampered'
         WHERE supplier_bill_id=v_bill;
    EXCEPTION WHEN OTHERS THEN
        v_denied:=true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Supplier bill decision history unexpectedly allowed mutation.'; END IF;
END;
$decision_history_append_only$;

DO $supplier_bill_postconditions$
DECLARE
    v_bill_one uuid;
    v_bill_two uuid;
    v_bill_three uuid;
    v_approved integer;
    v_rejected integer;
    v_returned integer;
    v_decisions integer;
    v_audit integer;
    v_journals bigint;
BEGIN
    SELECT bill_one,bill_two,bill_three
      INTO v_bill_one,v_bill_two,v_bill_three
      FROM pg_temp.bm_ap_v1_state;

    SELECT
        pg_catalog.count(*) FILTER (WHERE id=v_bill_one AND status='approved'),
        pg_catalog.count(*) FILTER (WHERE id=v_bill_two AND status='rejected'),
        pg_catalog.count(*) FILTER (WHERE id=v_bill_three AND status='approved')
      INTO v_approved,v_rejected,v_returned
      FROM public.accounting_supplier_bills
     WHERE id IN (v_bill_one,v_bill_two,v_bill_three);
    IF v_approved<>1 OR v_rejected<>1 OR v_returned<>1 THEN
        RAISE EXCEPTION 'Supplier bill final lifecycle states do not match independent review outcomes.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_decisions
      FROM public.accounting_supplier_bill_decisions
     WHERE supplier_bill_id IN (v_bill_one,v_bill_two,v_bill_three);
    IF v_decisions<15 THEN
        RAISE EXCEPTION 'Supplier bill decision history is incomplete.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_audit
      FROM public.accounting_audit_log
     WHERE entity_type='supplier_bill'
       AND entity_id IN (v_bill_one,v_bill_two,v_bill_three)
       AND action LIKE 'supplier_bill_%';
    IF v_audit<15 THEN
        RAISE EXCEPTION 'Supplier bill audit history is incomplete.';
    END IF;

    SELECT pg_catalog.count(*) INTO v_journals
      FROM public.accounting_journals
     WHERE church_id='40000000-0000-4000-8000-000000000201'::uuid;
    IF v_journals<>(SELECT journal_count_before FROM pg_temp.bm_ap_v1_state) THEN
        RAISE EXCEPTION 'Supplier bill creation/approval unexpectedly changed the ledger journal count.';
    END IF;

    IF pg_catalog.to_regclass('public.accounting_supplier_bill_payments') IS NOT NULL THEN
        RAISE EXCEPTION 'Supplier payment table was introduced in the bill intake-only release.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.accounting_supplier_bills
        WHERE id IN (v_bill_one,v_bill_two,v_bill_three)
          AND status='approved'
          AND (approved_by IS NULL OR approved_at IS NULL)
    ) THEN
        RAISE EXCEPTION 'An approved supplier bill is missing its independent reviewer identity/time.';
    END IF;
END;
$supplier_bill_postconditions$;

ROLLBACK;
