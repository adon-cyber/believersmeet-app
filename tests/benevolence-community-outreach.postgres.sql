\set ON_ERROR_STOP on

CREATE EXTENSION IF NOT EXISTS pgcrypto;

DO $roles$ BEGIN CREATE ROLE anon NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END; $roles$;
DO $roles$ BEGIN CREATE ROLE authenticated NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END; $roles$;
DO $roles$ BEGIN CREATE ROLE service_role NOLOGIN BYPASSRLS; EXCEPTION WHEN duplicate_object THEN NULL; END; $roles$;

CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE TABLE public.churches(id uuid PRIMARY KEY,status text NOT NULL);
CREATE TABLE public.profiles(
    id uuid PRIMARY KEY,church_id uuid NOT NULL,role text NOT NULL,status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false,full_name text,display_name text
);
CREATE TABLE public.branch_memberships(
    church_id uuid NOT NULL,user_id uuid NOT NULL,membership_status text NOT NULL,
    profile_status_snapshot text NOT NULL,profile_is_blocked_snapshot boolean NOT NULL
);
CREATE TABLE public.branch_role_assignments(
    church_id uuid NOT NULL,user_id uuid NOT NULL,role_code text NOT NULL,
    assignment_status text NOT NULL,revoked_at timestamptz
);
CREATE TABLE public.test_entitlements(church_id uuid PRIMARY KEY,is_entitled boolean NOT NULL);
CREATE TABLE public.test_finance_permissions(
    church_id uuid NOT NULL,user_id uuid NOT NULL,permission_key text NOT NULL,
    PRIMARY KEY(church_id,user_id,permission_key)
);

CREATE TABLE public.accounting_settings(church_id uuid PRIMARY KEY,functional_currency text NOT NULL);
CREATE TABLE public.accounting_funds(
    id uuid NOT NULL,church_id uuid NOT NULL,fund_name text NOT NULL,is_active boolean NOT NULL,
    PRIMARY KEY(church_id,id)
);
CREATE TABLE public.accounting_departments(
    id uuid NOT NULL,church_id uuid NOT NULL,department_name text NOT NULL,is_active boolean NOT NULL,
    PRIMARY KEY(church_id,id)
);
CREATE TABLE public.accounting_journals(
    id uuid NOT NULL,church_id uuid NOT NULL,description text NOT NULL,
    functional_currency text NOT NULL,status text NOT NULL,
    PRIMARY KEY(church_id,id)
);
CREATE TABLE public.accounting_accounts(
    id uuid NOT NULL,church_id uuid NOT NULL,account_type text NOT NULL,
    PRIMARY KEY(church_id,id)
);
CREATE TABLE public.accounting_journal_lines(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),church_id uuid NOT NULL,journal_id uuid NOT NULL,
    account_id uuid NOT NULL,fund_id uuid NOT NULL,debit_amount numeric(20,4) NOT NULL,
    credit_amount numeric(20,4) NOT NULL
);

