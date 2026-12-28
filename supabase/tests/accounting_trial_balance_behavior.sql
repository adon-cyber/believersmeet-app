-- EXECUTABLE INTEGRATION TEST — FRESH DISPOSABLE SUPABASE DATABASE ONLY.
-- Run after all repository migrations, as database role postgres, with psql
-- ON_ERROR_STOP enabled. This script creates only fixed, clearly named test
-- users/churches/accounting rows. Every change, including auth signup-trigger
-- effects, is inside one transaction and is rolled back at the end.
-- Never run against Staging, Production, or a database containing real data.
-- This file has NOT been executed against PostgreSQL by the code reviewer.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $fixture_safety$
BEGIN
    IF CURRENT_USER <> 'postgres' THEN
        RAISE EXCEPTION 'Trial Balance behavior test must run as postgres in a disposable database';
    END IF;

    IF EXISTS (
        SELECT 1 FROM auth.users
         WHERE id IN (
             '10000000-0000-4000-8000-000000000101'::UUID,
             '10000000-0000-4000-8000-000000000102'::UUID,
             '10000000-0000-4000-8000-000000000103'::UUID,
             '10000000-0000-4000-8000-000000000104'::UUID
         )
    ) OR EXISTS (
        SELECT 1 FROM public.churches
         WHERE id IN (
             '10000000-0000-4000-8000-000000000201'::UUID,
             '10000000-0000-4000-8000-000000000202'::UUID
         )
    ) OR EXISTS (
        SELECT 1 FROM public.churches
         WHERE join_code IN ('TBJOINA2026', 'TBJOINB2026')
    ) OR EXISTS (
        SELECT 1 FROM public.profiles
         WHERE id IN (
             '10000000-0000-4000-8000-000000000101'::UUID,
             '10000000-0000-4000-8000-000000000102'::UUID,
             '10000000-0000-4000-8000-000000000103'::UUID,
             '10000000-0000-4000-8000-000000000104'::UUID
         )
    ) THEN
        RAISE EXCEPTION 'Trial Balance test fixture IDs already exist; refusing to overwrite any data';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.accounting_funds
         WHERE id IN (
             '10000000-0000-4000-8000-000000000301'::UUID,
             '10000000-0000-4000-8000-000000000302'::UUID,
             '10000000-0000-4000-8000-000000000303'::UUID
         )
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_accounts
         WHERE id BETWEEN '10000000-0000-4000-8000-000000000401'::UUID
                      AND '10000000-0000-4000-8000-000000000405'::UUID
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_periods
         WHERE id = '10000000-0000-4000-8000-000000000501'::UUID
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_journals
         WHERE id BETWEEN '10000000-0000-4000-8000-000000000601'::UUID
                      AND '10000000-0000-4000-8000-000000000615'::UUID
    ) THEN
        RAISE EXCEPTION 'Trial Balance test fixture IDs already exist in accounting tables; refusing to overwrite any data';
    END IF;
END;
$fixture_safety$;

-- Auth inserts intentionally invoke the repository's real handle_new_user
-- trigger. Synthetic users join only synthetic approved churches through the
-- canonical join_church_by_code RPC; no profile guards are bypassed.
INSERT INTO auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data
) VALUES
    (NULL, '10000000-0000-4000-8000-000000000101', 'authenticated', 'authenticated',
     'trial-balance-authorized@example.invalid', '', pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::JSONB, '{"full_name":"TB Authorized"}'::JSONB),
    (NULL, '10000000-0000-4000-8000-000000000102', 'authenticated', 'authenticated',
     'trial-balance-no-permission@example.invalid', '', pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::JSONB, '{"full_name":"TB Unauthorized"}'::JSONB),
    (NULL, '10000000-0000-4000-8000-000000000103', 'authenticated', 'authenticated',
     'trial-balance-other-church@example.invalid', '', pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::JSONB, '{"full_name":"TB Other Church"}'::JSONB),
    (NULL, '10000000-0000-4000-8000-000000000104', 'authenticated', 'authenticated',
     'trial-balance-financial-approver@example.invalid', '', pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::JSONB, '{"full_name":"TB Financial Approver"}'::JSONB);

DO $auth_profile_trigger_check$
BEGIN
    IF EXISTS (
        SELECT fixture.id
          FROM (VALUES
            ('10000000-0000-4000-8000-000000000101'::UUID),
            ('10000000-0000-4000-8000-000000000102'::UUID),
            ('10000000-0000-4000-8000-000000000103'::UUID),
            ('10000000-0000-4000-8000-000000000104'::UUID)
          ) AS fixture(id)
          LEFT JOIN public.profiles AS p ON p.id = fixture.id
         WHERE p.id IS NULL
            OR p.role IS DISTINCT FROM 'member'
            OR p.status IS DISTINCT FROM 'active'
            OR p.is_blocked IS DISTINCT FROM FALSE
    ) THEN
        RAISE EXCEPTION 'Auth handle_new_user() trigger did not create the expected active member profiles';
    END IF;
END;
$auth_profile_trigger_check$;

INSERT INTO public.churches (
    id, name, join_code, country_code, billing_currency, status,
    location, address, applicant_user_id
) VALUES
    ('10000000-0000-4000-8000-000000000201', 'TB Disposable Church A', 'TBJOINA2026',
     'UG', 'UGX', 'approved', 'Test City', 'Test Address', NULL),
    ('10000000-0000-4000-8000-000000000202', 'TB Disposable Church B', 'TBJOINB2026',
     'UG', 'UGX', 'approved', 'Test City', 'Test Address', NULL);
 
