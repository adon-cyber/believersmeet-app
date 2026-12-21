-- BelieversMeet — Event Ticketing Tranche 2D
-- Paid-ticket fulfillment -> existing event_registrations + event_attendees.
-- Review candidate for BelieversMeet Staging only. Do not execute in Production.
-- Payment transactions and accounting journals remain authoritative and are never deleted here.

BEGIN
;

DO $preflight$
DECLARE
    v_fn RECORD;
BEGIN
    IF to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('public.event_registrations') IS NULL
       OR to_regclass('public.event_attendees') IS NULL
       OR to_regclass('public.events') IS NULL
       OR to_regclass('public.transactions') IS NULL
       OR to_regclass('public.profiles') IS NULL THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: one or more required tables are missing.';
    END IF;

    IF to_regprocedure('public.event_ticket_process_verified_transaction(uuid)') IS NULL
       OR to_regprocedure('public.event_ticket_mark_fulfillment_failed(uuid,text)') IS NULL
       OR to_regprocedure('public.check_event_active_before_registration()') IS NULL
       OR to_regprocedure('public.enforce_admin_only_event_coupons()') IS NULL THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: expected Tranche 2A payment or registration trigger functions are missing.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_proc p
        WHERE p.oid IN (
            to_regprocedure('public.check_event_active_before_registration()'),
            to_regprocedure('public.enforce_admin_only_event_coupons()')
        )
          AND (
              p.prosecdef IS NOT TRUE
              OR pg_get_userbyid(p.proowner) <> 'postgres'
              OR NOT COALESCE(p.proconfig @> ARRAY['search_path=""']::text[], false)
          )
    ) THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: registration trigger functions must be postgres-owned SECURITY DEFINER functions with an empty search_path.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name IN ('event_registrations', 'event_attendees')
          AND column_name = 'event_ticket_order_id'
    ) THEN
        RAISE EXCEPTION 'Tranche 2D objects already exist; refusing to replace or overwrite them.';
    END IF;

    IF to_regprocedure('public.event_ticket_sync_registration(uuid)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_guard_registration_delete()') IS NOT NULL
       OR EXISTS (
            SELECT 1 FROM pg_trigger
            WHERE tgrelid = 'public.event_registrations'::regclass
              AND tgname = 'event_registrations_guard_ticket_delete_trg'
              AND NOT tgisinternal
       ) THEN
        RAISE EXCEPTION 'Tranche 2D helper objects already exist; refusing to replace them.';
    END IF;

    IF to_regclass('public.event_registrations_event_id_profile_id_key') IS NULL
       OR to_regclass('public.event_attendees_event_id_user_id_key') IS NULL THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: expected event/member uniqueness constraints are missing.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public' AND c.relname = 'event_registrations'
          AND c.relrowsecurity AND NOT c.relforcerowsecurity
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public' AND c.relname = 'event_attendees'
          AND c.relrowsecurity AND NOT c.relforcerowsecurity
    ) THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: registration tables must retain enabled RLS without FORCE RLS for the existing postgres-owned security-definer flow.';
    END IF;

    IF has_table_privilege('anon', 'public.event_registrations', 'INSERT')
       OR has_table_privilege('authenticated', 'public.event_registrations', 'INSERT')
       OR has_table_privilege('service_role', 'public.event_registrations', 'INSERT')
       OR has_table_privilege('anon', 'public.event_attendees', 'INSERT')
       OR has_table_privilege('authenticated', 'public.event_attendees', 'INSERT')
       OR has_table_privilege('service_role', 'public.event_attendees', 'INSERT') THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: an application role has direct INSERT privilege on an attendee table. Do not broaden table access.';
    END IF;

    IF NOT has_table_privilege('postgres', 'public.event_registrations', 'INSERT')
       OR NOT has_table_privilege('postgres', 'public.event_attendees', 'INSERT') THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: postgres function owner lacks required attendee-table INSERT privileges.';
    END IF;

    SELECT p.prosecdef, p.proconfig, pg_get_userbyid(p.proowner) AS owner_name
      INTO v_fn
      FROM pg_proc p
      WHERE p.oid = to_regprocedure('public.event_ticket_process_verified_transaction(uuid)');
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: existing ticket processor could not be read.';
    END IF;
    IF v_fn.prosecdef IS NOT TRUE OR v_fn.owner_name <> 'postgres'
       OR NOT COALESCE(v_fn.proconfig @> ARRAY['search_path=""']::text[], false) THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: existing ticket processor is not the expected postgres-owned SECURITY DEFINER function with an empty search_path.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_registrations'
          AND column_name IN ('id','event_id','profile_id','user_id','registered_at','amount_paid',
                              'coupon_number','is_free','attendee_name','attendee_email','photo_url')
        GROUP BY table_name
        HAVING count(*) = 11
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='event_attendees'
          AND column_name IN ('id','event_id','user_id','user_email','status','updated_at')
        GROUP BY table_name
        HAVING count(*) = 6
    ) THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: attendee table columns do not match the reviewed Staging schema.';
    END IF;

    IF EXISTS (
        SELECT required.table_name, required.column_name
        FROM (VALUES
            ('event_ticket_orders','id'), ('event_ticket_orders','event_id'),
            ('event_ticket_orders','church_id'), ('event_ticket_orders','buyer_user_id'),
            ('event_ticket_orders','merchant_reference'), ('event_ticket_orders','transaction_id'),
            ('event_ticket_orders','amount'), ('event_ticket_orders','currency_code'),
            ('event_ticket_orders','payment_status'), ('event_ticket_orders','ticket_status'),
            ('event_ticket_orders','created_at'), ('event_ticket_orders','ticket_issued_at'),
            ('events','id'), ('events','event_date'), ('events','church_id'), ('events','host_church_id'),
            ('profiles','id'), ('profiles','full_name'), ('profiles','email'), ('profiles','avatar_url'),
            ('transactions','id'), ('transactions','church_id'), ('transactions','user_id'),
            ('transactions','merchant_reference'), ('transactions','amount'), ('transactions','currency'),
            ('transactions','status'), ('transactions','payment_type'), ('transactions','payment_method'),
            ('transactions','payer_name'), ('transactions','payer_email')
        ) AS required(table_name, column_name)
        WHERE NOT EXISTS (
            SELECT 1 FROM information_schema.columns c
            WHERE c.table_schema='public'
              AND c.table_name=required.table_name
              AND c.column_name=required.column_name
        )
    ) THEN
        RAISE EXCEPTION 'Tranche 2D preflight failed: ticket, event, profile, or transaction columns do not match the reviewed Staging schema.';
    END IF;