CREATE OR REPLACE FUNCTION private.m2_finance_branch_member_is_active(p_user_id uuid,p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS(
        SELECT 1 FROM public.profiles p
        JOIN public.churches c ON c.id=p_church_id
        JOIN public.branch_memberships bm ON bm.user_id=p.id AND bm.church_id=p_church_id
        WHERE p.id=p_user_id AND p.status='active' AND NOT p.is_blocked
          AND c.status='approved' AND bm.membership_status='active'
          AND bm.profile_status_snapshot='active' AND bm.profile_is_blocked_snapshot IS FALSE
    );
$function$;

CREATE OR REPLACE FUNCTION private.m2_finance_user_has_branch_role(p_user_id uuid,p_church_id uuid,p_role_code text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT private.m2_finance_branch_member_is_active(p_user_id,p_church_id)
       AND EXISTS(SELECT 1 FROM public.branch_role_assignments a
        WHERE a.church_id=p_church_id AND a.user_id=p_user_id
          AND a.role_code=p_role_code AND a.assignment_status='active' AND a.revoked_at IS NULL);
$function$;

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(p_church_id uuid,p_at timestamptz)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS(SELECT 1 FROM public.test_entitlements WHERE church_id=p_church_id AND is_entitled);
$function$;

CREATE OR REPLACE FUNCTION public.has_church_financial_permission(p_church_id uuid,p_permission_key text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT private.m2_finance_branch_member_is_active(auth.uid(),p_church_id)
       AND EXISTS(SELECT 1 FROM public.test_finance_permissions f
        WHERE f.church_id=p_church_id AND f.user_id=auth.uid() AND f.permission_key=p_permission_key);
$function$;

CREATE OR REPLACE FUNCTION public.accounting_currency_minor_unit(p_currency_code text)
RETURNS smallint LANGUAGE sql STABLE
AS $function$
    SELECT CASE upper(p_currency_code) WHEN 'UGX' THEN 0 WHEN 'USD' THEN 2 ELSE 2 END::smallint;
$function$;

INSERT INTO public.churches VALUES
('00000000-0000-0000-0000-000000000001','approved'),
('00000000-0000-0000-0000-000000000002','approved');

INSERT INTO public.profiles(id,church_id,role,status,is_blocked,full_name,display_name) VALUES
('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','church_admin','active',false,'Branch Admin','Branch Admin'),
('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000001','member','active',false,'Member Applicant','Member Applicant'),
('10000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000001','member','active',false,'Assigned Caseworker','Assigned Caseworker'),
('10000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000001','pastor','active',false,'Independent Pastor','Independent Pastor'),
('10000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000001','member','active',false,'Finance Officer','Finance Officer'),
('10000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000002','member','active',false,'Other Branch Member','Other Branch Member');

INSERT INTO public.branch_memberships VALUES
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','active','active',false),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002','active','active',false),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000003','active','active',false),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000004','active','active',false),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','active','active',false),
('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000006','active','active',false);

INSERT INTO public.branch_role_assignments VALUES
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','branch_admin','active',NULL),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000004','pastor','active',NULL);

INSERT INTO public.test_entitlements VALUES
('00000000-0000-0000-0000-000000000001',true),
('00000000-0000-0000-0000-000000000002',true);

INSERT INTO public.accounting_settings VALUES
('00000000-0000-0000-0000-000000000001','UGX');

INSERT INTO public.accounting_funds VALUES
('20000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','Benevolence Fund',true);

INSERT INTO public.accounting_departments VALUES
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','Community Outreach',true);

INSERT INTO public.accounting_accounts VALUES
('40000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','expense');

INSERT INTO public.test_finance_permissions VALUES
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','accounting.funds.read'),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','accounting.departments.read'),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','accounting.journals.read'),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','accounting.funds.read'),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','accounting.journals.post');

\i supabase/migrations/20270101110000_benevolence_community_outreach_foundation.sql

-- Branch Admin creates a programme and the member can see only active programmes.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);

DO $programme$
DECLARE v_programme uuid;
BEGIN
    v_programme := public.benevolence_create_programme(
        '00000000-0000-0000-0000-000000000001','Community Support Fund','Practical assistance for approved community needs.'
    );
    PERFORM pg_catalog.set_config('test.programme_id',v_programme::text,false);
    IF (SELECT pg_catalog.count(*) FROM public.benevolence_list_financial_options('00000000-0000-0000-0000-000000000001')) <> 1 THEN
        RAISE EXCEPTION 'Expected one Finance-visible fund option.';
    END IF;

END;
$programme$;

-- Change the fixture entitlement as postgres, then re-enter the authenticated actor.
RESET ROLE;
UPDATE public.test_entitlements SET is_entitled=false
 WHERE church_id='00000000-0000-0000-0000-000000000001';
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);
DO $manager_entitlement_denial$
BEGIN
    BEGIN
        PERFORM public.benevolence_create_programme(
            '00000000-0000-0000-0000-000000000001','Paused branch programme','This should be denied without an active subscription entitlement.'
        );
        RAISE EXCEPTION 'Branch manager unexpectedly created a programme without subscription entitlement.';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$manager_entitlement_denial$;

