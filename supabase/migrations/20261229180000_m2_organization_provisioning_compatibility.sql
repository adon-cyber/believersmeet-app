-- BelieversMeet M2.4-A: provision organization identity for new churches and
-- make the existing church-approval subscription insert organization-aware.
--
-- Depends on M2.3 (20261229170000_m2_organization_branch_foundation.sql).
-- This migration is a candidate only. Do not apply until the canonical
-- Staging migration-source manifest and replay preflight are accepted.
-- It does not change profiles.church_id, profile roles, finance roles,
-- existing invoices/payments, or Production.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $m24a_preflight$
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('public.organization_billing_accounts') IS NULL
       OR to_regclass('public.church_subscriptions') IS NULL THEN
        RAISE EXCEPTION 'M2.4-A requires the complete M2.3 organization/branch foundation.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'church_subscriptions'
          AND column_name = 'organization_id'
    ) THEN
        RAISE EXCEPTION 'M2.4-A requires church_subscriptions.organization_id from M2.3.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.churches AS c
        LEFT JOIN public.church_organization_branches AS b
          ON b.church_id = c.id
        WHERE b.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.4-A found a church without its M2.3 organization/branch mapping.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_organizations AS o
        LEFT JOIN public.organization_billing_accounts AS ba
          ON ba.organization_id = o.id
        WHERE ba.organization_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.4-A found an organization without its M2.3 billing account.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions AS s
        LEFT JOIN public.church_organization_branches AS b
          ON b.organization_id = s.organization_id
         AND b.church_id = s.church_id
        WHERE b.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.4-A found a subscription whose bill-to church is not a branch of its organization.';
    END IF;
END;
$m24a_preflight$;

-- Keep an organization-level administrative suspension distinct from a
-- status derived from its branches. Future organization-admin RPCs must set
-- status_control='administrator' when intentionally overriding the aggregate.
ALTER TABLE public.church_organizations
    ADD COLUMN status_control text NOT NULL DEFAULT 'branch_derived',
    ADD CONSTRAINT church_organizations_status_control_check
        CHECK (status_control IN ('branch_derived', 'administrator'));

COMMENT ON COLUMN public.church_organizations.status_control IS
    'branch_derived follows the aggregate branch lifecycle; administrator preserves an explicit organization-level status override.';