END;
$preflight$
;

-- Link both legacy attendee projections to the authoritative ticket order.
-- These are nullable for all pre-existing free registrations/attendees.
ALTER TABLE public.event_registrations
    ADD COLUMN event_ticket_order_id UUID
    REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT
;

ALTER TABLE public.event_attendees
    ADD COLUMN event_ticket_order_id UUID
    REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT
;

CREATE UNIQUE INDEX event_registrations_event_ticket_order_id_uidx
    ON public.event_registrations (event_ticket_order_id)
    WHERE event_ticket_order_id IS NOT NULL
;

CREATE UNIQUE INDEX event_attendees_event_ticket_order_id_uidx
    ON public.event_attendees (event_ticket_order_id)
    WHERE event_ticket_order_id IS NOT NULL
;

COMMENT ON COLUMN public.event_registrations.event_ticket_order_id IS
    'Links a paid event registration to its authoritative event_ticket_orders row. NULL for existing free registrations and non-ticket entries.'
;

COMMENT ON COLUMN public.event_attendees.event_ticket_order_id IS
    'Links a paid event attendee projection to its authoritative event_ticket_orders row. NULL for existing non-ticket entries.'
;

-- Keep the existing UTC end-of-event-day cutoff, but allow delayed payment
-- fulfillment when the verified ticket order was created before that cutoff.
CREATE OR REPLACE FUNCTION public.check_event_active_before_registration()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    target_event_date timestamptz;
    event_deadline timestamptz;
    v_valid_ticket_order_id uuid;