RESET ROLE;
UPDATE public.test_entitlements SET is_entitled=true
 WHERE church_id='00000000-0000-0000-0000-000000000001';
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',false);

DO $member_submit$
DECLARE v_case uuid; v_reference text; v_count integer;
BEGIN
    SELECT case_id,case_reference INTO v_case,v_reference
      FROM public.benevolence_submit_request(
        '00000000-0000-0000-0000-000000000001',
        pg_catalog.current_setting('test.programme_id')::uuid,
        'food','standard',4,
        'The household has requested temporary food support while income is disrupted.'
      );
    PERFORM pg_catalog.set_config('test.nonfinancial_case',v_case::text,false);
    PERFORM pg_catalog.set_config('test.nonfinancial_reference',v_reference,false);
    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.benevolence_list_my_cases('00000000-0000-0000-0000-000000000001');
    IF v_count <> 1 THEN RAISE EXCEPTION 'Member should see exactly their own case.'; END IF;
    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.benevolence_list_programmes('00000000-0000-0000-0000-000000000001');
    IF v_count <> 1 THEN RAISE EXCEPTION 'Member should see active branch programmes.'; END IF;
END;
$member_submit$;

-- Branch Admin assigns an active branch worker; the caseworker receives one assigned case.
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);
DO $assign$
BEGIN
    PERFORM public.benevolence_assign_caseworker(
        pg_catalog.current_setting('test.nonfinancial_case')::uuid,
        '10000000-0000-0000-0000-000000000003'
    );
END;
$assign$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000004',false);
DO $assess_nonfinancial$
DECLARE v_award uuid; v_count integer;
BEGIN
    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.benevolence_list_staff_cases('00000000-0000-0000-0000-000000000001');
    IF v_count <> 1 THEN RAISE EXCEPTION 'Branch Pastor should see the branch-managed case.'; END IF;

    PERFORM public.benevolence_assess_case(
        pg_catalog.current_setting('test.nonfinancial_case')::uuid,
        'eligible','temporary_crisis','Basic needs verified by the assigned caseworker.'
    );
    v_award := public.benevolence_create_award(
        pg_catalog.current_setting('test.nonfinancial_case')::uuid,
        'food','Two family food parcels',NULL,NULL,2,'food parcel',NULL,NULL
    );
    PERFORM pg_catalog.set_config('test.nonfinancial_award',v_award::text,false);
END;
$assess_nonfinancial$;

