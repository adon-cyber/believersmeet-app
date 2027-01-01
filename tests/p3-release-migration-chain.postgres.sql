\set ON_ERROR_STOP on

-- Cumulative compatibility rehearsal:
-- 1) Build the M2 organization/billing foundation in a disposable PG17 database.
-- 2) Add the Events/Groups/Attendance source contracts consumed by P3.3.
-- 3) Apply every P3 migration in its integrated release order.
-- This fixture never connects to BelieversMeet Staging or Production.

\ir m2-organization-core-postgres17.runtime.sql


-- Bring the minimal M2 core fixture profile row shape up to the full existing
-- application profile contract used by governance directory and invitations.
ALTER TABLE public.profiles
    ADD COLUMN IF NOT EXISTS username text,
    ADD COLUMN IF NOT EXISTS full_name text,
    ADD COLUMN IF NOT EXISTS display_name text,
    ADD COLUMN IF NOT EXISTS email text;

-- The M2 core fixture intentionally uses a small auth.users contract only
-- where P3.1 invitation acceptance needs confirmed-email state.
CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text,
    email_confirmed_at timestamptz,
    confirmed_at timestamptz
);

-- Minimal source-table contracts required by P3.3. These tables are part of
-- the wider M2 feature model and are not the subject of this core migration
-- chain rehearsal.
CREATE TABLE public.groups (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL,
    name text NOT NULL,
    created_by uuid,
    leader_user_id uuid,
    group_admin_user_id uuid
);

CREATE TABLE public.group_members (
    group_id uuid NOT NULL,
    user_id uuid NOT NULL,
    status text NOT NULL,
    PRIMARY KEY (group_id, user_id)
);

CREATE TABLE private.church_attendance_sessions (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL,
    starts_at timestamptz NOT NULL,
    status text NOT NULL
);

CREATE TABLE private.church_attendance_records (
    id uuid PRIMARY KEY,
    session_id uuid NOT NULL,
    church_id uuid NOT NULL,
    profile_id uuid,
    attendance_status text NOT NULL
);

CREATE TABLE public.events (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL,
    event_date timestamptz NOT NULL
);

CREATE TABLE public.event_ticket_orders (
    id uuid PRIMARY KEY,
    event_id uuid NOT NULL,
    payment_status text NOT NULL,
    ticket_status text NOT NULL,
    ticket_issued_at timestamptz
);

CREATE TABLE public.event_registrations (
    id uuid PRIMARY KEY,
    event_id uuid NOT NULL,
    profile_id uuid NOT NULL,
    is_free boolean,
    event_ticket_order_id uuid
);

CREATE TABLE public.programmes (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL,
    programme_date timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp()
);

CREATE TABLE public.rsvps (
    id uuid PRIMARY KEY,
    programme_id uuid NOT NULL,
    user_id uuid NOT NULL,
    status text
);

-- Apply the actual M2 parent-organization and additional-branch migrations
-- before P3.1. The governance RPCs query the real private application table.
CREATE OR REPLACE FUNCTION public.submit_church_application(
    p_name text,
    p_location text,
    p_address text,
    p_logo_url text,
    p_admin_position text,
    p_country_code text,
    p_billing_currency text,
    p_admin_phone text
)
RETURNS TABLE (church_id uuid, join_code text)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT NULL::uuid, NULL::text WHERE false;
$function$;

\ir ../supabase/migrations/20261231100000_m2_organization_registration_applications.sql
\ir ../supabase/migrations/20261231110000_m2_additional_branch_onboarding.sql

-- Ordered P3 release migrations: governance, delegation, audit, invitations,
-- collaboration, then privacy-preserving network and activity intelligence.
\ir ../supabase/migrations/20270101120000_p31_organization_governance_read_model.sql
\ir ../supabase/migrations/20270101130000_p31_organization_role_lifecycle.sql
\ir ../supabase/migrations/20270101140000_p31_branch_role_lifecycle.sql
\ir ../supabase/migrations/20270101150000_p31_governance_audit_read_model.sql
\ir ../supabase/migrations/20270101160000_p31_organization_member_invitations.sql
\ir ../supabase/migrations/20261230200000_p32_inter_branch_collaborations.sql
\ir ../supabase/migrations/20261230210000_p33_network_intelligence_foundation.sql
\ir ../supabase/migrations/20261230220000_p33_event_programme_intelligence.sql

DO $assert_release_chain$
BEGIN
    IF to_regprocedure('public.list_my_organization_governance_options()') IS NULL
       OR to_regprocedure('public.manage_my_organization_role_assignment(uuid,uuid,text,text,text)') IS NULL
       OR to_regprocedure('public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)') IS NULL
       OR to_regprocedure('public.list_my_organization_audit_options()') IS NULL
       OR to_regprocedure('public.create_my_organization_member_invitation(uuid,text,uuid,integer)') IS NULL
       OR to_regprocedure('public.list_my_branch_collaboration_options()') IS NULL
       OR to_regprocedure('public.list_my_organization_intelligence_options()') IS NULL
       OR to_regprocedure('public.get_my_organization_activity_intelligence(uuid,integer)') IS NULL THEN
        RAISE EXCEPTION 'Integrated M2 + P3 migration chain is missing one or more expected RPCs.';
    END IF;

    IF to_regclass('private.organization_branch_collaborations') IS NULL
       OR to_regclass('private.organization_branch_collaboration_participants') IS NULL
       OR to_regclass('private.organization_member_invitations') IS NULL THEN
        RAISE EXCEPTION 'Integrated M2 + P3 migration chain is missing one or more protected P3 tables.';
    END IF;
END;
$assert_release_chain$;

SELECT 'M2 core + P3 integrated PostgreSQL 17 migration chain passed.' AS result;
