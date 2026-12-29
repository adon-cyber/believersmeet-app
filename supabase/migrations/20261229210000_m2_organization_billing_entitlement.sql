-- BelieversMeet M2.4-D1: organization-level subscription entitlement and
-- consolidated active billable-member counting / invoice scheduling.
--
-- Depends on M2.3, M2.4-A and M2.4-B candidates.
-- This migration is a candidate only: do not apply until the exact 146-entry
-- Staging migration-source manifest and replay preflight are accepted.
-- No Production changes. Invoice/payment bill-to church_id, currency, pricing,
-- settlement references and historic invoice/payment rows remain unchanged.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $m24d1_preflight$
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.organization_billing_accounts') IS NULL
       OR to_regclass('public.church_subscriptions') IS NULL
       OR to_regclass('public.church_invoices') IS NULL
       OR to_regclass('public.church_payments') IS NULL THEN
        RAISE EXCEPTION 'M2.4-D1 requires the M2.3 organization, branch, subscription and billing foundation.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'church_subscriptions'
          AND column_name = 'organization_id'
    ) OR NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'is_billable_member'
    ) OR NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'profile_status_snapshot'
    ) OR NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'profile_is_blocked_snapshot'
    ) THEN
        RAISE EXCEPTION 'M2.4-D1 requires organization_id and the M2.4-B account/billable snapshots.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions AS s
        LEFT JOIN public.church_organization_branches AS b
          ON b.organization_id = s.organization_id
         AND b.church_id = s.church_id
        WHERE s.organization_id IS NULL OR b.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.4-D1 found a subscription whose original bill-to church is not mapped to its organization.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions
        GROUP BY organization_id
        HAVING count(*) > 1
    ) THEN
        RAISE EXCEPTION 'M2.4-D1 found more than one subscription for an organization.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions AS s
        JOIN public.organization_billing_accounts AS ba
          ON ba.organization_id = s.organization_id
        WHERE s.church_id IS DISTINCT FROM ba.bill_to_church_id
    ) THEN
        RAISE EXCEPTION 'M2.4-D1 found a subscription whose church_id differs from the organization's original bill-to branch.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_organizations AS o
        LEFT JOIN public.organization_billing_accounts AS ba
          ON ba.organization_id = o.id
        WHERE ba.organization_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.4-D1 found an organization without its billing account.';
    END IF;
END;
$m24d1_preflight$;

