-- Accounting subscription entitlement action-gate runtime contract.
-- Run only after canonical V4 migration replay in disposable PostgreSQL 17 CI.
-- All synthetic Auth, church, subscription, invoice, role and department rows roll back.

\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

DO $fixture_safety$
BEGIN
    IF CURRENT_USER <> 'postgres' THEN
        RAISE EXCEPTION 'Accounting subscription entitlement fixture must run as postgres in disposable CI';
    END IF;

    IF EXISTS (
        SELECT 1 FROM auth.users
        WHERE id IN (
            '80000000-0000-4000-8000-000000000101'::uuid,
            '80000000-0000-4000-8000-000000000102'::uuid
        )
    ) OR EXISTS (
        SELECT 1 FROM public.churches
        WHERE id='80000000-0000-4000-8000-000000000201'::uuid
           OR join_code='SUBENTITLEMENT2026'
    ) THEN
        RAISE EXCEPTION 'Accounting subscription fixture IDs already exist; refusing to overwrite data';
    END IF;
END;
$fixture_safety$;

-- Let the real Auth trigger create active application profiles.
INSERT INTO auth.users (
    instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
    raw_app_meta_data,raw_user_meta_data
) VALUES
    (NULL,'80000000-0000-4000-8000-000000000101','authenticated','authenticated',
     'subscription-gate-admin@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,
     '{"full_name":"Subscription Gate Finance Admin"}'::jsonb),
    (NULL,'80000000-0000-4000-8000-000000000102','authenticated','authenticated',
     'subscription-gate-viewer@example.invalid','',pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb,
     '{"full_name":"Subscription Gate Financial Viewer"}'::jsonb);

INSERT INTO public.churches (
    id,name,join_code,country_code,billing_currency,status,location,address
) VALUES (
    '80000000-0000-4000-8000-000000000201',
    'Disposable Accounting Subscription Gate Church',
    'SUBENTITLEMENT2026',
    'UG','UGX','approved','CI Fixture','Disposable PostgreSQL 17 only'
);

-- Link both profiles through the actual guarded church membership RPC.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('SUBENTITLEMENT2026');

SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
SELECT * FROM public.join_church_by_code('SUBENTITLEMENT2026');
RESET ROLE;

-- Give one user the Finance Administrator role and one the read-only Financial Viewer role.
INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT
    '80000000-0000-4000-8000-000000000201'::uuid,
    '80000000-0000-4000-8000-000000000101'::uuid,
    r.id,
    '80000000-0000-4000-8000-000000000101'::uuid,
    'Disposable subscription entitlement gate Finance Admin fixture'
FROM public.church_financial_roles r
WHERE r.role_code='finance_administrator' AND r.is_active IS TRUE;

INSERT INTO public.church_financial_user_roles (
    church_id,user_id,role_id,granted_by,grant_reason
)
SELECT
    '80000000-0000-4000-8000-000000000201'::uuid,
    '80000000-0000-4000-8000-000000000102'::uuid,
    r.id,
    '80000000-0000-4000-8000-000000000101'::uuid,
    'Disposable subscription entitlement gate read-only viewer fixture'
FROM public.church_financial_roles r
WHERE r.role_code='financial_viewer' AND r.is_active IS TRUE;

DO $role_fixture$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.church_financial_user_roles ur
        JOIN public.church_financial_roles r ON r.id=ur.role_id
        WHERE ur.church_id='80000000-0000-4000-8000-000000000201'::uuid
          AND ur.user_id='80000000-0000-4000-8000-000000000101'::uuid
          AND ur.revoked_at IS NULL
          AND r.role_code='finance_administrator'
    ) OR NOT EXISTS (
        SELECT 1
        FROM public.church_financial_user_roles ur
        JOIN public.church_financial_roles r ON r.id=ur.role_id
        WHERE ur.church_id='80000000-0000-4000-8000-000000000201'::uuid
          AND ur.user_id='80000000-0000-4000-8000-000000000102'::uuid
          AND ur.revoked_at IS NULL
          AND r.role_code='financial_viewer'
    ) THEN
        RAISE EXCEPTION 'Subscription gate Finance roles were not assigned by the disposable fixture';
    END IF;
END;
$role_fixture$;

INSERT INTO public.church_subscriptions (
    church_id,status,trial_starts_at,trial_ends_at,currency
) VALUES (
    '80000000-0000-4000-8000-000000000201'::uuid,
    'trial',
    pg_catalog.clock_timestamp() - INTERVAL '1 day',
    pg_catalog.clock_timestamp() + INTERVAL '30 days',
    'UGX'
);

