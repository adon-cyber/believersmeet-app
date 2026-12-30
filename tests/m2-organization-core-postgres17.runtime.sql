\set ON_ERROR_STOP on
-- Disposable PostgreSQL 17 integration fixture for the M2.3 -> M2.4-D2
-- organization identity, membership, role-mirror and billing sequence.
-- This script never connects to BelieversMeet-Staging or Production.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

DO $roles$ BEGIN CREATE ROLE anon NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $roles$;
DO $roles$ BEGIN CREATE ROLE authenticated NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $roles$;
DO $roles$ BEGIN CREATE ROLE service_role NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $roles$;

CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $function$
  SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE TABLE public.churches (
  id uuid PRIMARY KEY, name text NOT NULL, status text NOT NULL, applicant_user_id uuid,
  country_code text, billing_currency text NOT NULL DEFAULT 'UGX',
  subscription_status text, trial_ends_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp()
);
CREATE TABLE public.profiles (
  id uuid PRIMARY KEY, church_id uuid REFERENCES public.churches(id),
  role text NOT NULL, status text NOT NULL, is_blocked boolean NOT NULL DEFAULT false,
  is_approved boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp()
);
CREATE TABLE public.church_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  church_id uuid NOT NULL REFERENCES public.churches(id), currency text NOT NULL, status text NOT NULL,
  plan_name text NOT NULL DEFAULT 'standard', trial_starts_at timestamptz, trial_ends_at timestamptz,
  current_period_start timestamptz, current_period_end timestamptz, next_invoice_at timestamptz,
  base_fee numeric(18,2) NOT NULL DEFAULT 30000, included_members integer NOT NULL DEFAULT 100,
  additional_member_fee numeric(18,2) NOT NULL DEFAULT 150, billing_interval text NOT NULL DEFAULT 'monthly',
  pricing_version integer NOT NULL DEFAULT 1, grace_period_days integer NOT NULL DEFAULT 7,
  is_internal_test boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
  CONSTRAINT church_subscriptions_id_church_currency_key UNIQUE (id, church_id, currency)
);
CREATE TABLE public.church_invoices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), church_id uuid NOT NULL REFERENCES public.churches(id),
  subscription_id uuid NOT NULL, invoice_number text NOT NULL UNIQUE, currency text NOT NULL,
  pricing_version integer NOT NULL DEFAULT 1, billing_period_start timestamptz, billing_period_end timestamptz,
  member_count integer NOT NULL DEFAULT 0, included_members integer NOT NULL DEFAULT 0,
  additional_members integer NOT NULL DEFAULT 0, base_fee numeric(18,2) NOT NULL DEFAULT 0,
  additional_member_fee numeric(18,2) NOT NULL DEFAULT 0,
  additional_members_amount numeric(18,2) NOT NULL DEFAULT 0,
  subtotal_amount numeric(18,2) NOT NULL DEFAULT 0, discount_percentage numeric(5,2) NOT NULL DEFAULT 0,
  discount_amount numeric(18,2) NOT NULL DEFAULT 0, total_amount numeric(18,2) NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'issued', billing_interval text NOT NULL DEFAULT 'monthly',
  paid_at timestamptz, issued_at timestamptz, due_at timestamptz,
  grace_period_days_snapshot integer, grace_expires_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
  CONSTRAINT church_invoices_id_church_currency_key UNIQUE (id, church_id, currency),
  CONSTRAINT church_invoices_subscription_church_currency_fkey
    FOREIGN KEY (subscription_id, church_id, currency)
    REFERENCES public.church_subscriptions(id, church_id, currency)
);
CREATE TABLE public.church_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), church_id uuid NOT NULL REFERENCES public.churches(id),
  invoice_id uuid NOT NULL, provider text NOT NULL DEFAULT 'pesapal', provider_order_id text,
  provider_transaction_id text, amount numeric(18,2) NOT NULL, currency text NOT NULL,
  status text NOT NULL DEFAULT 'pending', payment_method text, provider_status text,
  verified_at timestamptz, created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
  CONSTRAINT church_payments_invoice_church_currency_fkey
    FOREIGN KEY (invoice_id, church_id, currency)
    REFERENCES public.church_invoices(id, church_id, currency)
);
CREATE TABLE public.subscription_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), church_id uuid, subscription_id uuid, invoice_id uuid,
  event_type text NOT NULL, description text, actor_user_id uuid,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp()
);
CREATE TABLE public.notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid, title text, message text,
  is_read boolean NOT NULL DEFAULT false, type text, actor_id uuid, church_id uuid, link text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp()
);
CREATE TABLE public.subscription_price_catalog (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), currency text, plan_name text,
  billing_interval text, amount numeric(18,2), is_active boolean NOT NULL DEFAULT true
);
CREATE TABLE private.platform_admins (user_id uuid PRIMARY KEY);
CREATE TABLE private.church_subscription_checkout_attempts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), church_id uuid NOT NULL, subscription_id uuid NOT NULL,
  invoice_id uuid NOT NULL, payment_id uuid, request_id uuid NOT NULL, merchant_reference text NOT NULL,
  created_by uuid, state text NOT NULL DEFAULT 'reserved', redirect_url text,
  provider_tracking_id text, created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp()
);