CREATE OR REPLACE FUNCTION private.m2_refresh_organization_lifecycle(
    p_organization_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_derived_status text;
    v_branch_count integer;
BEGIN
    SELECT CASE
        WHEN pg_catalog.bool_or(b.branch_status = 'approved') THEN 'active'
        WHEN pg_catalog.bool_and(b.branch_status IN ('rejected', 'closed')) THEN 'closed'
        WHEN pg_catalog.bool_or(b.branch_status = 'suspended') THEN 'suspended'
        ELSE 'pending'
    END,
    pg_catalog.count(*)::integer
      INTO v_derived_status, v_branch_count
      FROM public.church_organization_branches AS b
     WHERE b.organization_id = p_organization_id;

    IF v_branch_count = 0 THEN
        RAISE EXCEPTION 'Cannot derive organization lifecycle without at least one branch.'
            USING ERRCODE = '23514';
    END IF;

    UPDATE public.church_organizations AS o
       SET status = v_derived_status,
           updated_at = pg_catalog.statement_timestamp()
     WHERE o.id = p_organization_id
       AND o.status_control = 'branch_derived'
       AND o.status IS DISTINCT FROM v_derived_status;
END;
$function$;

CREATE OR REPLACE FUNCTION private.m2_provision_church_organization_branch()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_organization_id uuid;
    v_mapped_organization_id uuid;
    v_profile_church_id uuid;
BEGIN
    -- A repeated call for an already-mapped branch is safe and does not
    -- replace an explicitly configured billing contact or membership source.
    SELECT b.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS b
     WHERE b.church_id = NEW.id;

    IF NOT FOUND THEN
        SELECT o.id
          INTO v_organization_id
          FROM public.church_organizations AS o
         WHERE o.primary_church_id = NEW.id
         ORDER BY o.created_at, o.id
         LIMIT 1
         FOR UPDATE;

        IF NOT FOUND THEN
            INSERT INTO public.church_organizations (
                name,
                primary_church_id,
                country_code,
                billing_currency,
                status,
                created_by
            )
            VALUES (
                NEW.name,
                NEW.id,
                NULLIF(pg_catalog.upper(pg_catalog.btrim(NEW.country_code)), ''),
                COALESCE(NULLIF(pg_catalog.upper(pg_catalog.btrim(NEW.billing_currency)), ''), 'UGX'),
                CASE
                    WHEN NEW.status = 'approved' THEN 'active'
                    WHEN NEW.status IN ('rejected', 'closed') THEN 'closed'
                    WHEN NEW.status = 'suspended' THEN 'suspended'
                    ELSE 'pending'
                END,
                (
                    SELECT p.id
                    FROM public.profiles AS p
                    WHERE p.id = NEW.applicant_user_id
                )
            )
            RETURNING id INTO v_organization_id;
        END IF;

        INSERT INTO public.church_organization_branches (
            organization_id,
            church_id,
            branch_status,
            created_at
        )
        VALUES (
            v_organization_id,
            NEW.id,
            COALESCE(NEW.status, 'pending'),
            COALESCE(NEW.created_at, pg_catalog.statement_timestamp())
        )
        ON CONFLICT (church_id) DO NOTHING;

        SELECT b.organization_id
          INTO v_mapped_organization_id
          FROM public.church_organization_branches AS b
         WHERE b.church_id = NEW.id;

        IF v_mapped_organization_id IS DISTINCT FROM v_organization_id THEN
            RAISE EXCEPTION 'Church % was concurrently or previously mapped to a different organization.', NEW.id
                USING ERRCODE = '23505';
        END IF;

    END IF;

    -- Ensure the unique billing account exists even if provisioning is retried
    -- after an earlier partial/manual recovery. Preserve an existing contact.
    INSERT INTO public.organization_billing_accounts (
        organization_id,
        bill_to_church_id,
        billing_contact_user_id,
        billing_currency
    )
    SELECT
        o.id,
        o.primary_church_id,
        (
            SELECT p.id
            FROM public.churches AS primary_church
            JOIN public.profiles AS p
              ON p.id = primary_church.applicant_user_id
            WHERE primary_church.id = o.primary_church_id
        ),
        o.billing_currency
    FROM public.church_organizations AS o
    WHERE o.id = v_organization_id
    ON CONFLICT (organization_id) DO NOTHING;

    -- Church applications create their branch before the guarded legacy
    -- profile-link update. Pre-provision only the applicant's two membership
    -- rows so the subsequent profile update and approval remain atomic.
    IF NEW.applicant_user_id IS NOT NULL THEN
        SELECT p.church_id
          INTO v_profile_church_id
          FROM public.profiles AS p
         WHERE p.id = NEW.applicant_user_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Church applicant profile % does not exist.', NEW.applicant_user_id
                USING ERRCODE = '23503';
        END IF;

        IF v_profile_church_id IS NOT NULL
           AND v_profile_church_id IS DISTINCT FROM NEW.id THEN
            RAISE EXCEPTION 'Church applicant % is already linked to another primary branch.', NEW.applicant_user_id
                USING ERRCODE = '23514';
        END IF;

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
            v_organization_id,
            p.id,
            COALESCE(p.status, 'pending'),
            'legacy_profile_link',
            NULL,
            COALESCE(p.created_at, pg_catalog.statement_timestamp()),
            pg_catalog.statement_timestamp()
        FROM public.profiles AS p
        WHERE p.id = NEW.applicant_user_id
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
            v_organization_id,
            NEW.id,
            p.id,
            COALESCE(p.status, 'pending'),
            'legacy_profile_link',
            COALESCE(p.is_approved, false),
            (p.role = 'member'),
            NULL,
            COALESCE(p.created_at, pg_catalog.statement_timestamp()),
            pg_catalog.statement_timestamp()
        FROM public.profiles AS p
        WHERE p.id = NEW.applicant_user_id
        ON CONFLICT (church_id, user_id) DO NOTHING;
    END IF;

    PERFORM private.m2_refresh_organization_lifecycle(v_organization_id);
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.m2_sync_church_branch_lifecycle()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_organization_id uuid;
    v_owner_user_id uuid;
BEGIN
    UPDATE public.church_organization_branches AS b
       SET branch_status = COALESCE(NEW.status, 'pending')
     WHERE b.church_id = NEW.id
     RETURNING b.organization_id INTO v_organization_id;

    IF v_organization_id IS NULL THEN
        RAISE EXCEPTION 'Church % has no organization branch mapping. Apply M2.3/M2.4-A in order.', NEW.id
            USING ERRCODE = '23503';
    END IF;

    PERFORM private.m2_refresh_organization_lifecycle(v_organization_id);

    -- The existing approval RPC promotes the independent church applicant
    -- to Church Admin before approving the organization's primary branch.
    -- Only that primary branch can establish the initial Organization Owner.
    -- An additional branch inherits the existing organization's governance;
    -- its approval must never create a second Owner from a branch applicant.
    IF NEW.status = 'approved' AND OLD.status IS DISTINCT FROM 'approved' THEN
        IF EXISTS (
            SELECT 1
            FROM public.church_organizations AS o
            WHERE o.id = v_organization_id
              AND o.primary_church_id = NEW.id
        ) THEN
            SELECT p.id
              INTO v_owner_user_id
              FROM public.profiles AS p
             WHERE p.id = NEW.applicant_user_id
               AND p.church_id = NEW.id
               AND p.role = 'church_admin'
               AND p.status = 'active'
               AND COALESCE(p.is_blocked, false) IS FALSE;

            IF v_owner_user_id IS NULL THEN
                RAISE EXCEPTION 'Primary church approval requires its applicant to be an active, unblocked Church Admin on the same branch.'
                    USING ERRCODE = '42501';
            END IF;

            IF NOT EXISTS (
                SELECT 1
                FROM public.organization_memberships AS om
                WHERE om.organization_id = v_organization_id
                  AND om.user_id = v_owner_user_id
            ) OR NOT EXISTS (
                SELECT 1
                FROM public.branch_memberships AS bm
                WHERE bm.organization_id = v_organization_id
                  AND bm.church_id = NEW.id
                  AND bm.user_id = v_owner_user_id
            ) THEN
                RAISE EXCEPTION 'Primary church approval requires the applicant organization and branch memberships to be provisioned.'
                    USING ERRCODE = '23503';
            END IF;

            INSERT INTO public.organization_role_assignments (
                organization_id,
                user_id,
                role_code,
                assignment_status,
                assignment_source,
                grant_reason,
                granted_at
            )
            VALUES (
                v_organization_id,
                v_owner_user_id,
                'owner',
                'active',
                'legacy_applicant_owner',
                'Initial owner assigned after the existing church approval RPC verified the same-branch active Church Admin applicant.',
                pg_catalog.statement_timestamp()
            )
            ON CONFLICT (organization_id, user_id, role_code)
            WHERE assignment_status = 'active' AND revoked_at IS NULL
            DO NOTHING;
        ELSIF NOT EXISTS (
            SELECT 1
            FROM public.organization_role_assignments AS ora
            JOIN public.profiles AS p
              ON p.id = ora.user_id
            JOIN public.organization_memberships AS om
              ON om.organization_id = ora.organization_id
             AND om.user_id = ora.user_id
            WHERE ora.organization_id = v_organization_id
              AND ora.role_code = 'owner'
              AND ora.assignment_status = 'active'
              AND ora.revoked_at IS NULL
              AND p.status = 'active'
              AND COALESCE(p.is_blocked, false) IS FALSE
              AND om.membership_status = 'active'
              AND om.profile_status_snapshot = 'active'
              AND om.profile_is_blocked_snapshot IS FALSE
        ) THEN
            RAISE EXCEPTION 'An additional branch requires an existing active, eligible Organization Owner before approval.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.m2_map_church_subscription_organization()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_expected_organization_id uuid;
BEGIN
    IF NEW.church_id IS NULL THEN
        RAISE EXCEPTION 'A subscription must have a bill-to church branch.'
            USING ERRCODE = '23502';
    END IF;

    SELECT b.organization_id
      INTO v_expected_organization_id
      FROM public.church_organization_branches AS b
     WHERE b.church_id = NEW.church_id;

    IF v_expected_organization_id IS NULL THEN
        RAISE EXCEPTION 'Church % has no organization mapping; a subscription cannot be created.', NEW.church_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.organization_id IS NULL THEN
        NEW.organization_id := v_expected_organization_id;
    ELSIF NEW.organization_id IS DISTINCT FROM v_expected_organization_id THEN
        RAISE EXCEPTION 'Subscription organization does not match bill-to church branch %.', NEW.church_id
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$;

-- PostgreSQL fires same-kind triggers alphabetically. The m2_ trigger runs
-- before trg_snapshot_church_subscription_pricing_version, so the existing
-- pricing-version snapshot sees the resolved organization_id on insert.
CREATE TRIGGER m2_organization_branch_provision_after_insert
AFTER INSERT ON public.churches
FOR EACH ROW
EXECUTE FUNCTION private.m2_provision_church_organization_branch();

CREATE TRIGGER m2_organization_branch_lifecycle_after_status
AFTER UPDATE OF status ON public.churches
FOR EACH ROW
WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION private.m2_sync_church_branch_lifecycle();

CREATE TRIGGER m2_organization_subscription_mapping_before_write
BEFORE INSERT OR UPDATE OF church_id, organization_id ON public.church_subscriptions
FOR EACH ROW
EXECUTE FUNCTION private.m2_map_church_subscription_organization();

REVOKE ALL ON FUNCTION private.m2_refresh_organization_lifecycle(uuid)
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.m2_provision_church_organization_branch()
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.m2_sync_church_branch_lifecycle()
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.m2_map_church_subscription_organization()
    FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION private.m2_provision_church_organization_branch() IS
    'M2.4-A private trigger: provisions one organization, its primary branch, billing account, and applicant membership during church creation.';
COMMENT ON FUNCTION private.m2_sync_church_branch_lifecycle() IS
    'M2.4-A private trigger: synchronizes branch lifecycle, derives organization status unless administratively controlled, and assigns the verified initial owner.';
COMMENT ON FUNCTION private.m2_map_church_subscription_organization() IS
    'M2.4-A private trigger: maps subscription writes to the organization owning the bill-to church branch and rejects cross-organization mismatches.';

COMMIT;