INSERT INTO public.accounting_settings (
    church_id,functional_currency,timezone_name,setup_completed_at,setup_completed_by
) VALUES (
    '80000000-0000-4000-8000-000000000201'::uuid,
    'UGX','Africa/Kampala',pg_catalog.clock_timestamp(),
    '80000000-0000-4000-8000-000000000101'::uuid
);

-- A currently entitled trial permits financial actions.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
SELECT public.create_accounting_department(
    '80000000-0000-4000-8000-000000000201'::uuid,
    'TRIAL01','Subscription Trial Action','Active trial action gate test',NULL
) AS accounting_create_active_trial_action;
RESET ROLE;

-- Active paid period also remains entitled.
UPDATE public.church_subscriptions
   SET status='active',
       trial_starts_at=NULL,
       trial_ends_at=NULL,
       current_period_start=pg_catalog.clock_timestamp() - INTERVAL '1 day',
       current_period_end=pg_catalog.clock_timestamp() + INTERVAL '30 days'
 WHERE church_id='80000000-0000-4000-8000-000000000201'::uuid;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
SELECT public.create_accounting_department(
    '80000000-0000-4000-8000-000000000201'::uuid,
    'PAID01','Subscription Paid Action','Active paid period action gate test',NULL
) AS accounting_create_paid_action;
RESET ROLE;

-- A valid issued invoice grace period remains entitled.
UPDATE public.church_subscriptions
   SET status='past_due',
       current_period_start=NULL,
       current_period_end=NULL,
       grace_period_days=7
 WHERE church_id='80000000-0000-4000-8000-000000000201'::uuid;

INSERT INTO public.church_invoices (
    church_id,subscription_id,invoice_number,currency,
    billing_period_start,billing_period_end,member_count,included_members,
    additional_members,base_fee,additional_member_fee,additional_members_amount,
    total_amount,status,issued_at,due_at,billing_interval,subtotal_amount,
    discount_percentage,discount_amount,grace_period_days_snapshot,grace_expires_at,
    pricing_version
)
SELECT
    s.church_id,s.id,'SUB-GATE-GRACE-001',s.currency,
    pg_catalog.clock_timestamp() - INTERVAL '1 month',
    pg_catalog.clock_timestamp() + INTERVAL '1 day',
    1,s.included_members,0,s.base_fee,s.additional_member_fee,0,
    s.base_fee,'issued',pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp(),
    'monthly',s.base_fee,0,0,7,pg_catalog.clock_timestamp() + INTERVAL '7 days',
    s.pricing_version
FROM public.church_subscriptions s
WHERE s.church_id='80000000-0000-4000-8000-000000000201'::uuid;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
SELECT public.create_accounting_department(
    '80000000-0000-4000-8000-000000000201'::uuid,
    'GRACE01','Subscription Grace Action','Valid invoice grace period action gate test',NULL
) AS accounting_create_grace_period_action;
RESET ROLE;

-- Exempt subscriptions remain entitled by the canonical rule.
UPDATE public.church_subscriptions
   SET status='exempt',
       trial_starts_at=NULL,
       trial_ends_at=NULL,
       current_period_start=NULL,
       current_period_end=NULL
 WHERE church_id='80000000-0000-4000-8000-000000000201'::uuid;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
SELECT public.create_accounting_department(
    '80000000-0000-4000-8000-000000000201'::uuid,
    'EXEMPT01','Subscription Exempt Action','Exempt subscription action gate test',NULL
) AS accounting_create_exempt_action;
RESET ROLE;

-- A suspended subscription blocks every non-read Accounting permission.
UPDATE public.church_subscriptions
   SET status='suspended',
       trial_starts_at=NULL,
       trial_ends_at=NULL,
       current_period_start=NULL,
       current_period_end=NULL
 WHERE church_id='80000000-0000-4000-8000-000000000201'::uuid;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $suspended_subscription_denied$
DECLARE
    v_denied boolean:=false;
    v_message text;
