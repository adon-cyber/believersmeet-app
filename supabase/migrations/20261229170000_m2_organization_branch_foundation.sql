-- BelieversMeet M2.3: additive organization and branch foundation.
-- Existing public.churches rows remain the branch/tenant identities.
-- This migration creates one organization and one primary branch per existing church.
-- It does not alter profiles.church_id, profiles.role, profiles.is_approved,
-- profiles.status, profiles.is_blocked, or existing church financial-role assignments.
-- No organization/branch authorization helpers are enabled in this migration;
-- new tables are RLS-protected and have no direct anon/authenticated grants.
--
-- IMPORTANT: this migration is NOT safe to apply by itself. M2.4 must first
-- add organization/branch creation for new churches and update approve_church_application
-- (or provide an equivalent trusted trigger) to populate organization_id on new
-- subscriptions. Apply only after the canonical Staging migration-source manifest
-- and migration replay preflight are accepted. Not applied to Staging or Production.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $m2_preflight$
BEGIN
    IF to_regclass('public.churches') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.church_subscriptions') IS NULL THEN
        RAISE EXCEPTION 'M2.3 prerequisites are missing: churches, profiles, or church_subscriptions.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.churches
        WHERE name IS NULL OR pg_catalog.btrim(name) = ''
    ) THEN
        RAISE EXCEPTION 'M2.3 cannot create organization names while a church name is empty.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions AS s
        LEFT JOIN public.churches AS c ON c.id = s.church_id
        WHERE c.id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.3 found a subscription without its existing church branch. Reconcile before migration.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.profiles AS p
        LEFT JOIN public.churches AS c ON c.id = p.church_id
        WHERE p.church_id IS NOT NULL AND c.id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.3 found a profile with an unresolved church_id. Reconcile before migration.';
    END IF;
END;
$m2_preflight$;

CREATE TABLE public.church_organizations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    primary_church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    country_code text,
    billing_currency text NOT NULL DEFAULT 'UGX',
    status text NOT NULL DEFAULT 'pending'
        CHECK (status IN ('active', 'pending', 'suspended', 'closed')),
    created_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT church_organizations_name_nonempty
        CHECK (pg_catalog.btrim(name) <> ''),
    CONSTRAINT church_organizations_billing_currency_format
        CHECK (billing_currency ~ '^[A-Z]{3}$')
);

CREATE TABLE public.church_organization_branches (
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    branch_code text,
    branch_status text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    PRIMARY KEY (organization_id, church_id),
    CONSTRAINT church_organization_branches_one_org_per_church
        UNIQUE (church_id),
    CONSTRAINT church_organization_branches_code_format
        CHECK (branch_code IS NULL OR
               (pg_catalog.char_length(branch_code) BETWEEN 1 AND 32))
);

-- A church is the branch identity. An organization can have many branches,
-- but each branch belongs to exactly one organization. Its primary branch is
-- represented by church_organizations.primary_church_id.
ALTER TABLE public.church_organizations
    ADD CONSTRAINT church_organizations_primary_branch_fkey
    FOREIGN KEY (id, primary_church_id)
    REFERENCES public.church_organization_branches (organization_id, church_id)
    DEFERRABLE INITIALLY DEFERRED;

CREATE TABLE public.organization_memberships (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    user_id uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE CASCADE,
    membership_status text NOT NULL DEFAULT 'active',
    -- BelieversMeet M2.3: additive organization and branch foundation.
-- Existing public.churches rows remain the branch/tenant identities.
-- This migration creates one organization and one primary branch per existing church.
-- It does not alter profiles.church_id, profiles.role, profiles.is_approved,
-- profiles.status, profiles.is_blocked, or existing church financial-role assignments.
-- No organization/branch authorization helpers are enabled in this migration;
-- new tables are RLS-protected and have no direct anon/authenticated grants.
--
-- IMPORTANT: this migration is NOT safe to apply by itself. M2.4 must first
-- add organization/branch creation for new churches and update approve_church_application
-- (or provide an equivalent trusted trigger) to populate organization_id on new
-- subscriptions. Apply only after the canonical Staging migration-source manifest
-- and migration replay preflight are accepted. Not applied to Staging or Production.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $m2_preflight$
BEGIN
    IF to_regclass('public.churches') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.church_subscriptions') IS NULL THEN
        RAISE EXCEPTION 'M2.3 prerequisites are missing: churches, profiles, or church_subscriptions.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.churches
        WHERE name IS NULL OR pg_catalog.btrim(name) = ''
    ) THEN
        RAISE EXCEPTION 'M2.3 cannot create organization names while a church name is empty.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions AS s
        LEFT JOIN public.churches AS c ON c.id = s.church_id
        WHERE c.id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.3 found a subscription without its existing church branch. Reconcile before migration.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.profiles AS p
        LEFT JOIN public.churches AS c ON c.id = p.church_id
        WHERE p.church_id IS NOT NULL AND c.id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.3 found a profile with an unresolved church_id. Reconcile before migration.';
    END IF;