-- New Accounting actions require the canonical church subscription entitlement.
-- Give both disposable churches active trial windows so positive action cases
-- reach the role/maker-checker assertions instead of failing for missing billing.
INSERT INTO public.church_subscriptions (
    church_id,status,trial_starts_at,trial_ends_at,currency
) VALUES
    ('10000000-0000-4000-8000-000000000201'::uuid,'trial',
     pg_catalog.clock_timestamp() - INTERVAL '1 day',
     pg_catalog.clock_timestamp() + INTERVAL '30 days','UGX'),
    ('10000000-0000-4000-8000-000000000202'::uuid,'trial',
     pg_catalog.clock_timestamp() - INTERVAL '1 day',
     pg_catalog.clock_timestamp() + INTERVAL '30 days','UGX');


-- Link each synthetic member through the canonical guarded membership RPC.
-- handle_new_user() created active member profiles; join_church_by_code writes
-- a transaction-scoped private.profile_church_link_authorizations row, which
-- the protected profile trigger consumes during each church_id update.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000101', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000101","role":"authenticated"}', TRUE);
SELECT * FROM public.join_church_by_code('TBJOINA2026');

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000102', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000102","role":"authenticated"}', TRUE);
SELECT * FROM public.join_church_by_code('TBJOINA2026');

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000103', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000103","role":"authenticated"}', TRUE);
SELECT * FROM public.join_church_by_code('TBJOINB2026');

SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000104', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000104","role":"authenticated"}', TRUE);
SELECT * FROM public.join_church_by_code('TBJOINA2026');
RESET ROLE;

DO $profile_church_link_workflow_check$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM public.profiles AS p
         WHERE (p.id = '10000000-0000-4000-8000-000000000101'::UUID
                    AND p.church_id IS DISTINCT FROM '10000000-0000-4000-8000-000000000201'::UUID)
            OR (p.id = '10000000-0000-4000-8000-000000000102'::UUID
                    AND p.church_id IS DISTINCT FROM '10000000-0000-4000-8000-000000000201'::UUID)
            OR (p.id = '10000000-0000-4000-8000-000000000103'::UUID
                    AND p.church_id IS DISTINCT FROM '10000000-0000-4000-8000-000000000202'::UUID)
            OR (p.id = '10000000-0000-4000-8000-000000000104'::UUID
                    AND p.church_id IS DISTINCT FROM '10000000-0000-4000-8000-000000000201'::UUID)
    ) OR EXISTS (
        SELECT 1
          FROM private.profile_church_link_authorizations AS a
         WHERE a.backend_pid = pg_catalog.pg_backend_pid()
           AND a.transaction_id = pg_catalog.txid_current()
           AND a.target_profile_id IN (
               '10000000-0000-4000-8000-000000000101'::UUID,
               '10000000-0000-4000-8000-000000000102'::UUID,
               '10000000-0000-4000-8000-000000000103'::UUID,
               '10000000-0000-4000-8000-000000000104'::UUID
           )
    ) THEN
        RAISE EXCEPTION 'Guarded profile church linking did not complete through its transaction-scoped authorization rows';
    END IF;
END;
$profile_church_link_workflow_check$;

INSERT INTO public.church_financial_user_roles (
    church_id, user_id, role_id, granted_by, grant_reason
)
SELECT
    '10000000-0000-4000-8000-000000000201'::UUID,
    '10000000-0000-4000-8000-000000000101'::UUID,
    r.id,
    '10000000-0000-4000-8000-000000000101'::UUID,
    'Disposable Trial Balance test role assignment'
FROM public.church_financial_roles AS r
WHERE r.role_code = 'financial_viewer'
  AND r.is_active IS TRUE;

-- The authorized fixture also needs source-migration journal create, post,
-- and reverse permissions. A separate synthetic Church A member holds the
-- canonical Financial Approver role so approval uses an independent actor.
INSERT INTO public.church_financial_user_roles (
    church_id, user_id, role_id, granted_by, grant_reason
)
SELECT
    '10000000-0000-4000-8000-000000000201'::UUID,
    '10000000-0000-4000-8000-000000000101'::UUID,
    r.id,
    '10000000-0000-4000-8000-000000000101'::UUID,
    'Disposable Trial Balance journal workflow role assignment'
FROM public.church_financial_roles AS r
WHERE r.role_code = 'finance_administrator'
  AND r.is_active IS TRUE;

-- Test fixture assignment uses the canonical role-assignment table and its
-- church/user/role foreign keys. No permission mapping is inserted or changed.
INSERT INTO public.church_financial_user_roles (
    church_id, user_id, role_id, granted_by, grant_reason
)
SELECT
    '10000000-0000-4000-8000-000000000201'::UUID,
    '10000000-0000-4000-8000-000000000104'::UUID,
    r.id,
    '10000000-0000-4000-8000-000000000101'::UUID,
    'Disposable independent Trial Balance journal approver'
FROM public.church_financial_roles AS r
WHERE r.role_code = 'financial_approver'
  AND r.is_active IS TRUE;