BEGIN
    IF TG_OP = 'UPDATE'
       AND OLD.event_id IS NOT DISTINCT FROM NEW.event_id THEN
        RETURN NEW;
    END IF;

    SELECT e.event_date
      INTO target_event_date
      FROM public.events AS e
     WHERE e.id = NEW.event_id;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    event_deadline :=
        (((target_event_date AT TIME ZONE 'UTC')::date + 1)::timestamp
          AT TIME ZONE 'UTC');

    IF pg_catalog.clock_timestamp() >= event_deadline THEN
        SELECT o.id
          INTO v_valid_ticket_order_id
          FROM public.event_ticket_orders AS o
          JOIN public.transactions AS t ON t.id = o.transaction_id
         WHERE o.id = NEW.event_ticket_order_id
           AND o.event_id = NEW.event_id
           AND o.buyer_user_id = NEW.profile_id
           AND NEW.user_id = o.buyer_user_id
           AND NEW.is_free IS FALSE
           AND NEW.coupon_number IS NULL
           AND NEW.amount_paid IS NOT DISTINCT FROM o.amount
           AND o.created_at < event_deadline
           AND o.payment_status = 'COMPLETED'
           AND o.ticket_status = 'ISSUED'
           AND t.status = 'COMPLETED'
           AND t.payment_type = 'event_ticket'
           AND pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
           AND t.user_id = o.buyer_user_id
           AND t.merchant_reference = o.merchant_reference
           AND t.amount = o.amount
           AND pg_catalog.upper(COALESCE(t.currency, 'UGX')) = o.currency_code
         LIMIT 1;

        IF v_valid_ticket_order_id IS NULL THEN
            RAISE EXCEPTION 'Registration closed: This event has ended.';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$
;

-- Preserve the existing member/coupon protections. Only a row carrying the
-- exact verified, completed, issued ticket-order reference may represent paid
-- registration details without an event-manager action.
CREATE OR REPLACE FUNCTION public.enforce_admin_only_event_coupons()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NEW.event_ticket_order_id IS NOT NULL THEN
        IF EXISTS (
            SELECT 1
              FROM public.event_ticket_orders AS o
              JOIN public.transactions AS t ON t.id = o.transaction_id
             WHERE o.id = NEW.event_ticket_order_id
               AND o.event_id = NEW.event_id
               AND o.buyer_user_id = NEW.profile_id
               AND NEW.user_id = o.buyer_user_id
               AND NEW.coupon_number IS NULL
               AND NEW.amount_paid IS NOT DISTINCT FROM o.amount
               AND NEW.is_free IS FALSE
               AND o.payment_status = 'COMPLETED'
               AND o.ticket_status = 'ISSUED'
               AND t.status = 'COMPLETED'
               AND t.payment_type = 'event_ticket'
               AND pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
               AND t.user_id = o.buyer_user_id
               AND t.merchant_reference = o.merchant_reference
               AND t.amount = o.amount
               AND pg_catalog.upper(COALESCE(t.currency, 'UGX')) = o.currency_code
        ) THEN
            RETURN NEW;
        END IF;

        RAISE EXCEPTION 'A ticket-linked registration may only be changed by the verified ticket fulfillment lifecycle.'
            USING ERRCODE = '55000';
    END IF;

    IF public.can_manage_event(NEW.event_id) THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.profile_id IS DISTINCT FROM auth.uid()
           OR (NEW.user_id IS NOT NULL AND NEW.user_id <> auth.uid())
           OR NEW.coupon_number IS NOT NULL
           OR COALESCE(NEW.amount_paid, 0) <> 0
           OR COALESCE(NEW.is_free, false) IS NOT TRUE
        THEN
            RAISE EXCEPTION
                'Members may only register themselves without coupon or payment details.'
                USING ERRCODE = '42501';
        END IF;

    ELSIF TG_OP = 'UPDATE' THEN
        IF NEW.coupon_number IS DISTINCT FROM OLD.coupon_number
           OR NEW.amount_paid IS DISTINCT FROM OLD.amount_paid
           OR NEW.is_free IS DISTINCT FROM OLD.is_free
        THEN
            RAISE EXCEPTION
                'Only an authorised event manager may modify coupon or payment details.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$