END;
$m2_preflight$;

CREATE TABLE public.church_organizations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    primary_church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    country_code text,
    billing_currency text NOT NULL DEFAULT 'UGX',
    status text NOT NULL DEFAULT 'pending'
        CHECK (status IN ('active', 'pending', 'suspended', 'closed')),
    created_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT church_organizations_name_nonempty
        CHECK (pg_catalog.btrim(name) <> ''),
    CONSTRAINT church_organizations_billing_currency_format
        CHECK (billing_currency ~ '^[A-Z]{3}$')
);

CREATE TABLE public.church_organization_branches (
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    branch_code text,
    branch_status text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    PRIMARY KEY (organization_id, church_id),
    CONSTRAINT church_organization_branches_one_org_per_church
        UNIQUE (church_id),
    CONSTRAINT church_organization_branches_code_format
        CHECK (branch_code IS NULL OR
               (pg_catalog.char_length(branch_code) BETWEEN 1 AND 32))
);

-- A church is the branch identity. An organization can have many branches,
-- but each branch belongs to exactly one organization. Its primary branch is
-- represented by church_organizations.primary_church_id.
ALTER TABLE public.church_organizations
    ADD CONSTRAINT church_organizations_primary_branch_fkey
    FOREIGN KEY (id, primary_church_id)
    REFERENCES public.church_organization_branches (organization_id, church_id)
    DEFERRABLE INITIALLY DEFERRED;

CREATE TABLE public.organization_memberships (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    user_id uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE CASCADE,
    membership_status text NOT NULL DEFAULT 'active',
    
    invited_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    joined_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT organization_memberships_one_row_per_user
        UNIQUE (organization_id, user_id)
);

CREATE TABLE public.branch_memberships (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    user_id uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE CASCADE,
    membership_status text NOT NULL DEFAULT 'pending',
    membership_source text NOT NULL DEFAULT 'migration_backfill'
        CHECK (membership_source IN ('legacy_profile_link', 'branch_invitation', 'administrator_assignment', 'migration_backfill')),
    is_approved boolean NOT NULL DEFAULT false,
    is_billable_member boolean NOT NULL DEFAULT false,
    joined_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT branch_memberships_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT branch_memberships_one_row_per_church_user
        UNIQUE (church_id, user_id),
    CONSTRAINT branch_memberships_org_branch_user_key
        UNIQUE (organization_id, church_id, user_id)
);

CREATE TABLE public.organization_role_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_code text NOT NULL
        CHECK (role_code IN ('owner', 'administrator', 'auditor', 'finance_viewer')),
    assignment_status text NOT NULL DEFAULT 'active'
        CHECK (assignment_status IN ('active', 'suspended', 'revoked')),
    assignment_source text NOT NULL DEFAULT 'administrator_assignment'
        CHECK (assignment_source IN ('migration_backfill', 'legacy_applicant_owner', 'organization_invitation', 'administrator_assignment')),
    granted_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    grant_reason text NOT NULL,
    granted_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    revoked_at timestamptz,
    revoked_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    revocation_reason text,
    CONSTRAINT organization_role_assignments_membership_fkey
        FOREIGN KEY (organization_id, user_id)
        REFERENCES public.organization_memberships (organization_id, user_id)
        ON DELETE CASCADE,
    CONSTRAINT organization_role_assignments_revocation_state
        CHECK ((assignment_status = 'revoked') = (revoked_at IS NOT NULL))
);

CREATE UNIQUE INDEX organization_role_assignments_one_active_role
    ON public.organization_role_assignments (organization_id, user_id, role_code)
    WHERE assignment_status = 'active' AND revoked_at IS NULL;