DO $role_fixture_check$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.church_financial_user_roles AS ur
        JOIN public.church_financial_roles AS r ON r.id = ur.role_id
        WHERE ur.church_id = '10000000-0000-4000-8000-000000000201'::UUID
          AND ur.user_id = '10000000-0000-4000-8000-000000000101'::UUID
          AND ur.revoked_at IS NULL
          AND r.role_code = 'financial_viewer'
          AND EXISTS (
              SELECT 1 FROM public.church_financial_role_permissions AS rp
              WHERE rp.role_id = r.id
                AND rp.permission_key = 'accounting.reports.read'
          )
    ) THEN
        RAISE EXCEPTION 'Required seeded financial_viewer role or reports permission is unavailable';
    END IF;

    IF EXISTS (
        SELECT required.permission_key
          FROM (VALUES
              ('accounting.journals.create'),
              ('accounting.journals.post'),
              ('accounting.journals.reverse')
          ) AS required(permission_key)
         WHERE NOT EXISTS (
             SELECT 1
               FROM public.church_financial_roles AS r
               JOIN public.church_financial_user_roles AS ur ON ur.role_id = r.id
               JOIN public.church_financial_role_permissions AS rp ON rp.role_id = r.id
              WHERE r.role_code = 'finance_administrator'
                AND r.is_active IS TRUE
                AND ur.church_id = '10000000-0000-4000-8000-000000000201'::UUID
                AND ur.user_id = '10000000-0000-4000-8000-000000000101'::UUID
                AND ur.revoked_at IS NULL
                AND rp.permission_key = required.permission_key
         )
    ) THEN
        RAISE EXCEPTION 'Finance Administrator journal workflow permissions are unavailable';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.church_financial_roles AS r
          JOIN public.church_financial_user_roles AS ur ON ur.role_id = r.id
          JOIN public.church_financial_role_permissions AS rp ON rp.role_id = r.id
         WHERE r.role_code = 'financial_approver'
           AND r.is_active IS TRUE
           AND ur.church_id = '10000000-0000-4000-8000-000000000201'::UUID
           AND ur.user_id = '10000000-0000-4000-8000-000000000104'::UUID
           AND ur.revoked_at IS NULL
           AND rp.permission_key IN (
               'accounting.journals.approve',
               'accounting.reports.read'
           )
         GROUP BY ur.id
        HAVING pg_catalog.count(DISTINCT rp.permission_key) = 2
    ) THEN
        RAISE EXCEPTION 'Independent Financial Approver fixture or approval permission is unavailable';
    END IF;
END;
$role_fixture_check$;

INSERT INTO public.accounting_settings (
    church_id, functional_currency, setup_completed_at, journal_approval_threshold
)
VALUES
    ('10000000-0000-4000-8000-000000000201', 'UGX', pg_catalog.now(), 1000),
    ('10000000-0000-4000-8000-000000000202', 'UGX', pg_catalog.now(), 1000);

INSERT INTO public.accounting_funds (
    id, church_id, fund_code, fund_name, fund_type, is_default
) VALUES
    ('10000000-0000-4000-8000-000000000301', '10000000-0000-4000-8000-000000000201', 'TB-A', 'TB Fund A', 'unrestricted', TRUE),
    ('10000000-0000-4000-8000-000000000302', '10000000-0000-4000-8000-000000000201', 'TB-B', 'TB Fund B', 'unrestricted', FALSE),
    ('10000000-0000-4000-8000-000000000303', '10000000-0000-4000-8000-000000000202', 'TB-X', 'TB Other Church Fund', 'unrestricted', TRUE);

INSERT INTO public.accounting_accounts (
    id, church_id, account_code, account_name, account_type, normal_balance,
    allow_direct_posting, is_active
) VALUES
    ('10000000-0000-4000-8000-000000000401', '10000000-0000-4000-8000-000000000201', 'TB100', 'TB Cash', 'asset', 'debit', TRUE, TRUE),
    ('10000000-0000-4000-8000-000000000402', '10000000-0000-4000-8000-000000000201', 'TB200', 'TB Payables', 'liability', 'credit', TRUE, TRUE),
    ('10000000-0000-4000-8000-000000000403', '10000000-0000-4000-8000-000000000201', 'TB300', 'TB Zero Activity', 'asset', 'debit', TRUE, TRUE),
    ('10000000-0000-4000-8000-000000000404', '10000000-0000-4000-8000-000000000201', 'TB400', 'TB Inactive Historical', 'expense', 'debit', TRUE, TRUE),
    ('10000000-0000-4000-8000-000000000405', '10000000-0000-4000-8000-000000000201', 'TB500', 'TB Nonpostable Historical', 'expense', 'debit', TRUE, TRUE);

INSERT INTO public.accounting_periods (
    id, church_id, period_code, period_name, period_type, start_date, end_date, status
) VALUES (
    '10000000-0000-4000-8000-000000000501',
    '10000000-0000-4000-8000-000000000201',
    'TB-2025', 'TB Test Period 2025', 'annual', DATE '2025-01-01', DATE '2025-12-31', 'open'
);