-- An assigned caseworker without Finance permission cannot prepare a cash award.
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000003',false);
DO $financial_award_permission_denial$
DECLARE v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM public.benevolence_create_award(
            pg_catalog.current_setting('test.nonfinancial_case')::uuid,
            'financial','Cash support',500,'UGX',NULL,NULL,
            '20000000-0000-0000-0000-000000000001',NULL
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Caseworker unexpectedly prepared a financial award without Finance permission.'; END IF;
END;
$financial_award_permission_denial$;

-- The Pastor who assessed and prepared the award cannot approve that same case.
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000004',false);
DO $same_assessor_denial$
DECLARE v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM public.benevolence_decide_case(
            pg_catalog.current_setting('test.nonfinancial_case')::uuid,'approve','This decision must be independent.'
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'The assessor/award preparer unexpectedly approved their own case.'; END IF;
END;
$same_assessor_denial$;

-- A different Branch Admin can decide because they did not submit, assess or prepare the award.
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);
SELECT public.benevolence_decide_case(
    pg_catalog.current_setting('test.nonfinancial_case')::uuid,'approve','Independent Branch Admin approved the food support.'
);

-- Partial goods delivery is tracked; the case is fulfilled only after all units are delivered.
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000003',false);
SELECT public.benevolence_record_distribution(
    pg_catalog.current_setting('test.nonfinancial_award')::uuid,
    1,NULL,NULL,'goods','confirmed',NULL,'First parcel delivered.'
);
DO $partial_delivery$
DECLARE v_status text;
BEGIN
    SELECT award.status INTO v_status
      FROM public.benevolence_list_case_awards(pg_catalog.current_setting('test.nonfinancial_case')::uuid) AS award
     WHERE award.award_id=pg_catalog.current_setting('test.nonfinancial_award')::uuid;
    IF v_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'A partial distribution must not fulfil the award; got %.',v_status;
    END IF;
END;
$partial_delivery$;
SELECT public.benevolence_record_distribution(
    pg_catalog.current_setting('test.nonfinancial_award')::uuid,
    1,NULL,NULL,'goods','witnessed','10000000-0000-0000-0000-000000000002','Second parcel delivered and witnessed.'
);

-- A second case uses financial assistance. The branch manager prepares it;
-- the independent Pastor approves it; Finance sees only the anonymized handoff.
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',false);
DO $second_submit$
DECLARE v_case uuid; v_ref text;
BEGIN
    SELECT case_id,case_reference INTO v_case,v_ref
      FROM public.benevolence_submit_request(
        '00000000-0000-0000-0000-000000000001',
        pg_catalog.current_setting('test.programme_id')::uuid,
        'emergency_financial','urgent',2,
        'The household requires a short-term emergency contribution for basic living costs.'
      );
    PERFORM pg_catalog.set_config('test.financial_case',v_case::text,false);
    PERFORM pg_catalog.set_config('test.financial_reference',v_ref,false);
END;
$second_submit$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);
SELECT public.benevolence_assign_caseworker(
    pg_catalog.current_setting('test.financial_case')::uuid,'10000000-0000-0000-0000-000000000003'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000003',false);
SELECT public.benevolence_assess_case(
    pg_catalog.current_setting('test.financial_case')::uuid,'eligible','income_pressure','Temporary loss of household income.'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);
DO $financial_award$
DECLARE v_award uuid;
BEGIN
    v_award := public.benevolence_create_award(
        pg_catalog.current_setting('test.financial_case')::uuid,
        'financial','Emergency household assistance',500,'UGX',NULL,NULL,
        '20000000-0000-0000-0000-000000000001',
        '30000000-0000-0000-0000-000000000001'
    );
    PERFORM pg_catalog.set_config('test.financial_award',v_award::text,false);
END;
$financial_award$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000004',false);
SELECT public.benevolence_decide_case(
    pg_catalog.current_setting('test.financial_case')::uuid,'approve','Independent Pastor approved the emergency assistance.'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000005',false);
DO $finance_queue$
DECLARE v_count integer; v_ref text; v_amount numeric;
BEGIN
    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.benevolence_list_finance_handoffs('00000000-0000-0000-0000-000000000001');
    IF v_count <> 1 THEN RAISE EXCEPTION 'Finance should see one anonymous handoff.'; END IF;
    SELECT case_reference,amount INTO v_ref,v_amount
      FROM public.benevolence_list_finance_handoffs('00000000-0000-0000-0000-000000000001');
    IF v_ref <> pg_catalog.current_setting('test.financial_reference') OR v_amount <> 500 THEN
        RAISE EXCEPTION 'Finance handoff reference or amount was not returned correctly.';
    END IF;
    -- Finance has no case assignment and must not see beneficiary records.
    BEGIN
        PERFORM * FROM public.benevolence_list_staff_cases('00000000-0000-0000-0000-000000000001');
        RAISE EXCEPTION 'Finance officer unexpectedly accessed beneficiary case details.';
    EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
    END;
END;
$finance_queue$;

-- Journal linkage fails when the posted expense debit is not exactly the approved amount.
RESET ROLE;
INSERT INTO public.accounting_journals(id,church_id,description,functional_currency,status) VALUES
('50000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001',
 'Benevolence assistance ' || pg_catalog.current_setting('test.financial_reference'),'UGX','posted'),
('50000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000001',
 'Wrong amount ' || pg_catalog.current_setting('test.financial_reference'),'UGX','posted');

INSERT INTO public.accounting_journal_lines(church_id,journal_id,account_id,fund_id,debit_amount,credit_amount) VALUES
('00000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',500,0),
('00000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',499,0);

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000005',false);
DO $journal_link$
DECLARE v_handoff uuid; v_denied boolean := false;
BEGIN
    SELECT handoff_id INTO v_handoff
      FROM public.benevolence_list_finance_handoffs('00000000-0000-0000-0000-000000000001');
    BEGIN
        PERFORM public.benevolence_link_posted_journal(v_handoff,'50000000-0000-0000-0000-000000000002');
    EXCEPTION WHEN SQLSTATE '22023' THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Journal with the wrong expense amount was accepted.'; END IF;
    PERFORM public.benevolence_link_posted_journal(v_handoff,'50000000-0000-0000-0000-000000000001');
END;
$journal_link$;

-- Finance cannot see individual casework; the assigned caseworker can now confirm actual delivery.
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000003',false);
SELECT public.benevolence_record_distribution(
    pg_catalog.current_setting('test.financial_award')::uuid,
    NULL,500,'UGX','mobile_money','confirmed',NULL,'Assistance delivered after Accounting journal was posted and linked.'
);

DO $authenticated_private_denial$
DECLARE v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM private.benevolence_cases;
    EXCEPTION WHEN insufficient_privilege THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Direct private case table access was not denied.'; END IF;
END;
$authenticated_private_denial$;

RESET ROLE;
DO $final_assertions$
DECLARE v_case_status text; v_award_status text; v_count integer;
BEGIN
    SELECT status INTO v_case_status FROM private.benevolence_cases
     WHERE id=pg_catalog.current_setting('test.financial_case')::uuid;
    SELECT status INTO v_award_status FROM private.benevolence_awards
     WHERE id=pg_catalog.current_setting('test.financial_award')::uuid;
    IF v_case_status<>'fulfilled' OR v_award_status<>'fulfilled' THEN
        RAISE EXCEPTION 'Financial case/award should be fulfilled after linked journal and delivery.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM private.benevolence_audit_log
     WHERE action IN ('request_submitted','case_assessed','support_award_prepared','case_approve','support_distribution_recorded');
    IF v_count < 8 THEN RAISE EXCEPTION 'Expected append-only Benevolence audit evidence; found %.',v_count; END IF;
END;
$final_assertions$;

SET ROLE anon;
DO $anon_denial$
DECLARE v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM public.benevolence_list_programmes('00000000-0000-0000-0000-000000000001');
    EXCEPTION WHEN insufficient_privilege THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Anonymous Benevolence RPC access was not denied.'; END IF;
END;
$anon_denial$;
RESET ROLE;

DO $grant_assertions$
BEGIN
    IF has_function_privilege('anon','public.benevolence_list_programmes(uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'anon unexpectedly has Benevolence RPC access.';
    END IF;
    IF NOT has_function_privilege('authenticated','public.benevolence_list_programmes(uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'authenticated is missing the guarded Benevolence RPC grant.';
    END IF;
    IF has_table_privilege('authenticated','private.benevolence_cases','SELECT') THEN
        RAISE EXCEPTION 'authenticated unexpectedly has direct case table SELECT.';
    END IF;
    IF has_table_privilege('service_role','private.benevolence_cases','SELECT') THEN
        RAISE EXCEPTION 'service_role unexpectedly has direct case table SELECT.';
    END IF;
END;
$grant_assertions$;

SELECT 'Benevolence PostgreSQL 17 runtime contract passed.' AS result;