CREATE TABLE public.branch_role_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_code text NOT NULL
        CHECK (role_code IN ('branch_admin', 'pastor', 'deacon', 'group_leader', 'event_manager')),
    assignment_status text NOT NULL DEFAULT 'active'
        CHECK (assignment_status IN ('active', 'suspended', 'revoked')),
    assignment_source text NOT NULL DEFAULT 'administrator_assignment'
        CHECK (assignment_source IN ('migration_backfill', 'legacy_profile_role', 'branch_invitation', 'administrator_assignment')),
    granted_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    grant_reason text NOT NULL,
    granted_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    revoked_at timestamptz,
    revoked_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    revocation_reason text,
    CONSTRAINT branch_role_assignments_membership_fkey
        FOREIGN KEY (organization_id, church_id, user_id)
        REFERENCES public.branch_memberships (organization_id, church_id, user_id)
        ON DELETE CASCADE,
    CONSTRAINT branch_role_assignments_revocation_state
        CHECK ((assignment_status = 'revoked') = (revoked_at IS NOT NULL))
);

CREATE UNIQUE INDEX branch_role_assignments_one_active_role
    ON public.branch_role_assignments (church_id, user_id, role_code)
    WHERE assignment_status = 'active' AND revoked_at IS NULL;

CREATE TABLE public.organization_billing_accounts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL UNIQUE
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    bill_to_church_id uuid NOT NULL,
    billing_contact_user_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    billing_currency text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT organization_billing_accounts_bill_to_branch_fkey
        FOREIGN KEY (organization_id, bill_to_church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT organization_billing_accounts_currency_format
        CHECK (billing_currency ~ '^[A-Z]{3}$')
);

-- Organization billing is one subscription per organization. The existing
-- church_id stays as the bill-to/primary branch anchor so invoice and payment
-- history and their composite currency foreign keys remain intact.
ALTER TABLE public.church_subscriptions
    ADD COLUMN organization_id uuid;

-- Create one organization for every existing church, including non-approved
-- application records. Existing churches become their own primary branch.
INSERT INTO public.church_organizations (
    name,
    primary_church_id,
    country_code,
    billing_currency,
    status,
    created_by,
    created_at,
    updated_at
)
SELECT
    c.name,
    c.id,
    NULLIF(pg_catalog.upper(pg_catalog.btrim(c.country_code)), ''),
    COALESCE(s.currency, c.billing_currency, 'UGX'),
    CASE
        WHEN c.status = 'approved' THEN 'active'
        WHEN c.status = 'rejected' THEN 'closed'
        WHEN c.status = 'suspended' THEN 'suspended'
        ELSE 'pending'
    END,
    c.applicant_user_id,
    COALESCE(c.created_at, pg_catalog.statement_timestamp()),
    pg_catalog.statement_timestamp()
FROM public.churches AS c
LEFT JOIN public.church_subscriptions AS s
    ON s.church_id = c.id;

INSERT INTO public.church_organization_branches (
    organization_id,
    church_id,
    branch_status,
    created_at
)
SELECT
    o.id,
    c.id,
    COALESCE(c.status, 'unknown'),
    COALESCE(c.created_at, pg_catalog.statement_timestamp())
FROM public.church_organizations AS o
JOIN public.churches AS c
    ON c.id = o.primary_church_id;

-- A legacy profile with a church_id becomes an explicit member of that
-- organization's initial primary branch. No profile fields are modified.
INSERT INTO public.organization_memberships (
    organization_id,
    user_id,
    membership_status,
    membership_source,
    joined_at,
    created_at,
    updated_at
)
SELECT
    b.organization_id,
    p.id,
    COALESCE(p.status, 'pending'),
    'migration_backfill',
    NULL,
    COALESCE(p.created_at, pg_catalog.statement_timestamp()),
    pg_catalog.statement_timestamp()
FROM public.profiles AS p
JOIN public.church_organization_branches AS b
    ON b.church_id = p.church_id
ON CONFLICT (organization_id, user_id) DO NOTHING;

INSERT INTO public.branch_memberships (
    organization_id,
    church_id,
    user_id,
    membership_status,
    membership_source,
    is_approved,
    is_billable_member,
    joined_at,
    created_at,
    updated_at
)
SELECT
    b.organization_id,
    p.church_id,
    p.id,
    COALESCE(p.status, 'pending'),
    'migration_backfill',
    COALESCE(p.is_approved, false),
    (p.role = 'member'),
    NULL,
    COALESCE(p.created_at, pg_catalog.statement_timestamp()),
    pg_catalog.statement_timestamp()
FROM public.profiles AS p
JOIN public.church_organization_branches AS b
    ON b.church_id = p.church_id
ON CONFLICT (church_id, user_id) DO NOTHING;