-- Insert all journal headers as drafts so the source line mutation trigger
-- permits their controlled lines. Statuses are advanced only after line setup.
INSERT INTO public.accounting_journals (
    id, church_id, journal_number, period_id, journal_date, description,
    functional_currency, reversal_of_journal_id, status,
    total_debits, total_credits, approval_required
) VALUES
    ('10000000-0000-4000-8000-000000000601', '10000000-0000-4000-8000-000000000201', 'TB-J601', '10000000-0000-4000-8000-000000000501', DATE '2025-01-09', 'TB opening A', 'UGX', NULL, 'draft', 100, 100, FALSE),
    ('10000000-0000-4000-8000-000000000602', '10000000-0000-4000-8000-000000000201', 'TB-J602', '10000000-0000-4000-8000-000000000501', DATE '2025-01-09', 'TB opening B', 'UGX', NULL, 'draft', 40, 40, FALSE),
    ('10000000-0000-4000-8000-000000000603', '10000000-0000-4000-8000-000000000201', 'TB-J603', '10000000-0000-4000-8000-000000000501', DATE '2025-01-08', 'TB inactive history', 'UGX', NULL, 'draft', 5, 5, FALSE),
    ('10000000-0000-4000-8000-000000000604', '10000000-0000-4000-8000-000000000201', 'TB-J604', '10000000-0000-4000-8000-000000000501', DATE '2025-01-07', 'TB nonpostable history', 'UGX', NULL, 'draft', 5, 5, FALSE),
    ('10000000-0000-4000-8000-000000000605', '10000000-0000-4000-8000-000000000201', 'TB-J605', '10000000-0000-4000-8000-000000000501', DATE '2025-01-10', 'TB start boundary', 'UGX', NULL, 'draft', 10, 10, FALSE),
    ('10000000-0000-4000-8000-000000000606', '10000000-0000-4000-8000-000000000201', 'TB-J606', '10000000-0000-4000-8000-000000000501', DATE '2025-01-20', 'TB end boundary', 'UGX', NULL, 'draft', 20, 20, FALSE),
    ('10000000-0000-4000-8000-000000000607', '10000000-0000-4000-8000-000000000201', 'TB-J607', '10000000-0000-4000-8000-000000000501', DATE '2025-01-21', 'TB after end', 'UGX', NULL, 'draft', 999, 999, FALSE),
    ('10000000-0000-4000-8000-000000000608', '10000000-0000-4000-8000-000000000201', 'TB-J608', '10000000-0000-4000-8000-000000000501', DATE '2025-01-10', 'TB fund B period', 'UGX', NULL, 'draft', 3, 3, FALSE),
    ('10000000-0000-4000-8000-000000000609', '10000000-0000-4000-8000-000000000201', 'TB-J609', '10000000-0000-4000-8000-000000000501', DATE '2025-01-12', 'TB original for reversal request', 'UGX', NULL, 'draft', 7, 7, FALSE),
    ('10000000-0000-4000-8000-000000000610', '10000000-0000-4000-8000-000000000201', 'TB-J610', '10000000-0000-4000-8000-000000000501', DATE '2025-01-15', 'TB unrelated draft excluded', 'UGX', NULL, 'draft', 7, 7, FALSE),
    ('10000000-0000-4000-8000-000000000611', '10000000-0000-4000-8000-000000000201', 'TB-J611', '10000000-0000-4000-8000-000000000501', DATE '2025-01-12', 'TB draft excluded', 'UGX', NULL, 'draft', 100, 100, FALSE),
    ('10000000-0000-4000-8000-000000000612', '10000000-0000-4000-8000-000000000201', 'TB-J612', '10000000-0000-4000-8000-000000000501', DATE '2025-01-12', 'TB excluded draft A', 'UGX', NULL, 'draft', 100, 100, FALSE),
    ('10000000-0000-4000-8000-000000000613', '10000000-0000-4000-8000-000000000201', 'TB-J613', '10000000-0000-4000-8000-000000000501', DATE '2025-01-12', 'TB excluded draft B', 'UGX', NULL, 'draft', 100, 100, FALSE),
    ('10000000-0000-4000-8000-000000000614', '10000000-0000-4000-8000-000000000201', 'TB-J614', '10000000-0000-4000-8000-000000000501', DATE '2025-01-12', 'TB excluded draft C', 'UGX', NULL, 'draft', 100, 100, FALSE);

INSERT INTO public.accounting_journal_lines (
    church_id, journal_id, line_number, account_id, fund_id, debit_amount, credit_amount
)
SELECT
    '10000000-0000-4000-8000-000000000201'::UUID,
    l.journal_id,
    l.line_number,
    l.account_id,
    l.fund_id,
    l.debit_amount,
    l.credit_amount