-- Stand-in for the existing live pricing snapshot trigger, preserving its
-- expected name/order so M2.4-A can prove organization mapping runs before it.
CREATE OR REPLACE FUNCTION private.test_subscription_pricing_snapshot()
RETURNS trigger LANGUAGE plpgsql AS $function$ BEGIN RETURN NEW; END; $function$;
CREATE TRIGGER trg_snapshot_church_subscription_pricing_version
BEFORE INSERT OR UPDATE ON public.church_subscriptions
FOR EACH ROW EXECUTE FUNCTION private.test_subscription_pricing_snapshot();

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean LANGUAGE sql STABLE AS $function$ SELECT false; $function$;

-- Reproduce the protected function ACLs that already exist on Staging.
-- M2.4-D1 uses CREATE OR REPLACE, which must preserve these postgres-only
-- privileges rather than accidentally inherit a fresh function's PUBLIC grant.
CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(
  p_church_id uuid,
  p_as_of timestamptz DEFAULT pg_catalog.statement_timestamp()
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT false;
$function$;

CREATE OR REPLACE FUNCTION public.get_billable_member_count(p_church_id uuid)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT 0;
$function$;

CREATE OR REPLACE FUNCTION public.issue_due_church_subscription_invoices()
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT '{}'::jsonb;
$function$;

REVOKE ALL ON FUNCTION private.church_has_subscription_entitlement(uuid, timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_billable_member_count(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.issue_due_church_subscription_invoices()
  FROM PUBLIC, anon, authenticated, service_role;


-- Legacy one-branch data before M2.3. Church A is approved and has an eligible
-- Church Admin applicant; Church B is pending and must not receive an Owner.
INSERT INTO public.churches (id, name, status, applicant_user_id, country_code, billing_currency) VALUES
('10000000-0000-4000-8000-000000000001', 'Existing Church A', 'approved', '20000000-0000-4000-8000-000000000001', 'UG', 'UGX'),
('10000000-0000-4000-8000-000000000002', 'Existing Church B', 'pending', '20000000-0000-4000-8000-000000000004', 'UG', 'UGX');

INSERT INTO public.profiles (id, church_id, role, status, is_blocked, is_approved) VALUES
('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'church_admin', 'active', false, true),
('20000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'member', 'active', false, true),
('20000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', 'pastor', 'active', true, true),
('20000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000002', 'church_admin', 'active', false, false),
('20000000-0000-4000-8000-000000000005', NULL, 'member', 'active', false, false);

INSERT INTO public.church_subscriptions (
  id, church_id, currency, status, trial_starts_at, trial_ends_at,
  current_period_start, current_period_end, next_invoice_at,
  base_fee, included_members, additional_member_fee, billing_interval,
  pricing_version, grace_period_days, is_internal_test
) VALUES
('30000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'UGX', 'trial',
 pg_catalog.statement_timestamp()-interval '1 day', pg_catalog.statement_timestamp()+interval '30 days',
 pg_catalog.statement_timestamp()-interval '1 day', pg_catalog.statement_timestamp()+interval '30 days',
 pg_catalog.statement_timestamp()+interval '30 days', 30000, 100, 150, 'monthly', 1, 7, false),
('30000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000002', 'UGX', 'trial',
 pg_catalog.statement_timestamp()-interval '1 day', pg_catalog.statement_timestamp()+interval '30 days',
 pg_catalog.statement_timestamp()-interval '1 day', pg_catalog.statement_timestamp()+interval '30 days',
 pg_catalog.statement_timestamp()+interval '30 days', 30000, 100, 150, 'monthly', 1, 7, false);

-- Apply the real candidate migrations in dependency order.
\ir ../supabase/migrations/20261229170000_m2_organization_branch_foundation.sql
\ir ../supabase/tests/m2_organization_branch_foundation.sql
\ir ../supabase/migrations/20261229180000_m2_organization_provisioning_compatibility.sql
\ir ../supabase/tests/m2_organization_provisioning_compatibility.sql
\ir ../supabase/migrations/20261229190000_m2_profile_membership_lifecycle.sql
\ir ../supabase/tests/m2_profile_membership_lifecycle.sql
\ir ../supabase/migrations/20261229200000_m2_profile_branch_role_mirror.sql
\ir ../supabase/tests/m2_profile_branch_role_mirror.sql
\ir ../supabase/migrations/20261229210000_m2_organization_billing_entitlement.sql
\ir ../supabase/tests/m2_organization_billing_entitlement.sql
\ir ../supabase/migrations/20261229220000_m2_organization_billing_access.sql
\ir ../supabase/tests/m2_organization_billing_access.sql
\ir ../supabase/migrations/20261230080000_m2_active_branch_context_options.sql
\ir ../supabase/tests/m2_active_branch_context_options.sql

-- Add a second approved branch to Church A's organization. Disable the
-- independent-church provisioning trigger only for this fixture insert.
ALTER TABLE public.churches DISABLE TRIGGER m2_organization_branch_provision_after_insert;
INSERT INTO public.churches (id, name, status, applicant_user_id, country_code, billing_currency)
VALUES ('10000000-0000-4000-8000-000000000003', 'Existing Church A - Branch 2', 'pending', NULL, 'UG', 'UGX');
ALTER TABLE public.churches ENABLE TRIGGER m2_organization_branch_provision_after_insert;

INSERT INTO public.church_organization_branches (organization_id, church_id, branch_status)
SELECT organization_id, '10000000-0000-4000-8000-000000000003', 'pending'
FROM public.church_organization_branches
WHERE church_id = '10000000-0000-4000-8000-000000000001';

UPDATE public.churches SET status = 'approved'
WHERE id = '10000000-0000-4000-8000-000000000003';

-- Approval of an additional branch under an existing organization must not
-- create another Organization Owner from that branch.
DO $secondary_owner_count$
DECLARE
  v_organization_id uuid;
  v_owner_count integer;
BEGIN
  SELECT organization_id INTO v_organization_id
  FROM public.church_organization_branches
  WHERE church_id = '10000000-0000-4000-8000-000000000001';

  SELECT count(*)::integer INTO v_owner_count
  FROM public.organization_role_assignments
  WHERE organization_id = v_organization_id
    AND role_code = 'owner'
    AND assignment_status = 'active'
    AND revoked_at IS NULL;

  IF v_owner_count <> 1 THEN
    RAISE EXCEPTION 'M2 integration failed: approval of an additional branch created an unexpected Organization Owner.';
  END IF;
END;
$secondary_owner_count$;

-- An additional branch cannot be approved while its organization has no
-- existing eligible Owner.
ALTER TABLE public.churches DISABLE TRIGGER m2_organization_branch_provision_after_insert;
INSERT INTO public.churches (id, name, status, applicant_user_id, country_code, billing_currency)
VALUES ('10000000-0000-4000-8000-000000000005', 'Existing Church B - Branch 2', 'pending', NULL, 'UG', 'UGX');
ALTER TABLE public.churches ENABLE TRIGGER m2_organization_branch_provision_after_insert;

INSERT INTO public.church_organization_branches (organization_id, church_id, branch_status)
SELECT organization_id, '10000000-0000-4000-8000-000000000005', 'pending'
FROM public.church_organization_branches
WHERE church_id = '10000000-0000-4000-8000-000000000002';

DO $secondary_branch_owner_guard$
DECLARE
  v_rejected boolean := false;
BEGIN
  BEGIN
    UPDATE public.churches SET status = 'approved'
    WHERE id = '10000000-0000-4000-8000-000000000005';
  EXCEPTION WHEN insufficient_privilege THEN
    v_rejected := true;
  END;

  IF NOT v_rejected THEN
    RAISE EXCEPTION 'M2 integration failed: an additional branch was approved without an active eligible Organization Owner.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.churches
    WHERE id = '10000000-0000-4000-8000-000000000005'
      AND status = 'pending'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.church_organization_branches
    WHERE church_id = '10000000-0000-4000-8000-000000000005'
      AND branch_status = 'pending'
  ) THEN
    RAISE EXCEPTION 'M2 integration failed: rejected additional-branch approval changed its pending lifecycle state.';
  END IF;
END;
$secondary_branch_owner_guard$;

-- One member is explicitly active in both branches; another member belongs to
-- Branch 2 only. The organization billing helper must count unique people.
INSERT INTO public.profiles (id, church_id, role, status, is_blocked, is_approved)
VALUES ('20000000-0000-4000-8000-000000000006',
        '10000000-0000-4000-8000-000000000003', 'member', 'active', false, true);

INSERT INTO public.branch_memberships (
  organization_id, church_id, user_id, membership_status, membership_source,
  is_approved, is_billable_member, joined_at, profile_status_snapshot, profile_is_blocked_snapshot
)
SELECT b.organization_id, b.church_id, '20000000-0000-4000-8000-000000000002',
       'active', 'branch_invitation', true, true, pg_catalog.statement_timestamp(), 'active', false
FROM public.church_organization_branches AS b
WHERE b.church_id = '10000000-0000-4000-8000-000000000003';

-- Exercise a new independent church application through provisioning,
-- profile-link, approval, initial-owner and subscription-mapping lifecycle.
INSERT INTO public.churches (id, name, status, applicant_user_id, country_code, billing_currency)
VALUES ('10000000-0000-4000-8000-000000000004', 'New Independent Church', 'pending',
        '20000000-0000-4000-8000-000000000005', 'UG', 'UGX');

UPDATE public.profiles
SET church_id = '10000000-0000-4000-8000-000000000004',
    role = 'church_admin',
    is_approved = true
WHERE id = '20000000-0000-4000-8000-000000000005';

UPDATE public.churches SET status = 'approved'
WHERE id = '10000000-0000-4000-8000-000000000004';

INSERT INTO public.church_subscriptions (
  church_id, currency, status, trial_starts_at, trial_ends_at,
  current_period_start, current_period_end, next_invoice_at,
  base_fee, included_members, additional_member_fee, billing_interval,
  pricing_version, grace_period_days, is_internal_test
) VALUES (
  '10000000-0000-4000-8000-000000000004', 'UGX', 'trial',
  pg_catalog.statement_timestamp()-interval '1 day',
  pg_catalog.statement_timestamp()+interval '30 days',
  pg_catalog.statement_timestamp()-interval '1 day',
  pg_catalog.statement_timestamp()+interval '30 days',
  pg_catalog.statement_timestamp()+interval '30 days',
  30000, 100, 150, 'monthly', 1, 7, false
);

-- Shared branch context is derived from explicit active branch membership,
-- not an Organization Owner/Administrator role or the legacy profile pointer.
DO $branch_context_runtime$
DECLARE
  v_options jsonb;
BEGIN
  PERFORM pg_catalog.set_config('request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000002', false);
  v_options := public.list_my_active_branch_context_options();
  IF pg_catalog.jsonb_array_length(v_options) <> 2
     OR NOT (v_options @> '[{"branch_id":"10000000-0000-4000-8000-000000000001"}]'::jsonb)
     OR NOT (v_options @> '[{"branch_id":"10000000-0000-4000-8000-000000000003"}]'::jsonb) THEN
    RAISE EXCEPTION 'M2.4-G1 failed: member with two explicit active branch memberships did not receive exactly those two branch options.';
  END IF;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001', false);
  v_options := public.list_my_active_branch_context_options();
  IF pg_catalog.jsonb_array_length(v_options) <> 1
     OR NOT (v_options @> '[{"branch_id":"10000000-0000-4000-8000-000000000001","is_primary":true}]'::jsonb)
     OR (v_options @> '[{"branch_id":"10000000-0000-4000-8000-000000000003"}]'::jsonb) THEN
    RAISE EXCEPTION 'M2.4-G1 failed: Organization Owner received a branch option without explicit branch membership.';
  END IF;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000006', false);
  v_options := public.list_my_active_branch_context_options();
  IF pg_catalog.jsonb_array_length(v_options) <> 1
     OR NOT (v_options @> '[{"branch_id":"10000000-0000-4000-8000-000000000003"}]'::jsonb) THEN
    RAISE EXCEPTION 'M2.4-G1 failed: single-branch member did not receive only their explicit active secondary-branch option.';
  END IF;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000004', false);
  IF public.list_my_active_branch_context_options() <> '[]'::jsonb THEN
    RAISE EXCEPTION 'M2.4-G1 failed: pending branch/organization membership was exposed as an active context.';
  END IF;

  UPDATE public.branch_memberships
     SET membership_status = 'revoked',
         updated_at = pg_catalog.statement_timestamp()
   WHERE user_id = '20000000-0000-4000-8000-000000000002'
     AND church_id = '10000000-0000-4000-8000-000000000003';

  PERFORM pg_catalog.set_config('request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000002', false);
  v_options := public.list_my_active_branch_context_options();
  IF pg_catalog.jsonb_array_length(v_options) <> 1
     OR NOT (v_options @> '[{"branch_id":"10000000-0000-4000-8000-000000000001"}]'::jsonb)
     OR (v_options @> '[{"branch_id":"10000000-0000-4000-8000-000000000003"}]'::jsonb) THEN
    RAISE EXCEPTION 'M2.4-G1 failed: revoked branch membership remained selectable or removed another branch.';
  END IF;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
  IF public.list_my_active_branch_context_options() <> '[]'::jsonb THEN
    RAISE EXCEPTION 'M2.4-G1 failed: unauthenticated caller received branch context options.';
  END IF;
END;
$branch_context_runtime$;

-- All acceptance checkpoints above run immediately after their prerequisite migration stage.

DO $integration_assertions$
DECLARE
  v_org_a uuid;
  v_org_new uuid;
  v_member_count integer;
  v_owner_count integer;
  v_contact_result jsonb;
  v_rejected boolean := false;
BEGIN
  SELECT organization_id INTO v_org_a FROM public.church_organization_branches
  WHERE church_id = '10000000-0000-4000-8000-000000000001';
  SELECT organization_id INTO v_org_new FROM public.church_organization_branches
  WHERE church_id = '10000000-0000-4000-8000-000000000004';

  IF v_org_a IS NULL OR v_org_new IS NULL OR v_org_a = v_org_new THEN
    RAISE EXCEPTION 'M2 integration failed: existing and new independent churches were not mapped to distinct organizations.';
  END IF;

  SELECT public.get_billable_member_count('10000000-0000-4000-8000-000000000001')
  INTO v_member_count;
  IF v_member_count <> 3 THEN
    RAISE EXCEPTION 'M2 integration failed: expected three distinct eligible people across Church A branches, received %.', v_member_count;
  END IF;

  IF NOT private.church_has_subscription_entitlement(
    '10000000-0000-4000-8000-000000000003', pg_catalog.statement_timestamp()
  ) THEN
    RAISE EXCEPTION 'M2 integration failed: an approved secondary branch did not resolve its organization subscription entitlement.';
  END IF;

  SELECT count(*)::integer INTO v_owner_count
  FROM public.organization_role_assignments
  WHERE organization_id = v_org_new
    AND user_id = '20000000-0000-4000-8000-000000000005'
    AND role_code = 'owner' AND assignment_status = 'active' AND revoked_at IS NULL;
  IF v_owner_count <> 1 THEN
    RAISE EXCEPTION 'M2 integration failed: new approved church applicant did not receive exactly one initial Owner assignment.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.church_subscriptions
    WHERE church_id = '10000000-0000-4000-8000-000000000004' AND organization_id = v_org_new
  ) THEN
    RAISE EXCEPTION 'M2 integration failed: new church subscription was not mapped to its organization.';
  END IF;

  -- Subscription bill-to must remain anchored to the billing-account branch.
  BEGIN
    UPDATE public.church_subscriptions
    SET church_id = '10000000-0000-4000-8000-000000000003'
    WHERE church_id = '10000000-0000-4000-8000-000000000001';
  EXCEPTION WHEN check_violation THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'M2 integration failed: subscription bill-to branch was moved away from its original billing anchor.';
  END IF;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000001', false);
  v_contact_result := public.set_my_organization_billing_contact(
    v_org_a, '20000000-0000-4000-8000-000000000002'
  );
  IF COALESCE((v_contact_result ->> 'changed')::boolean, false) IS FALSE
     OR NOT private.m2_can_manage_organization_billing(
       v_org_a, '20000000-0000-4000-8000-000000000002'
     ) THEN
    RAISE EXCEPTION 'M2 integration failed: eligible Owner could not transfer billing contact to an active organization member.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.organization_audit_log
    WHERE organization_id = v_org_a
      AND action = 'organization_billing_contact_changed'
      AND target_user_id = '20000000-0000-4000-8000-000000000002'
  ) THEN
    RAISE EXCEPTION 'M2 integration failed: billing-contact transfer was not audited.';
  END IF;

  PERFORM pg_catalog.set_config('request.jwt.claim.sub',
    '20000000-0000-4000-8000-000000000006', false);
  v_rejected := false;
  BEGIN
    PERFORM public.set_my_organization_billing_contact(
      v_org_a, '20000000-0000-4000-8000-000000000002'
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'M2 integration failed: ordinary branch member could change organization billing contact.';
  END IF;

  UPDATE public.church_subscriptions
  SET status = 'active',
      current_period_start = pg_catalog.statement_timestamp()-interval '1 day',
      current_period_end = pg_catalog.statement_timestamp()+interval '30 days'
  WHERE church_id = '10000000-0000-4000-8000-000000000001';

  IF EXISTS (
    SELECT 1 FROM public.churches
    WHERE id IN ('10000000-0000-4000-8000-000000000001',
                 '10000000-0000-4000-8000-000000000003')
      AND subscription_status IS DISTINCT FROM 'active'
  ) THEN
    RAISE EXCEPTION 'M2 integration failed: organization subscription status did not synchronize to all branches.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.churches
    WHERE id = '10000000-0000-4000-8000-000000000003'
      AND status IS DISTINCT FROM 'approved'
  ) THEN
    RAISE EXCEPTION 'M2 integration failed: billing status synchronization changed branch approval status.';
  END IF;
END;
$integration_assertions$;

SELECT 'M2.3 through M2.4-D2 integrated PostgreSQL 17 acceptance passed.' AS result;