;

-- Prevent ordinary event-manager/free-registration operations from deleting an
-- active paid registration. Reversal processing first marks the linked ticket
-- order REVERSED/REVOKED, which is the only permitted delete path.
CREATE FUNCTION public.event_ticket_guard_registration_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_payment_status TEXT;
    v_ticket_status TEXT;
BEGIN
    IF OLD.event_ticket_order_id IS NULL THEN
        RETURN OLD;
    END IF;

    SELECT o.payment_status, o.ticket_status
      INTO v_payment_status, v_ticket_status
      FROM public.event_ticket_orders AS o
     WHERE o.id = OLD.event_ticket_order_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The linked ticket order was not found; registration deletion is blocked.'
            USING ERRCODE = '23503';
    END IF;

    IF v_payment_status IS DISTINCT FROM 'REVERSED'
       OR v_ticket_status IS DISTINCT FROM 'REVOKED' THEN
        RAISE EXCEPTION 'An active paid ticket registration cannot be removed from the event roster.'
            USING ERRCODE = '55000';
    END IF;

    RETURN OLD;
END;
$function$
;

REVOKE ALL ON FUNCTION public.event_ticket_guard_registration_delete() FROM PUBLIC, anon, authenticated, service_role
;

CREATE TRIGGER event_registrations_guard_ticket_delete_trg
BEFORE DELETE ON public.event_registrations
FOR EACH ROW
EXECUTE FUNCTION public.event_ticket_guard_registration_delete()
;