FROM (VALUES
    ('10000000-0000-4000-8000-000000000601'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 100::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000601'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 100::NUMERIC),
    ('10000000-0000-4000-8000-000000000602'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000302'::UUID, 40::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000602'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000302'::UUID, 0::NUMERIC, 40::NUMERIC),
    ('10000000-0000-4000-8000-000000000603'::UUID, 1, '10000000-0000-4000-8000-000000000404'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 5::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000603'::UUID, 2, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 5::NUMERIC),
    ('10000000-0000-4000-8000-000000000604'::UUID, 1, '10000000-0000-4000-8000-000000000405'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 5::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000604'::UUID, 2, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 5::NUMERIC),
    ('10000000-0000-4000-8000-000000000605'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 10::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000605'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 10::NUMERIC),
    ('10000000-0000-4000-8000-000000000606'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 20::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000606'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 20::NUMERIC),
    ('10000000-0000-4000-8000-000000000607'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 999::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000607'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 999::NUMERIC),
    ('10000000-0000-4000-8000-000000000608'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000302'::UUID, 3::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000608'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000302'::UUID, 0::NUMERIC, 3::NUMERIC),
    ('10000000-0000-4000-8000-000000000609'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 7::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000609'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 7::NUMERIC),
    ('10000000-0000-4000-8000-000000000610'::UUID, 1, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 7::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000610'::UUID, 2, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 7::NUMERIC),
    ('10000000-0000-4000-8000-000000000611'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 100::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000611'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 100::NUMERIC),
    ('10000000-0000-4000-8000-000000000612'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 100::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000612'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 100::NUMERIC),
    ('10000000-0000-4000-8000-000000000613'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 100::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000613'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 100::NUMERIC),
    ('10000000-0000-4000-8000-000000000614'::UUID, 1, '10000000-0000-4000-8000-000000000401'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 100::NUMERIC, 0::NUMERIC),
    ('10000000-0000-4000-8000-000000000614'::UUID, 2, '10000000-0000-4000-8000-000000000402'::UUID, '10000000-0000-4000-8000-000000000301'::UUID, 0::NUMERIC, 100::NUMERIC)
) AS l(journal_id, line_number, account_id, fund_id, debit_amount, credit_amount);

-- The source submit RPC permits only the draft creator to submit.
UPDATE public.accounting_journals
   SET created_by = '10000000-0000-4000-8000-000000000101'::UUID
 WHERE id BETWEEN '10000000-0000-4000-8000-000000000601'::UUID
               AND '10000000-0000-4000-8000-000000000610'::UUID;

-- Exercise source journal posting and reversal creation as an authenticated
-- finance administrator. The submitted reversal is approved by a separate
-- synthetic Financial Approver below, then posted through the source RPC.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000101', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000101","role":"authenticated"}', TRUE);

DO $post_reporting_fixtures$
DECLARE
    v_journal_id UUID;
BEGIN
    FOR v_journal_id IN
        SELECT j.id
          FROM public.accounting_journals AS j
         WHERE j.id BETWEEN '10000000-0000-4000-8000-000000000601'::UUID
                        AND '10000000-0000-4000-8000-000000000609'::UUID
         ORDER BY j.id
    LOOP
        PERFORM public.accounting_submit_journal(v_journal_id);
        PERFORM public.accounting_post_journal(v_journal_id);
    END LOOP;
END;
$post_reporting_fixtures$;

-- These accounts accepted valid posted history while active and postable.
-- Their current flags are then changed to exercise legacy-account inclusion.
RESET ROLE;
UPDATE public.accounting_accounts
   SET is_active = FALSE
 WHERE id = '10000000-0000-4000-8000-000000000404'::UUID;
UPDATE public.accounting_accounts
   SET allow_direct_posting = FALSE
 WHERE id = '10000000-0000-4000-8000-000000000405'::UUID;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000101', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000101","role":"authenticated"}', TRUE);
SELECT public.accounting_reverse_journal(
    '10000000-0000-4000-8000-000000000609'::UUID,
    DATE '2025-01-15',
    'Disposable Trial Balance lifecycle reversal'
);

DO $authorized_behavior_tests$
DECLARE
    v_row RECORD;
    v_total RECORD;
    v_count INTEGER;
    v_rejected BOOLEAN;
    v_error TEXT;
BEGIN
    -- Opening amount includes only pre-start ledger history. Start and end
    -- journals are included in period; the day after end is excluded.
    SELECT * INTO v_row
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb
     WHERE tb.account_id = '10000000-0000-4000-8000-000000000401';
    IF NOT FOUND OR v_row.opening_debit <> 90 OR v_row.opening_credit <> 0
       OR v_row.period_debits <> 37 OR v_row.period_credits <> 0
       OR v_row.closing_debit <> 127 OR v_row.closing_credit <> 0 THEN
        RAISE EXCEPTION 'Fund A cash boundary/opening/closing assertion failed: %', row_to_json(v_row);
    END IF;

    SELECT * INTO v_row
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb
     WHERE tb.account_id = '10000000-0000-4000-8000-000000000402';
    IF NOT FOUND OR v_row.opening_debit <> 0 OR v_row.opening_credit <> 100
       OR v_row.period_debits <> 0 OR v_row.period_credits <> 37
       OR v_row.closing_debit <> 0 OR v_row.closing_credit <> 137 THEN
        RAISE EXCEPTION 'Fund A payable boundary/opening/closing assertion failed: %', row_to_json(v_row);
    END IF;

    -- Active/postable zero-account and inactive/non-postable activity inclusion.
    SELECT count(*) INTO v_count
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20', NULL
      ) AS tb
     WHERE tb.account_id = '10000000-0000-4000-8000-000000000403'
       AND tb.opening_debit = 0 AND tb.opening_credit = 0
       AND tb.period_debits = 0 AND tb.period_credits = 0
       AND tb.closing_debit = 0 AND tb.closing_credit = 0;
    IF v_count <> 1 THEN RAISE EXCEPTION 'Active zero-activity account was not returned with zero balances'; END IF;

    SELECT count(*) INTO v_count
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20', NULL
      ) AS tb
     WHERE tb.account_id IN (
         '10000000-0000-4000-8000-000000000404'::UUID,
         '10000000-0000-4000-8000-000000000405'::UUID
     );
    IF v_count <> 2 THEN RAISE EXCEPTION 'Inactive/non-postable accounts with historical activity were omitted'; END IF;

    SELECT * INTO v_row
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20', NULL
      ) AS tb
     WHERE tb.account_id = '10000000-0000-4000-8000-000000000404';
    IF NOT FOUND OR v_row.opening_debit <> 5 OR v_row.opening_credit <> 0
       OR v_row.period_debits <> 0 OR v_row.period_credits <> 0
       OR v_row.closing_debit <> 5 OR v_row.closing_credit <> 0 THEN
        RAISE EXCEPTION 'Inactive account 404 balances were incorrect: %', row_to_json(v_row);
    END IF;

    SELECT * INTO v_row
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20', NULL
      ) AS tb
     WHERE tb.account_id = '10000000-0000-4000-8000-000000000405';
    IF NOT FOUND OR v_row.opening_debit <> 5 OR v_row.opening_credit <> 0
       OR v_row.period_debits <> 0 OR v_row.period_credits <> 0
       OR v_row.closing_debit <> 5 OR v_row.closing_credit <> 0 THEN
        RAISE EXCEPTION 'Non-postable account 405 balances were incorrect: %', row_to_json(v_row);
    END IF;

    -- Fund B proves opening, period, and closing are isolated from Fund A.
    SELECT * INTO v_row
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000302'
      ) AS tb
     WHERE tb.account_id = '10000000-0000-4000-8000-000000000401';
    IF NOT FOUND OR v_row.opening_debit <> 40 OR v_row.opening_credit <> 0
       OR v_row.period_debits <> 3 OR v_row.period_credits <> 0
       OR v_row.closing_debit <> 43 OR v_row.closing_credit <> 0 THEN
        RAISE EXCEPTION 'Fund B balances were not isolated correctly: %', row_to_json(v_row);
    END IF;

    SELECT * INTO v_row
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000302'
      ) AS tb
     WHERE tb.account_id = '10000000-0000-4000-8000-000000000402';
    IF NOT FOUND OR v_row.opening_debit <> 0 OR v_row.opening_credit <> 40
       OR v_row.period_debits <> 0 OR v_row.period_credits <> 3
       OR v_row.closing_debit <> 0 OR v_row.closing_credit <> 43 THEN
        RAISE EXCEPTION 'Fund B payable balances were not isolated correctly: %', row_to_json(v_row);
    END IF;

    -- Only the source-posted original journal affects this report. The
    -- reversal RPC creates a submitted reversal, which is excluded until an
    -- authorized independent approver can approve and post it.
    SELECT * INTO v_total
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb
     WHERE tb.row_kind = 'total';
    IF NOT FOUND OR v_total.opening_debit <> 100 OR v_total.opening_credit <> 100
       OR v_total.period_debits <> 37 OR v_total.period_credits <> 37
       OR v_total.closing_debit <> 137 OR v_total.closing_credit <> 137
       OR v_total.is_balanced IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Fund A TOTAL row or reversal/status calculations failed: %', row_to_json(v_total);
    END IF;

    SELECT count(*) INTO v_count
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20', NULL
      ) AS tb WHERE tb.row_kind = 'total';
    IF v_count <> 1 THEN RAISE EXCEPTION 'RPC did not return exactly one TOTAL row'; END IF;

    -- Cross-church fund identifiers must be rejected, even for an authorized
    -- actor requesting their own church's report.
    v_rejected := FALSE;
    v_error := NULL;
    BEGIN
        PERFORM 1 FROM public.accounting_trial_balance(
            '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
            '10000000-0000-4000-8000-000000000303'
        );
    EXCEPTION WHEN SQLSTATE '22023' THEN
        v_rejected := TRUE;
        v_error := SQLERRM;
    END;
    IF NOT v_rejected OR v_error <> 'Selected fund does not belong to this church.' THEN
        RAISE EXCEPTION 'Cross-church fund rejection did not report the expected RPC error (state 22023, message: %)', v_error;
    END IF;

END;
$authorized_behavior_tests$;

RESET ROLE;

-- Verify the source reversal RPC created a submitted reversal and exact inverse
-- lines. A separate synthetic Financial Approver will approve it below.
DO $reversal_creation_verification$
DECLARE
    v_reversal_id UUID;
    v_line_count INTEGER;
BEGIN
    SELECT j.id INTO v_reversal_id
      FROM public.accounting_journals AS j
     WHERE j.church_id = '10000000-0000-4000-8000-000000000201'::UUID
       AND j.reversal_of_journal_id = '10000000-0000-4000-8000-000000000609'::UUID
       AND j.source_type = 'manual_reversal'
       AND j.status = 'submitted';

    IF v_reversal_id IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.accounting_journals AS j
         WHERE j.id = '10000000-0000-4000-8000-000000000609'::UUID
           AND j.status = 'posted'
    ) THEN
        RAISE EXCEPTION 'Source reversal RPC did not leave the original posted and reversal submitted';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER INTO v_line_count
      FROM public.accounting_journal_lines AS l
     WHERE l.church_id = '10000000-0000-4000-8000-000000000201'::UUID
       AND l.journal_id = v_reversal_id;
    IF v_line_count <> 2 OR EXISTS (
        SELECT 1
          FROM public.accounting_journal_lines AS original_line
          LEFT JOIN public.accounting_journal_lines AS reversal_line
            ON reversal_line.church_id = original_line.church_id
           AND reversal_line.journal_id = v_reversal_id
           AND reversal_line.line_number = original_line.line_number
           AND reversal_line.account_id = original_line.account_id
           AND reversal_line.fund_id = original_line.fund_id
           AND reversal_line.debit_amount = original_line.credit_amount
           AND reversal_line.credit_amount = original_line.debit_amount
         WHERE original_line.church_id = '10000000-0000-4000-8000-000000000201'::UUID
           AND original_line.journal_id = '10000000-0000-4000-8000-000000000609'::UUID
           AND reversal_line.id IS NULL
    ) THEN
        RAISE EXCEPTION 'Source reversal RPC did not create the expected inverse journal lines';
    END IF;
END;
$reversal_creation_verification$;

-- Approve as a different authenticated Church A member holding the canonical
-- Financial Approver role. The original creator cannot approve this journal.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000104', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000104","role":"authenticated"}', TRUE);
DO $approved_reversal_exclusion_test$
DECLARE
    v_reversal_id UUID;
    v_status TEXT;
    v_approved_by UUID;
    v_total RECORD;
BEGIN
    SELECT j.id INTO v_reversal_id
      FROM public.accounting_journals AS j
     WHERE j.church_id = '10000000-0000-4000-8000-000000000201'::UUID
       AND j.reversal_of_journal_id = '10000000-0000-4000-8000-000000000609'::UUID
       AND j.status = 'submitted';

    IF v_reversal_id IS NULL THEN
        RAISE EXCEPTION 'Submitted reversal fixture was not available to the independent approver';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_journals AS j
         WHERE j.id = v_reversal_id
           AND j.created_by = '10000000-0000-4000-8000-000000000101'::UUID
    ) THEN
        RAISE EXCEPTION 'Reversal creator fixture is not the separate Finance Administrator';
    END IF;

    PERFORM public.accounting_approve_journal(v_reversal_id);

    SELECT j.status, j.approved_by
      INTO v_status, v_approved_by
      FROM public.accounting_journals AS j
     WHERE j.id = v_reversal_id;
    IF v_status IS DISTINCT FROM 'approved'
       OR v_approved_by IS DISTINCT FROM '10000000-0000-4000-8000-000000000104'::UUID THEN
        RAISE EXCEPTION 'Independent approval did not transition the reversal to approved';
    END IF;

    SELECT * INTO v_total
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb
     WHERE tb.row_kind = 'total';

    IF NOT FOUND OR v_total.opening_debit <> 100 OR v_total.opening_credit <> 100
       OR v_total.period_debits <> 37 OR v_total.period_credits <> 37
       OR v_total.closing_debit <> 137 OR v_total.closing_credit <> 137
       OR v_total.is_balanced IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Trial Balance included an approved but unposted reversal: %', row_to_json(v_total);
    END IF;
END;
$approved_reversal_exclusion_test$;

-- Post the approved reversal through the canonical RPC as its original
-- creator, who has posting but not approval permission.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000101', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000101","role":"authenticated"}', TRUE);
DO $posted_reversal_reporting_test$
DECLARE
    v_reversal_id UUID;
    v_original_status TEXT;
    v_reversal_status TEXT;
    v_row RECORD;
    v_total RECORD;