-- Backfill only the existing non-financial branch roles. Financial roles
-- remain exclusively in church_financial_user_roles. Existing profile.role
-- stays unchanged during the compatibility phase.
INSERT INTO public.branch_role_assignments (
    organization_id,
    church_id,
    user_id,
    role_code,
    assignment_status,
    assignment_source,
    grant_reason,
    granted_at
)
SELECT
    b.organization_id,
    p.church_id,
    p.id,
    CASE p.role
        WHEN 'church_admin' THEN 'branch_admin'
        WHEN 'pastor' THEN 'pastor'
        WHEN 'deacon' THEN 'deacon'
    END,
    CASE
        WHEN p.status = 'active'
         AND COALESCE(p.is_blocked, false) IS FALSE
            THEN 'active'
        ELSE 'suspended'
    END,
    'legacy_profile_role',
    'M2.3 compatibility backfill from profiles.role; legacy profile role remains unchanged.',
    COALESCE(p.created_at, pg_catalog.statement_timestamp())
FROM public.profiles AS p
JOIN public.church_organization_branches AS b
    ON b.church_id = p.church_id
WHERE p.role IN ('church_admin', 'pastor', 'deacon');

-- Only a verified same-branch active Church Admin applicant is promoted to
-- the initial Organization Owner. is_approved is deliberately not rewritten
-- or used as a substitute for the existing role/status checks.
INSERT INTO public.organization_role_assignments (
    organization_id,
    user_id,
    role_code,
    assignment_status,
    assignment_source,
    grant_reason,
    granted_at
)
SELECT
    b.organization_id,
    c.applicant_user_id,
    'owner',
    'active',
    'legacy_applicant_owner',
    'Initial owner mapped from churches.applicant_user_id after same-branch active Church Admin verification.',
    pg_catalog.statement_timestamp()
FROM public.churches AS c
JOIN public.church_organization_branches AS b
    ON b.church_id = c.id
JOIN public.profiles AS p
    ON p.id = c.applicant_user_id
   AND p.church_id = c.id
   AND p.role = 'church_admin'
   AND p.status = 'active'
   AND COALESCE(p.is_blocked, false) IS FALSE
WHERE c.status = 'approved'
  AND c.applicant_user_id IS NOT NULL;

INSERT INTO public.organization_billing_accounts (
    organization_id,
    bill_to_church_id,
    billing_contact_user_id,
    billing_currency
)
SELECT
    o.id,
    o.primary_church_id,
    c.applicant_user_id,
    COALESCE(s.currency, c.billing_currency, 'UGX')
FROM public.church_organizations AS o
JOIN public.churches AS c
    ON c.id = o.primary_church_id
LEFT JOIN public.church_subscriptions AS s
    ON s.church_id = c.id;

UPDATE public.church_subscriptions AS s
SET organization_id = b.organization_id
FROM public.church_organization_branches AS b
WHERE b.church_id = s.church_id;

DO $m2_subscription_preflight$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions
        WHERE organization_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.3 could not map every existing church subscription to an organization.';
    END IF;

    IF EXISTS (
        SELECT organization_id
        FROM public.church_subscriptions
        GROUP BY organization_id
        HAVING count(*) > 1
    ) THEN
        RAISE EXCEPTION 'M2.3 found more than one existing subscription for an organization. Reconcile before migration.';
    END IF;
END;
$m2_subscription_preflight$;

ALTER TABLE public.church_subscriptions
    ALTER COLUMN organization_id SET NOT NULL;

ALTER TABLE public.church_subscriptions
    ADD CONSTRAINT church_subscriptions_organization_fkey
        FOREIGN KEY (organization_id)
        REFERENCES public.church_organizations(id)
        ON DELETE RESTRICT,
    ADD CONSTRAINT church_subscriptions_organization_bill_to_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT;

CREATE UNIQUE INDEX church_subscriptions_one_per_organization
    ON public.church_subscriptions (organization_id);