-- Entitlement is resolved through the selected branch -> organization ->
-- unique organization subscription. The actual invoice grace window must
-- still match the subscription's immutable original bill-to church_id.
CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(
    p_church_id uuid,
    p_as_of timestamptz DEFAULT pg_catalog.statement_timestamp()
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_organization_id uuid;
    v_organization_status text;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_bill_to_church_id uuid;
BEGIN
    IF p_church_id IS NULL OR p_as_of IS NULL THEN
        RETURN false;
    END IF;

    SELECT b.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS b
     WHERE b.church_id = p_church_id;

    IF v_organization_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT o.status
      INTO v_organization_status
      FROM public.church_organizations AS o
     WHERE o.id = v_organization_id;

    IF NOT FOUND OR v_organization_status IS DISTINCT FROM 'active' THEN
        RETURN false;
    END IF;

    SELECT s.*
      INTO v_subscription
      FROM public.church_subscriptions AS s
     WHERE s.organization_id = v_organization_id;

    IF NOT FOUND THEN
        RETURN false;
    END IF;

    v_bill_to_church_id := v_subscription.church_id;

    CASE v_subscription.status
        WHEN 'trial' THEN
            RETURN (
                v_subscription.trial_starts_at IS NOT NULL
                AND v_subscription.trial_ends_at IS NOT NULL
                AND v_subscription.trial_starts_at <= p_as_of
                AND v_subscription.trial_ends_at > p_as_of
            ) OR (
                v_subscription.current_period_start IS NOT NULL
                AND v_subscription.current_period_end IS NOT NULL
                AND v_subscription.current_period_start <= p_as_of
                AND v_subscription.current_period_end > p_as_of
            );
        WHEN 'active' THEN
            RETURN v_subscription.current_period_start IS NOT NULL
               AND v_subscription.current_period_end IS NOT NULL
               AND v_subscription.current_period_start <= p_as_of
               AND v_subscription.current_period_end > p_as_of;
        WHEN 'past_due' THEN
            RETURN EXISTS (
                SELECT 1
                FROM public.church_invoices AS i
                WHERE i.church_id = v_bill_to_church_id
                  AND i.subscription_id = v_subscription.id
                  AND i.status IN ('issued', 'overdue')
                  AND i.paid_at IS NULL
                  AND i.issued_at IS NOT NULL
                  AND i.issued_at <= p_as_of
                  AND i.grace_period_days_snapshot IS NOT NULL
                  AND i.grace_expires_at IS NOT NULL
                  AND i.grace_expires_at > p_as_of
            )
            AND NOT EXISTS (
                SELECT 1
                FROM public.church_invoices AS i
                WHERE i.church_id = v_bill_to_church_id
                  AND i.subscription_id = v_subscription.id
                  AND i.status IN ('issued', 'overdue')
                  AND (
                      i.paid_at IS NOT NULL
                      OR i.issued_at IS NULL
                      OR i.issued_at > p_as_of
                      OR i.grace_period_days_snapshot IS NULL
                      OR i.grace_expires_at IS NULL
                      OR i.grace_expires_at <= p_as_of
                      OR EXISTS (
                          SELECT 1
                          FROM public.church_payments AS cp
                          WHERE cp.invoice_id = i.id
                            AND cp.church_id = v_bill_to_church_id
                            AND cp.status = 'completed'
                      )
                  )
            );
        WHEN 'exempt' THEN
            RETURN true;
        WHEN 'suspended' THEN
            RETURN false;
        WHEN 'cancelled' THEN
            RETURN false;
        ELSE
            RETURN false;
    END CASE;
END;
$function$;

-- Tighten the M2.4-A subscription mapper: a subscription must remain anchored
-- to the organization's original billing-account bill-to branch, not merely
-- any branch in the same organization. Historical invoices/payments reference
-- this exact church_id and currency through composite foreign keys.
CREATE OR REPLACE FUNCTION private.m2_map_church_subscription_organization()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_expected_organization_id uuid;
    v_expected_bill_to_church_id uuid;
BEGIN
    IF NEW.church_id IS NULL THEN
        RAISE EXCEPTION 'A subscription must have its original bill-to church branch.'
            USING ERRCODE = '23502';
    END IF;

    SELECT b.organization_id, ba.bill_to_church_id
      INTO v_expected_organization_id, v_expected_bill_to_church_id
      FROM public.church_organization_branches AS b
      JOIN public.organization_billing_accounts AS ba
        ON ba.organization_id = b.organization_id
     WHERE b.church_id = NEW.church_id;

    IF v_expected_organization_id IS NULL
       OR v_expected_bill_to_church_id IS NULL THEN
        RAISE EXCEPTION 'Church % has no organization billing-account mapping; a subscription cannot be created or changed.',
            NEW.church_id
            USING ERRCODE = '23503';
    END IF;

    IF NEW.church_id IS DISTINCT FROM v_expected_bill_to_church_id THEN
        RAISE EXCEPTION 'Subscription bill-to branch must remain the organization billing account anchor (%).',
            v_expected_bill_to_church_id
            USING ERRCODE = '23514';
    END IF;

    IF NEW.organization_id IS NULL THEN
        NEW.organization_id := v_expected_organization_id;
    ELSIF NEW.organization_id IS DISTINCT FROM v_expected_organization_id THEN
        RAISE EXCEPTION 'Subscription organization does not match its original bill-to branch %.',
            NEW.church_id
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$;

-- Preserve the helper's existing semantics (all active, unblocked user
-- profiles), but count distinct people across every branch in the organization.
-- The invoice scheduler below applies the stricter member-role billable snapshot.
CREATE OR REPLACE FUNCTION public.get_billable_member_count(p_church_id uuid)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_organization_id uuid;
    v_count integer;