BEGIN
    BEGIN
        PERFORM public.create_accounting_department(
            '80000000-0000-4000-8000-000000000201'::uuid,
            'SUSPEND01','Suspended Action','Must be denied while suspended',NULL
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied:=true;
        GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
    END;
    IF NOT v_denied OR v_message NOT ILIKE '%subscription%' THEN
        RAISE EXCEPTION 'suspended subscription denied: expected a subscription-specific authorization error; got %',v_message;
    END IF;
END;
$suspended_subscription_denied$;

-- An expired trial also blocks new actions but the read-only role can still
-- view its historical Trial Balance.
RESET ROLE;
UPDATE public.church_subscriptions
   SET status='trial',
       trial_starts_at=pg_catalog.clock_timestamp() - INTERVAL '31 days',
       trial_ends_at=pg_catalog.clock_timestamp() - INTERVAL '1 day',
       current_period_start=NULL,
       current_period_end=NULL
 WHERE church_id='80000000-0000-4000-8000-000000000201'::uuid;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $expired_trial_denied$
DECLARE
    v_denied boolean:=false;
    v_message text;
BEGIN
    BEGIN
        PERFORM public.create_accounting_department(
            '80000000-0000-4000-8000-000000000201'::uuid,
            'EXPIRED01','Expired Trial Action','Must be denied after trial expiry',NULL
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied:=true;
        GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
    END;
    IF NOT v_denied OR v_message NOT ILIKE '%subscription%' THEN
        RAISE EXCEPTION 'expired trial denied: expected a subscription-specific authorization error; got %',v_message;
    END IF;
END;
$expired_trial_denied$;

SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000102',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000102","role":"authenticated"}',true);
DO $historical_read_available$
DECLARE
    v_rows integer;
    v_entitled boolean;
BEGIN
    SELECT has_subscription_entitlement
      INTO v_entitled
      FROM public.get_my_subscription_entitlement();

    IF v_entitled IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Expired subscription should report no entitlement to the Financial Viewer.';
    END IF;

    SELECT count(*)::integer
      INTO v_rows
      FROM public.accounting_trial_balance(
          '80000000-0000-4000-8000-000000000201'::uuid,
          CURRENT_DATE - 30,
          CURRENT_DATE,
          NULL
      );

    IF v_rows < 1 THEN
        RAISE EXCEPTION 'Historical Trial Balance read remains available after subscription expiry.';
    END IF;

    IF public.has_church_financial_permission(
        '80000000-0000-4000-8000-000000000201'::uuid,
        'accounting.reports.read'
    ) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Historical read permissions must remain available without entitlement.';
    END IF;
END;
$historical_read_available$;
RESET ROLE;

-- An issued invoice whose grace window has expired is no longer entitled.
-- Issued invoice grace snapshots are immutable. Void the prior valid-grace
-- invoice, set the subscription's grace duration to zero, and issue a second
-- invoice whose authoritative snapshot expires at issuance time.
UPDATE public.church_invoices
   SET status='void'
 WHERE invoice_number='SUB-GATE-GRACE-001';
UPDATE public.church_subscriptions
   SET status='past_due',
       trial_starts_at=NULL,
       trial_ends_at=NULL,
       current_period_start=NULL,
       current_period_end=NULL,
       grace_period_days=0
 WHERE church_id='80000000-0000-4000-8000-000000000201'::uuid;

INSERT INTO public.church_invoices (
    church_id,subscription_id,invoice_number,currency,
    billing_period_start,billing_period_end,member_count,included_members,
    additional_members,base_fee,additional_member_fee,additional_members_amount,
    total_amount,status,billing_interval,subtotal_amount,
    discount_percentage,discount_amount,pricing_version
)
SELECT
    s.church_id,s.id,'SUB-GATE-EXPIRED-GRACE-001',s.currency,
    pg_catalog.clock_timestamp() - INTERVAL '2 months',
    pg_catalog.clock_timestamp() - INTERVAL '1 month',
    1,s.included_members,0,s.base_fee,s.additional_member_fee,0,
    s.base_fee,'issued','monthly',s.base_fee,0,0,s.pricing_version
FROM public.church_subscriptions s
WHERE s.church_id='80000000-0000-4000-8000-000000000201'::uuid;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','80000000-0000-4000-8000-000000000101',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"sub":"80000000-0000-4000-8000-000000000101","role":"authenticated"}',true);
DO $expired_grace_denied$
DECLARE
    v_denied boolean:=false;
    v_message text;
BEGIN
    BEGIN
        PERFORM public.create_accounting_department(
            '80000000-0000-4000-8000-000000000201'::uuid,
            'GRACEEXP01','Expired Grace Action','Must be denied after invoice grace expiry',NULL
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied:=true;
        GET STACKED DIAGNOSTICS v_message=MESSAGE_TEXT;
    END;
    IF NOT v_denied OR v_message NOT ILIKE '%subscription%' THEN
        RAISE EXCEPTION 'expired grace denied: expected a subscription-specific authorization error; got %',v_message;
    END IF;
END;
$expired_grace_denied$;
RESET ROLE;

SELECT 'Subscription entitlement action gate PostgreSQL contract passed' AS result;
ROLLBACK;