BEGIN
    SELECT j.id INTO v_reversal_id
      FROM public.accounting_journals AS j
     WHERE j.church_id = '10000000-0000-4000-8000-000000000201'::UUID
       AND j.reversal_of_journal_id = '10000000-0000-4000-8000-000000000609'::UUID
       AND j.status = 'approved';
    IF v_reversal_id IS NULL THEN
        RAISE EXCEPTION 'Approved reversal fixture was not available for posting';
    END IF;

    PERFORM public.accounting_post_journal(v_reversal_id);

    SELECT j.status INTO v_original_status
      FROM public.accounting_journals AS j
     WHERE j.id = '10000000-0000-4000-8000-000000000609'::UUID;
    SELECT j.status INTO v_reversal_status
      FROM public.accounting_journals AS j
     WHERE j.id = v_reversal_id;
    IF v_original_status IS DISTINCT FROM 'reversed'
       OR v_reversal_status IS DISTINCT FROM 'posted' THEN
        RAISE EXCEPTION 'Posting reversal did not mark original reversed and reversal posted';
    END IF;

    SELECT * INTO v_row
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb
     WHERE tb.account_id = '10000000-0000-4000-8000-000000000401';
    IF NOT FOUND OR v_row.opening_debit <> 90 OR v_row.opening_credit <> 0
       OR v_row.period_debits <> 37 OR v_row.period_credits <> 7
       OR v_row.closing_debit <> 120 OR v_row.closing_credit <> 0 THEN
        RAISE EXCEPTION 'Cash Trial Balance did not include both reversed original and posted reversal: %', row_to_json(v_row);
    END IF;

    SELECT * INTO v_row
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb
     WHERE tb.account_id = '10000000-0000-4000-8000-000000000402';
    IF NOT FOUND OR v_row.opening_debit <> 0 OR v_row.opening_credit <> 100
       OR v_row.period_debits <> 7 OR v_row.period_credits <> 37
       OR v_row.closing_debit <> 0 OR v_row.closing_credit <> 130 THEN
        RAISE EXCEPTION 'Payables Trial Balance did not include both reversed original and posted reversal: %', row_to_json(v_row);
    END IF;

    SELECT * INTO v_total
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb
     WHERE tb.row_kind = 'total';
    IF NOT FOUND OR v_total.opening_debit <> 100 OR v_total.opening_credit <> 100
       OR v_total.period_debits <> 44 OR v_total.period_credits <> 44
       OR v_total.closing_debit <> 130 OR v_total.closing_credit <> 130
       OR v_total.is_balanced IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'TOTAL did not include reversed original and posted reversal: %', row_to_json(v_total);
    END IF;

    -- Jan 10 is inclusive, and the reversed original dated Jan 12 remains in
    -- the ledger even though its reversal is dated after this range.
    SELECT * INTO v_total
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-14',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb
     WHERE tb.row_kind = 'total';
    IF NOT FOUND OR v_total.opening_debit <> 100 OR v_total.opening_credit <> 100
       OR v_total.period_debits <> 17 OR v_total.period_credits <> 17
       OR v_total.closing_debit <> 117 OR v_total.closing_credit <> 117
       OR v_total.is_balanced IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Pre-reversal reporting boundary did not include the reversed original correctly: %', row_to_json(v_total);
    END IF;

    -- Jan 15 (reversal date) and Jan 20 (end date) are inclusive. Opening
    -- balances include the original dated Jan 12; period includes its reversal.
    SELECT * INTO v_total
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-15', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb
     WHERE tb.row_kind = 'total';
    IF NOT FOUND OR v_total.opening_debit <> 117 OR v_total.opening_credit <> 117
       OR v_total.period_debits <> 27 OR v_total.period_credits <> 27
       OR v_total.closing_debit <> 130 OR v_total.closing_credit <> 130
       OR v_total.is_balanced IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Reversal/start/end reporting boundaries were not inclusive and balanced: %', row_to_json(v_total);
    END IF;