BEGIN
    IF p_church_id IS NULL THEN
        RAISE EXCEPTION 'Church ID is required';
    END IF;

    SELECT b.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS b
     WHERE b.church_id = p_church_id;

    IF v_organization_id IS NULL THEN
        RAISE EXCEPTION 'Church branch is not mapped to an organization';
    END IF;

    SELECT count(DISTINCT bm.user_id)::integer
      INTO v_count
      FROM public.branch_memberships AS bm
     WHERE bm.organization_id = v_organization_id
       AND bm.membership_status = 'active'
       AND bm.profile_status_snapshot = 'active'
       AND bm.profile_is_blocked_snapshot IS FALSE;

    RETURN COALESCE(v_count, 0);
END;
$function$;

-- Schedule and issue exactly one invoice per organization subscription.
-- The invoice, payment, event, checkout and Pesapal records continue to use
-- church_subscriptions.church_id as their original bill-to branch anchor.
CREATE OR REPLACE FUNCTION public.issue_due_church_subscription_invoices()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_subscription record;
    v_member_count integer;
    v_additional_members integer;
    v_months integer;
    v_base_fee numeric(18,2);
    v_additional_fee numeric(18,2);
    v_additional_amount numeric(18,2);
    v_subtotal numeric(18,2);
    v_discount_pct numeric(5,2);
    v_discount_amount numeric(18,2);
    v_total numeric(18,2);
    v_period_start timestamptz;
    v_period_end timestamptz;
    v_invoice_number text;
    v_invoice public.church_invoices%ROWTYPE;
    v_issued_count integer := 0;
    v_missing_snapshot_count integer := 0;