-- Private immutable administration history foundation. Write RPCs are added
-- in a later phase; direct client access is deliberately denied.
CREATE TABLE private.organization_audit_log (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    branch_church_id uuid,
    actor_user_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    target_user_id uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    action text NOT NULL,
    details jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT organization_audit_log_branch_fkey
        FOREIGN KEY (organization_id, branch_church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT organization_audit_log_action_nonempty
        CHECK (pg_catalog.btrim(action) <> '')
);

CREATE INDEX organization_memberships_user_status_idx
    ON public.organization_memberships (user_id, membership_status);

CREATE INDEX branch_memberships_user_status_idx
    ON public.branch_memberships (user_id, membership_status);

CREATE INDEX branch_memberships_church_billable_idx
    ON public.branch_memberships (church_id, is_billable_member, membership_status);

CREATE INDEX organization_role_assignments_org_role_status_idx
    ON public.organization_role_assignments (organization_id, role_code, assignment_status);

CREATE INDEX branch_role_assignments_church_role_status_idx
    ON public.branch_role_assignments (church_id, role_code, assignment_status);

CREATE INDEX organization_audit_log_org_created_idx
    ON private.organization_audit_log (organization_id, created_at DESC);

ALTER TABLE public.church_organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.church_organization_branches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.branch_memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_role_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.branch_role_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_billing_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.organization_audit_log ENABLE ROW LEVEL SECURITY;

-- Supabase default privileges on this project are broader than the desired
-- default for this foundation. Keep these tables inaccessible directly until
-- the M2.4 authorization RPCs and narrowly scoped RLS policies are implemented.
REVOKE ALL ON TABLE
    public.church_organizations,
    public.church_organization_branches,
    public.organization_memberships,
    public.branch_memberships,
    public.organization_role_assignments,
    public.branch_role_assignments,
    public.organization_billing_accounts
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON TABLE private.organization_audit_log
FROM PUBLIC, anon, authenticated;

COMMENT ON TABLE public.church_organizations IS
    'Organization identity for one or more existing church branch records. Existing churches.id values remain the branch tenant anchors.';
COMMENT ON TABLE public.church_organization_branches IS
    'Maps each existing church branch to exactly one organization. No church row or UUID is replaced.';
COMMENT ON TABLE public.organization_memberships IS
    'Organization membership is independent of branch membership and does not itself grant branch data access.';
COMMENT ON TABLE public.branch_memberships IS
    'Explicit branch membership. is_approved is a branch-level snapshot of the legacy approval flag; is_billable_member preserves the current invoice scheduler member-role rule.';
COMMENT ON TABLE public.organization_role_assignments IS
    'Organization roles are separate from branch roles and from church_financial_user_roles.';
COMMENT ON TABLE public.branch_role_assignments IS
    'Branch-scoped non-financial roles. Financial permissions remain in church_financial_user_roles.';
COMMENT ON TABLE public.organization_billing_accounts IS
    'One billing account per organization, initially billed through its existing primary church branch.';
COMMENT ON TABLE private.organization_audit_log IS
    'Private organization and branch administration audit history. Access is reserved for future audited security-definer RPCs.';

DO $m2_verify$
DECLARE
    v_churches integer;
    v_organizations integer;
    v_branches integer;
    v_linked_profiles integer;
    v_branch_memberships integer;
    v_subscriptions integer;
    v_mapped_subscriptions integer;
BEGIN
    SELECT count(*)::integer INTO v_churches FROM public.churches;
    SELECT count(*)::integer INTO v_organizations FROM public.church_organizations;
    SELECT count(*)::integer INTO v_branches FROM public.church_organization_branches;

    SELECT count(*)::integer INTO v_linked_profiles
    FROM public.profiles
    WHERE church_id IS NOT NULL;

    SELECT count(*)::integer INTO v_branch_memberships
    FROM public.branch_memberships;

    SELECT count(*)::integer INTO v_subscriptions
    FROM public.church_subscriptions;

    SELECT count(*)::integer INTO v_mapped_subscriptions
    FROM public.church_subscriptions
    WHERE organization_id IS NOT NULL;

    IF v_churches <> v_organizations OR v_churches <> v_branches THEN
        RAISE EXCEPTION 'M2.3 branch backfill count mismatch: churches %, organizations %, primary branches %.',
            v_churches, v_organizations, v_branches;
    END IF;

    IF v_linked_profiles <> v_branch_memberships THEN
        RAISE EXCEPTION 'M2.3 profile membership count mismatch: church-linked profiles %, branch memberships %.',
            v_linked_profiles, v_branch_memberships;
    END IF;

    IF v_subscriptions <> v_mapped_subscriptions THEN
        RAISE EXCEPTION 'M2.3 subscription mapping count mismatch: subscriptions %, mapped subscriptions %.',
            v_subscriptions, v_mapped_subscriptions;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_organizations AS o
        LEFT JOIN public.church_organization_branches AS b
          ON b.organization_id = o.id
         AND b.church_id = o.primary_church_id
        WHERE b.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.3 found an organization whose primary church is not mapped as its branch.';
    END IF;
END;
$m2_verify$;

COMMIT;