END;
$posted_reversal_reporting_test$;

-- Journal 610 is a separate posted original used to exercise the legitimate
-- submitted-reversal cancellation path without undoing journal 609's posting.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000101', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000101","role":"authenticated"}', TRUE);
DO $voided_reversal_reporting_test$
DECLARE
    v_reversal_id UUID;
    v_status TEXT;
    v_original_status TEXT;
    v_total RECORD;
BEGIN
    PERFORM public.accounting_submit_journal('10000000-0000-4000-8000-000000000610'::UUID);
    PERFORM public.accounting_post_journal('10000000-0000-4000-8000-000000000610'::UUID);

    SELECT * INTO v_total
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb WHERE tb.row_kind = 'total';
    IF NOT FOUND OR v_total.period_debits <> 51 OR v_total.period_credits <> 51
       OR v_total.closing_debit <> 123 OR v_total.closing_credit <> 123 THEN
        RAISE EXCEPTION 'Void-test baseline journal did not post with expected Trial Balance totals: %', row_to_json(v_total);
    END IF;

    v_reversal_id := public.accounting_reverse_journal(
        '10000000-0000-4000-8000-000000000610'::UUID,
        DATE '2025-01-16',
        'Disposable Trial Balance void-path reversal'
    );
    PERFORM public.accounting_void_unposted_reversal(
        v_reversal_id,
        'Disposable test cancellation of unposted reversal'
    );

    SELECT j.status INTO v_status
      FROM public.accounting_journals AS j
     WHERE j.id = v_reversal_id;
    IF v_status IS DISTINCT FROM 'voided' THEN
        RAISE EXCEPTION 'Cancellation RPC did not transition its reversal to voided';
    END IF;

    SELECT j.status INTO v_original_status
      FROM public.accounting_journals AS j
     WHERE j.id = '10000000-0000-4000-8000-000000000610'::UUID;
    IF v_original_status IS DISTINCT FROM 'posted' THEN
        RAISE EXCEPTION 'Voiding the unposted reversal changed the posted original journal';
    END IF;

    SELECT * INTO v_total
      FROM public.accounting_trial_balance(
          '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20',
          '10000000-0000-4000-8000-000000000301'
      ) AS tb WHERE tb.row_kind = 'total';
    IF NOT FOUND OR v_total.period_debits <> 51 OR v_total.period_credits <> 51
       OR v_total.closing_debit <> 123 OR v_total.closing_credit <> 123
       OR v_total.is_balanced IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Trial Balance included the source-voided unposted reversal: %', row_to_json(v_total);
    END IF;