BEGIN
    FOR v_subscription IN
        SELECT
            s.id AS subscription_id,
            s.organization_id,
            s.church_id AS bill_to_church_id,
            s.currency,
            s.base_fee,
            s.additional_member_fee,
            s.pricing_version,
            s.billing_interval,
            s.included_members,
            s.grace_period_days,
            s.trial_ends_at,
            s.current_period_end,
            s.next_invoice_at,
            s.is_internal_test,
            c.name AS bill_to_church_name
        FROM public.church_subscriptions AS s
        JOIN public.church_organizations AS o
          ON o.id = s.organization_id
         AND o.status = 'active'
        JOIN public.churches AS c
          ON c.id = s.church_id
        WHERE s.status IN ('trial', 'active', 'past_due')
          AND COALESCE(s.is_internal_test, false) IS FALSE
          AND COALESCE(s.next_invoice_at, s.current_period_end, s.trial_ends_at) <= v_now
          AND NOT EXISTS (
              SELECT 1
              FROM public.church_invoices AS i
              WHERE i.church_id = s.church_id
                AND i.subscription_id = s.id
                AND i.status IN ('issued', 'overdue')
          )
        ORDER BY COALESCE(s.next_invoice_at, s.current_period_end, s.trial_ends_at), s.id
        FOR UPDATE OF s SKIP LOCKED
    LOOP
        v_period_start := COALESCE(
            v_subscription.next_invoice_at,
            v_subscription.current_period_end,
            v_subscription.trial_ends_at
        );

        IF v_period_start IS NULL OR v_period_start > v_now THEN
            CONTINUE;
        END IF;

        IF v_subscription.billing_interval NOT IN ('monthly', 'two_months', 'quarterly', 'six_months', 'annual') THEN
            CONTINUE;
        END IF;

        IF v_subscription.base_fee IS NULL
           OR v_subscription.base_fee <= 0
           OR v_subscription.additional_member_fee IS NULL
           OR v_subscription.additional_member_fee < 0
        THEN
            v_missing_snapshot_count := v_missing_snapshot_count + 1;
            CONTINUE;
        END IF;

        v_months := CASE v_subscription.billing_interval
            WHEN 'monthly' THEN 1
            WHEN 'two_months' THEN 2
            WHEN 'quarterly' THEN 3
            WHEN 'six_months' THEN 6
            WHEN 'annual' THEN 12
            ELSE NULL
        END;

        IF v_months IS NULL THEN
            CONTINUE;
        END IF;

        SELECT count(DISTINCT bm.user_id)::integer
          INTO v_member_count
          FROM public.branch_memberships AS bm
         WHERE bm.organization_id = v_subscription.organization_id
           AND bm.membership_status = 'active'
           AND bm.is_billable_member IS TRUE
           AND bm.profile_status_snapshot = 'active'
           AND bm.profile_is_blocked_snapshot IS FALSE;

        v_additional_members := GREATEST(v_member_count - v_subscription.included_members, 0);
        v_base_fee := v_subscription.base_fee * v_months;
        v_additional_fee := v_subscription.additional_member_fee * v_months;
        v_additional_amount := v_additional_members * v_additional_fee;
        v_subtotal := v_base_fee + v_additional_amount;
        v_discount_pct := CASE WHEN v_subscription.billing_interval = 'annual' THEN 20 ELSE 0 END;

        IF v_subscription.currency = 'UGX' THEN
            v_discount_amount := round(v_subtotal * v_discount_pct / 100);
            v_total := round(v_subtotal - v_discount_amount);
        ELSE
            v_discount_amount := round(v_subtotal * v_discount_pct / 100, 2);
            v_total := round(v_subtotal - v_discount_amount, 2);
        END IF;

        v_period_end := v_period_start + pg_catalog.make_interval(months => v_months);

        IF EXISTS (
            SELECT 1
            FROM public.church_invoices AS i
            WHERE i.church_id = v_subscription.bill_to_church_id
              AND i.billing_period_start = v_period_start
              AND i.billing_period_end = v_period_end
        ) THEN
            CONTINUE;
        END IF;

        v_invoice_number := 'BM-SUB-' ||
            upper(substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 20));

        INSERT INTO public.church_invoices (
            church_id, subscription_id, invoice_number, currency, pricing_version,
            billing_period_start, billing_period_end, member_count,
            included_members, additional_members, base_fee,
            additional_member_fee, additional_members_amount,
            subtotal_amount, discount_percentage, discount_amount,
            total_amount, status, billing_interval
        ) VALUES (
            v_subscription.bill_to_church_id, v_subscription.subscription_id,
            v_invoice_number, v_subscription.currency, v_subscription.pricing_version,
            v_period_start, v_period_end, v_member_count,
            v_subscription.included_members, v_additional_members,
            v_base_fee, v_additional_fee, v_additional_amount,
            v_subtotal, v_discount_pct, v_discount_amount,
            v_total, 'issued', v_subscription.billing_interval
        )
        RETURNING * INTO v_invoice;

        UPDATE public.church_subscriptions
           SET status = 'past_due',
               updated_at = pg_catalog.clock_timestamp()
         WHERE id = v_subscription.subscription_id
           AND organization_id = v_subscription.organization_id;

        -- Keep the legacy per-church display snapshot aligned across all
        -- branches, while entitlement itself is resolved from the organization.
        UPDATE public.churches AS c
           SET subscription_status = 'past_due'
          FROM public.church_organization_branches AS b
         WHERE b.organization_id = v_subscription.organization_id
           AND b.church_id = c.id;

        INSERT INTO public.subscription_events (
            church_id, subscription_id, invoice_id, event_type,
            description, actor_user_id, metadata
        ) VALUES (
            v_subscription.bill_to_church_id,
            v_subscription.subscription_id,
            v_invoice.id,
            'subscription_invoice_issued',
            'BelieversMeet automatically issued the organization subscription invoice at the scheduled billing date.',
            NULL,
            pg_catalog.jsonb_build_object(
                'organization_id', v_subscription.organization_id,
                'invoice_number', v_invoice.invoice_number,
                'billing_interval', v_invoice.billing_interval,
                'billing_period_months', v_months,
                'billing_period_start', v_invoice.billing_period_start,
                'billing_period_end', v_invoice.billing_period_end,
                'member_count', v_invoice.member_count,
                'currency', v_invoice.currency,
                'pricing_version', v_invoice.pricing_version,
                'total_amount', v_invoice.total_amount,
                'issued_by', 'believersmeet_billing_scheduler',
                'pricing_source', 'subscription_fee_snapshot'
            )
        );

        -- Platform administrators retain their existing operational alert.
        INSERT INTO public.notifications (
            user_id, title, message, is_read, type, content,
            actor_id, church_id, link
        )
        SELECT
            pa.user_id,
            'Subscription invoice issued',
            'BelieversMeet automatically issued invoice ' || v_invoice.invoice_number ||
                ' for ' || v_subscription.bill_to_church_name || ' (' ||
                v_invoice.currency || ' ' || v_invoice.total_amount::text || ').',
            false,
            'subscription_billing',
            'An organization subscription invoice is ready for payment.',
            NULL,
            v_subscription.bill_to_church_id,
            'super-admin.html#super-admin-billing-section'
        FROM private.platform_admins AS pa
        JOIN public.profiles AS p ON p.id = pa.user_id
        WHERE p.status = 'active'
          AND COALESCE(p.is_blocked, false) IS FALSE;

        -- Notify the configured billing contact and active organization Owners.
        -- DISTINCT prevents duplicate notices when one user holds both roles.
        INSERT INTO public.notifications (
            user_id, title, message, is_read, type, content,
            actor_id, church_id, link
        )
        SELECT DISTINCT
            recipient.user_id,
            'Organization subscription invoice ready',
            'BelieversMeet issued invoice ' || v_invoice.invoice_number ||
                ' for ' || v_invoice.currency || ' ' || v_invoice.total_amount::text ||
                '. Open Subscriptions & Billing to review and pay.',
            false,
            'subscription_billing',
            'A new organization subscription invoice is ready for payment.',
            NULL,
            v_subscription.bill_to_church_id,
            'subscriptions.html'
        FROM (
            SELECT ba.billing_contact_user_id AS user_id
            FROM public.organization_billing_accounts AS ba
            WHERE ba.organization_id = v_subscription.organization_id
              AND ba.billing_contact_user_id IS NOT NULL
            UNION
            SELECT ora.user_id
            FROM public.organization_role_assignments AS ora
            WHERE ora.organization_id = v_subscription.organization_id
              AND ora.role_code = 'owner'
              AND ora.assignment_status = 'active'
              AND ora.revoked_at IS NULL
        ) AS recipient
        JOIN public.profiles AS p ON p.id = recipient.user_id
        JOIN public.organization_memberships AS om
          ON om.organization_id = v_subscription.organization_id
         AND om.user_id = recipient.user_id
         AND om.membership_status = 'active'
         AND om.profile_status_snapshot = 'active'
         AND om.profile_is_blocked_snapshot IS FALSE
        WHERE p.status = 'active'
          AND COALESCE(p.is_blocked, false) IS FALSE;

        v_issued_count := v_issued_count + 1;
    END LOOP;

    RETURN pg_catalog.jsonb_build_object(
        'issued_count', v_issued_count,
        -- Retain both legacy response keys for existing scheduler consumers.
        'missing_enabled_price_count', v_missing_snapshot_count,
        'missing_price_snapshot_count', v_missing_snapshot_count,
        'checked_at', v_now
    );
END;
$function$;

COMMENT ON FUNCTION private.m2_map_church_subscription_organization() IS
    'M2.4-D1 enforces the immutable organization billing-account bill-to branch anchor for subscription writes.';
COMMENT ON FUNCTION private.church_has_subscription_entitlement(uuid, timestamptz) IS
    'M2.4-D1 organization-aware entitlement. Resolves a branch to its organization subscription and checks past-due grace against the subscription original bill-to branch.';
COMMENT ON FUNCTION public.get_billable_member_count(uuid) IS
    'M2.4-D1 organization-wide distinct active profile count across explicit branch memberships. Invoice pricing uses the narrower member-role snapshot in the scheduler.';
COMMENT ON FUNCTION public.issue_due_church_subscription_invoices() IS
    'M2.4-D1 issues one invoice per organization subscription, counts distinct active billable member users across branches, and preserves the original bill-to church and currency for all invoice/payment settlement records.';

COMMIT;