-- Internal idempotent bridge. It creates/repairs both attendee projections for
-- one verified completed+issued ticket. It deliberately refuses to overwrite
-- an unrelated registration or attendee row for the same event/member.
CREATE FUNCTION public.event_ticket_sync_registration(p_order_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_order RECORD;
    v_deadline TIMESTAMPTZ;
    v_email TEXT;
    v_name TEXT;
    v_registration_id UUID;
    v_attendee_id UUID;
BEGIN
    IF p_order_id IS NULL THEN
        RAISE EXCEPTION 'A ticket order ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT
        o.id, o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
        o.transaction_id, o.amount, o.currency_code, o.payment_status,
        o.ticket_status, o.created_at, o.ticket_issued_at,
        e.church_id AS event_church_id, e.host_church_id, e.event_date,
        p.full_name, p.email AS profile_email, p.avatar_url,
        t.status AS transaction_status, t.payment_type, t.payment_method,
        t.user_id AS transaction_user_id, t.church_id AS transaction_church_id,
        t.merchant_reference AS transaction_reference,
        t.amount AS transaction_amount, t.currency AS transaction_currency,
        t.payer_name, t.payer_email
      INTO v_order
      FROM public.event_ticket_orders AS o
      JOIN public.events AS e ON e.id = o.event_id
      JOIN public.profiles AS p ON p.id = o.buyer_user_id
      JOIN public.transactions AS t ON t.id = o.transaction_id
     WHERE o.id = p_order_id
     FOR UPDATE OF o;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The ticket order, event, buyer profile, or linked payment transaction was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
       OR v_order.transaction_user_id IS DISTINCT FROM v_order.buyer_user_id
       OR v_order.transaction_church_id IS DISTINCT FROM v_order.church_id
       OR v_order.transaction_reference IS DISTINCT FROM v_order.merchant_reference
       OR v_order.transaction_amount IS DISTINCT FROM v_order.amount
       OR pg_catalog.upper(COALESCE(v_order.transaction_currency, 'UGX')) IS DISTINCT FROM v_order.currency_code
       OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'The ticket order is not linked to a matching verified completed Pesapal payment.'
            USING ERRCODE = '23514';
    END IF;

    IF v_order.event_church_id IS DISTINCT FROM v_order.church_id
       OR (v_order.host_church_id IS NOT NULL
           AND v_order.host_church_id IS DISTINCT FROM v_order.church_id) THEN
        RAISE EXCEPTION 'The event revenue-recipient or host church no longer matches the ticket order.'
            USING ERRCODE = '23514';
    END IF;

    v_deadline :=
        (((v_order.event_date AT TIME ZONE 'UTC')::date + 1)::timestamp
          AT TIME ZONE 'UTC');
    IF v_order.created_at >= v_deadline THEN
        RAISE EXCEPTION 'The ticket order was not created before the event registration deadline.'
            USING ERRCODE = '55000';
    END IF;

    v_email := COALESCE(
        NULLIF(pg_catalog.btrim(v_order.profile_email), ''),
        NULLIF(pg_catalog.btrim(v_order.payer_email), '')
    );
    IF v_email IS NULL THEN
        RAISE EXCEPTION 'No usable email address is available for the ticket buyer.'
            USING ERRCODE = '23502';
    END IF;

    v_name := COALESCE(
        NULLIF(pg_catalog.btrim(v_order.full_name), ''),
        NULLIF(pg_catalog.btrim(v_order.payer_name), ''),
        'Member'
    );

    INSERT INTO public.event_registrations AS current_registration (
        event_id, profile_id, registered_at, amount_paid, coupon_number,
        is_free, attendee_name, attendee_email, photo_url, user_id,
        event_ticket_order_id
    ) VALUES (
        v_order.event_id, v_order.buyer_user_id,
        COALESCE(v_order.ticket_issued_at, pg_catalog.clock_timestamp()),
        v_order.amount, NULL, FALSE, v_name, v_email,
        v_order.avatar_url, v_order.buyer_user_id, v_order.id
    )
    ON CONFLICT (event_id, profile_id) DO UPDATE
       SET registered_at = LEAST(current_registration.registered_at, EXCLUDED.registered_at),
           amount_paid = EXCLUDED.amount_paid,
           is_free = FALSE,
           attendee_name = EXCLUDED.attendee_name,
           attendee_email = EXCLUDED.attendee_email,
           photo_url = EXCLUDED.photo_url,
           user_id = EXCLUDED.user_id
     WHERE current_registration.event_ticket_order_id = EXCLUDED.event_ticket_order_id
    RETURNING current_registration.id INTO v_registration_id;

    IF v_registration_id IS NULL THEN
        RAISE EXCEPTION 'An unrelated event registration already exists for this member. Manual review is required; it was not overwritten.'
            USING ERRCODE = '23505';
    END IF;

    INSERT INTO public.event_attendees AS current_attendee (
        event_id, user_id, user_email, status, event_ticket_order_id
    ) VALUES (
        v_order.event_id, v_order.buyer_user_id, v_email, 'registered', v_order.id
    )
    ON CONFLICT (event_id, user_id) DO UPDATE
       SET user_email = EXCLUDED.user_email,
           status = CASE
               WHEN pg_catalog.lower(COALESCE(current_attendee.status, '')) IN ('revoked', 'cancelled')
                   THEN 'registered'
               ELSE current_attendee.status
           END,
           updated_at = pg_catalog.clock_timestamp()
     WHERE current_attendee.event_ticket_order_id = EXCLUDED.event_ticket_order_id
    RETURNING current_attendee.id INTO v_attendee_id;

    IF v_attendee_id IS NULL THEN
        RAISE EXCEPTION 'An unrelated event attendee record already exists for this member. Manual review is required; it was not overwritten.'
            USING ERRCODE = '23505';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'event_id', v_order.event_id,
        'buyer_user_id', v_order.buyer_user_id,
        'event_registration_id', v_registration_id,
        'event_attendee_id', v_attendee_id,
        'registration_synced', TRUE,
        'attendee_synced', TRUE
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.event_ticket_sync_registration(UUID) FROM PUBLIC, anon, authenticated, service_role
;

-- Replaces the Tranche 2A fulfillment RPC. COMPLETED payment is persisted
-- before the attendee-sync savepoint. A sync error therefore leaves payment
-- COMPLETED and records FULFILLMENT_FAILED for a later server-side retry.
CREATE OR REPLACE FUNCTION public.event_ticket_process_verified_transaction(p_transaction_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(
        auth.role(),
        pg_catalog.current_setting('request.jwt.claim.role', TRUE),
        ''
    );
    v_transaction RECORD;
    v_order RECORD;
    v_now TIMESTAMPTZ := pg_catalog.clock_timestamp();
    v_sync_result JSONB;
    v_error TEXT;
    v_sqlstate TEXT;
    v_was_issued BOOLEAN := FALSE;
    v_cleanup_error TEXT;
    v_already_reversed BOOLEAN := FALSE;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server payment integration may fulfill event tickets.'
            USING ERRCODE = '42501';
    END IF;

    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference,
           t.amount, pg_catalog.upper(COALESCE(t.currency, 'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           t.pesapal_completed_at, t.pesapal_reversed_at
      INTO v_transaction
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The payment transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_transaction.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_transaction.payment_method, '')) IS DISTINCT FROM 'pesapal'
       OR v_transaction.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'The transaction is not a valid Pesapal event-ticket payment.'
            USING ERRCODE = '23514';
    END IF;

    IF v_transaction.status NOT IN ('COMPLETED', 'FAILED', 'REVERSED') THEN
        RAISE EXCEPTION 'Only verified COMPLETED, FAILED or REVERSED transactions can change ticket status.'
            USING ERRCODE = '55000';
    END IF;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.merchant_reference, o.transaction_id, o.amount,
           o.currency_code, o.payment_status, o.ticket_status,
           o.payment_completed_at, o.ticket_issued_at, o.ticket_revoked_at
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No event-ticket order is linked to this payment transaction.'
            USING ERRCODE = '23503';
    END IF;

    IF v_order.church_id IS DISTINCT FROM v_transaction.church_id
       OR v_order.buyer_user_id IS DISTINCT FROM v_transaction.user_id
       OR v_order.merchant_reference IS DISTINCT FROM v_transaction.merchant_reference
       OR v_order.amount IS DISTINCT FROM v_transaction.amount
       OR v_order.currency_code IS DISTINCT FROM v_transaction.currency THEN
        RAISE EXCEPTION 'The event-ticket order does not match the verified payment transaction.'
            USING ERRCODE = '23514';
    END IF;

    IF v_transaction.status = 'FAILED' THEN
        IF v_order.payment_status IN ('COMPLETED', 'REVERSED', 'REFUNDED')
           OR v_order.ticket_status IN ('ISSUED', 'REVOKED') THEN
            RAISE EXCEPTION 'A terminal ticket order cannot be downgraded to a failed payment.'
                USING ERRCODE = '55000';
        END IF;

        UPDATE public.event_ticket_orders o
           SET payment_status = 'FAILED',
               payment_failure_reason = 'Pesapal verified that the payment failed or was invalid.',
               fulfillment_error = NULL
         WHERE o.id = v_order.id;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', p_transaction_id,
            'payment_status', 'FAILED',
            'ticket_status', v_order.ticket_status,
            'idempotent_replay', FALSE
        );
    END IF;

    IF v_transaction.status = 'COMPLETED' THEN
        IF v_order.payment_status IN ('REVERSED', 'REFUNDED')
           OR v_order.ticket_status = 'REVOKED' THEN
            RAISE EXCEPTION 'A reversed or revoked ticket order cannot be reactivated by a completion notification.'
                USING ERRCODE = '55000';
        END IF;

        v_was_issued := v_order.payment_status = 'COMPLETED'
                        AND v_order.ticket_status = 'ISSUED';

        -- This update is deliberately outside the exception sub-block below.
        UPDATE public.event_ticket_orders o
           SET payment_status = 'COMPLETED',
               payment_completed_at = COALESCE(
                   o.payment_completed_at,
                   v_transaction.pesapal_completed_at,
                   v_now
               ),
               payment_failure_reason = NULL
         WHERE o.id = v_order.id;

        BEGIN
            UPDATE public.event_ticket_orders o
               SET ticket_status = 'ISSUED',
                   ticket_issued_at = COALESCE(o.ticket_issued_at, v_now),
                   ticket_revoked_at = NULL,
                   fulfillment_error = NULL
             WHERE o.id = v_order.id;

            v_sync_result := public.event_ticket_sync_registration(v_order.id);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS
                v_error = MESSAGE_TEXT,
                v_sqlstate = RETURNED_SQLSTATE;

            UPDATE public.event_ticket_orders o
               SET payment_status = 'COMPLETED',
                   ticket_status = 'FULFILLMENT_FAILED',
                   fulfillment_error = pg_catalog.left(
                       'Attendee registration integration failed [' || COALESCE(v_sqlstate, 'unknown') || ']: ' ||
                       COALESCE(v_error, 'Unknown registration integration error.'),
                       1000
                   )
             WHERE o.id = v_order.id;

            RETURN pg_catalog.jsonb_build_object(
                'order_id', v_order.id,
                'transaction_id', p_transaction_id,
                'payment_status', 'COMPLETED',
                'ticket_status', 'FULFILLMENT_FAILED',
                'idempotent_replay', FALSE,
                'retry_required', TRUE,
                'fulfillment_error', pg_catalog.left(COALESCE(v_error, 'Registration integration failed.'), 1000)
            );
        END;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', p_transaction_id,
            'payment_status', 'COMPLETED',
            'ticket_status', 'ISSUED',
            'idempotent_replay', v_was_issued,
            'retry_required', FALSE,
            'registration', v_sync_result
        );
    END IF;

    -- A verified reversal revokes the order and removes only the attendee rows
    -- linked to this order. The transaction/payment audit record is untouched.
    v_already_reversed := v_order.payment_status = 'REVERSED'
                          AND v_order.ticket_status = 'REVOKED';

    UPDATE public.event_ticket_orders o
       SET payment_status = 'REVERSED',
           ticket_status = 'REVOKED',
           ticket_revoked_at = COALESCE(o.ticket_revoked_at, v_now),
           fulfillment_error = NULL
     WHERE o.id = v_order.id;

    BEGIN
        DELETE FROM public.event_registrations r
         WHERE r.event_ticket_order_id = v_order.id;

        UPDATE public.event_attendees a
           SET status = 'revoked',
               updated_at = pg_catalog.clock_timestamp()
         WHERE a.event_ticket_order_id = v_order.id;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS
            v_cleanup_error = MESSAGE_TEXT;
        UPDATE public.event_ticket_orders o
           SET fulfillment_error = pg_catalog.left(
               'Ticket is revoked; attendee-roster cleanup requires review: ' ||
               COALESCE(v_cleanup_error, 'Unknown cleanup error.'),
               1000
           )
         WHERE o.id = v_order.id;
    END;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'transaction_id', p_transaction_id,
        'payment_status', 'REVERSED',
        'ticket_status', 'REVOKED',
        'idempotent_replay', v_already_reversed,
        'attendee_cleanup_required', EXISTS (
            SELECT 1 FROM public.event_registrations r
            WHERE r.event_ticket_order_id = v_order.id
        ) OR EXISTS (
            SELECT 1 FROM public.event_attendees a
            WHERE a.event_ticket_order_id = v_order.id
              AND a.status IS DISTINCT FROM 'revoked'
        )
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.event_ticket_process_verified_transaction(UUID) FROM PUBLIC, anon, authenticated
;

GRANT EXECUTE ON FUNCTION public.event_ticket_process_verified_transaction(UUID) TO service_role
;

COMMIT
;