END;
$voided_reversal_reporting_test$;

RESET ROLE;

DO $invalid_date_test$
DECLARE
    v_error TEXT;
BEGIN
    BEGIN
        PERFORM 1 FROM public.accounting_trial_balance(
            '10000000-0000-4000-8000-000000000201', DATE '2025-01-20', DATE '2025-01-10', NULL
        );
        RAISE EXCEPTION 'Invalid reporting date range was accepted';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    END;
    IF v_error <> 'Reporting start date cannot be after reporting end date.' THEN
        RAISE EXCEPTION 'Invalid date range failed for an unexpected reason: %', v_error;
    END IF;
END;
$invalid_date_test$;

RESET ROLE;
DELETE FROM public.accounting_settings
 WHERE church_id = '10000000-0000-4000-8000-000000000201'::UUID;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000101', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000101","role":"authenticated"}', TRUE);
DO $missing_settings_test$
DECLARE
    v_error TEXT;
BEGIN
    BEGIN
        PERFORM 1 FROM public.accounting_trial_balance(
            '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20', NULL
        );
        RAISE EXCEPTION 'Missing accounting settings were accepted';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    END;
    IF v_error <> 'Initialized accounting settings and functional currency were not found.' THEN
        RAISE EXCEPTION 'Missing settings failed for an unexpected reason: %', v_error;
    END IF;
END;
$missing_settings_test$;
RESET ROLE;
INSERT INTO public.accounting_settings (
    church_id, functional_currency, setup_completed_at, journal_approval_threshold
) VALUES (
    '10000000-0000-4000-8000-000000000201', 'UGX', pg_catalog.now(), 1000
);

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"role":"authenticated"}', TRUE);
DO $null_identity_test$
DECLARE
    v_error TEXT;
BEGIN
    BEGIN
        PERFORM 1 FROM public.accounting_trial_balance(
            '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20', NULL
        );
        RAISE EXCEPTION 'Null authenticated identity was accepted';
    EXCEPTION WHEN SQLSTATE '42501' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    END;
    IF v_error <> 'Authentication and church are required.' THEN
        RAISE EXCEPTION 'Null identity failed for an unexpected reason: %', v_error;
    END IF;
END;
$null_identity_test$;

-- Return to the original postgres session authorization for fixture DML.
RESET ROLE;

-- Add malformed legacy history as postgres only after normal balance
-- expectations have passed, then verify the real RPC rejects currency mixing.
INSERT INTO public.accounting_journals (
    id, church_id, journal_number, period_id, journal_date, description,
    functional_currency, status, total_debits, total_credits,
    approval_required, posted_at
) VALUES (
    '10000000-0000-4000-8000-000000000615',
    '10000000-0000-4000-8000-000000000201', 'TB-J615',
    '10000000-0000-4000-8000-000000000501', DATE '2025-01-05',
    'TB mismatched currency history', 'USD', 'posted', 0, 0, FALSE, pg_catalog.now()
);

-- Exercise the reporting RPC again under the real authenticated role and the
-- authorized synthetic user's JWT after creating the privileged fixture.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000101', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000101","role":"authenticated"}', TRUE);
DO $currency_mismatch_test$
DECLARE v_error TEXT;
BEGIN
    BEGIN
        PERFORM 1 FROM public.accounting_trial_balance(
            '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20', NULL
        );
    EXCEPTION WHEN SQLSTATE '55000' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    END;
    IF v_error <> 'Posted journal history contains a different functional currency. A Trial Balance cannot safely combine those amounts.' THEN
        RAISE EXCEPTION 'Currency mismatch failed for an unexpected reason: %', v_error;
    END IF;
END;
$currency_mismatch_test$;

RESET ROLE;

-- Missing-permission user belongs to Church A; Church A's authorized user is
-- also prevented from reading Church B by the server-side church check.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000102', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000102","role":"authenticated"}', TRUE);
DO $unauthorized_same_church$
DECLARE v_error TEXT;
BEGIN
    BEGIN
        PERFORM 1 FROM public.accounting_trial_balance(
            '10000000-0000-4000-8000-000000000201', DATE '2025-01-10', DATE '2025-01-20', NULL
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    END;
    IF v_error <> 'Required church financial permission is not active.' THEN
        RAISE EXCEPTION 'Missing reports permission failed for an unexpected reason: %', v_error;
    END IF;
END;
$unauthorized_same_church$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000101', TRUE);
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-000000000101","role":"authenticated"}', TRUE);
DO $unauthorized_other_church$
DECLARE v_error TEXT;
BEGIN
    IF public.has_church_financial_permission(
        '10000000-0000-4000-8000-000000000202'::UUID,
        'accounting.reports.read'
    ) IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Fixture user unexpectedly has reports permission through membership in Church B';
    END IF;

    BEGIN
        PERFORM 1 FROM public.accounting_trial_balance(
            '10000000-0000-4000-8000-000000000202', DATE '2025-01-10', DATE '2025-01-20', NULL
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
    END;
    IF v_error <> 'Required church financial permission is not active.' THEN
        RAISE EXCEPTION 'Cross-church access failed for an unexpected reason: %', v_error;
    END IF;
END;
$unauthorized_other_church$;

RESET ROLE;
ROLLBACK;
