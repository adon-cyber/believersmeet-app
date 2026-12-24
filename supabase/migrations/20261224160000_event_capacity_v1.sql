-- BelieversMeet Event Capacity V1
-- Additive capacity enforcement for free registrations and paid member/guest ticket orders.
-- Draft candidate only: validate in disposable PostgreSQL 17 CI before any Staging rollout.
-- Does not change existing event, payment, invitation, or attendance records.

BEGIN;

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Event Capacity V1 must be installed by postgres.';
    END IF;

    IF to_regclass('public.events') IS NULL
       OR to_regclass('public.event_registrations') IS NULL
       OR to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('private.event_drafts') IS NULL THEN
        RAISE EXCEPTION 'Event Capacity V1 core event, ticket-order and draft prerequisites are missing.';
    END IF;

    -- This private table is created by the Event Guest / Manual Payment foundation.
    -- That migration is not yet recorded in the live Staging ledger; V1 must be
    -- rolled out only after that reviewed foundation (including its hardening) lands.
    IF to_regclass('private.event_ticket_manual_payments') IS NULL THEN
        RAISE EXCEPTION 'Event Capacity V1 depends on migration 20261217180000_add_event_guest_manual_payment_workflow.sql. Apply the reviewed Event Guest / Manual Payment foundation before Capacity V1; do not apply this migration alone.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='private'
           AND table_name='event_ticket_manual_payments'
           AND column_name IN ('order_id','status')
         GROUP BY table_schema,table_name
         HAVING count(*)=2
    ) THEN
        RAISE EXCEPTION 'Event Capacity V1 requires the order_id and status columns from the Event Guest / Manual Payment foundation.';
    END IF;

    IF to_regprocedure('public.create_event_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text)') IS NULL
       OR to_regprocedure('public.save_event_draft_secure(uuid,jsonb)') IS NULL
       OR to_regprocedure('public.publish_event_draft_secure(uuid)') IS NULL
       OR to_regprocedure('public.can_view_event(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Event Capacity V1 secure event and draft RPC prerequisites are missing.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='event_registrations'
           AND column_name='event_ticket_order_id'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='event_ticket_orders'
           AND column_name IN ('payment_status','ticket_status','expires_at','transaction_id')
         GROUP BY table_name
         HAVING count(*)=4
    ) THEN
        RAISE EXCEPTION 'Event Capacity V1 requires the linked paid-registration and ticket-order lifecycle columns.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='events' AND column_name='capacity'
    ) THEN
        RAISE EXCEPTION 'public.events.capacity already exists; inspect the existing implementation before continuing.';
    END IF;

    IF to_regprocedure('private.event_capacity_occupied_count(uuid,uuid,uuid)') IS NOT NULL
       OR to_regprocedure('public.create_event_with_capacity_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer)') IS NOT NULL
       OR to_regprocedure('public.save_event_draft_with_capacity_secure(uuid,jsonb)') IS NOT NULL
       OR to_regprocedure('public.publish_event_draft_with_capacity_secure(uuid)') IS NOT NULL
       OR to_regprocedure('public.get_event_capacity_status(uuid[])') IS NOT NULL THEN
        RAISE EXCEPTION 'An Event Capacity V1 object already exists; refusing to replace it.';
    END IF;
END;
$preflight$;

ALTER TABLE public.events
    ADD COLUMN capacity integer;

ALTER TABLE public.events
    ADD CONSTRAINT events_capacity_positive_chk
    CHECK (capacity IS NULL OR capacity BETWEEN 1 AND 1000000);

COMMENT ON COLUMN public.events.capacity IS
    'Optional total admission limit across free registrations and paid member/guest ticket orders. NULL means unlimited.';

-- One event-scoped transaction lock serializes every new seat claim, regardless
-- of whether it arrives through free registration, member checkout or a guest order.
CREATE FUNCTION private.lock_event_capacity(p_event_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'An event is required for capacity validation.' USING ERRCODE='22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_event_id::text, 73194261)
    );
END;
$function$;

ALTER FUNCTION private.lock_event_capacity(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.lock_event_capacity(uuid)
    FROM PUBLIC, anon, authenticated, service_role;

-- A paid ticket order and its linked attendee registration represent one seat,
-- not two. Free/manual coupon registrations without a ticket order count directly.
-- Unsubmitted pending orders release their reservation after expires_at. A pending
-- order with a provider transaction or an awaiting manual receipt keeps its place
-- until the payment lifecycle reaches a terminal state. This count helper is VOLATILE
-- deliberately: when a concurrent insert waits on the event advisory lock, the count
-- must use a fresh READ COMMITTED snapshot after the prior reservation commits.
CREATE FUNCTION private.event_capacity_occupied_count(
    p_event_id uuid,
    p_exclude_order_id uuid DEFAULT NULL,
    p_exclude_registration_id uuid DEFAULT NULL
)
RETURNS bigint
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT pg_catalog.count(*)::bigint
    FROM (
        SELECT registration.id
          FROM public.event_registrations AS registration
         WHERE registration.event_id = p_event_id
           AND registration.event_ticket_order_id IS NULL
           AND registration.id IS DISTINCT FROM p_exclude_registration_id

        UNION ALL

        SELECT ticket_order.id
          FROM public.event_ticket_orders AS ticket_order
         WHERE ticket_order.event_id = p_event_id
           AND ticket_order.id IS DISTINCT FROM p_exclude_order_id
           AND ticket_order.ticket_status IS DISTINCT FROM 'REVOKED'
           AND (
                ticket_order.payment_status = 'COMPLETED'
                OR (
                    ticket_order.payment_status = 'PENDING'
                    AND (
                        ticket_order.expires_at > pg_catalog.statement_timestamp()
                        OR ticket_order.transaction_id IS NOT NULL
                        OR EXISTS (
                            SELECT 1
                              FROM private.event_ticket_manual_payments AS manual_payment
                             WHERE manual_payment.order_id = ticket_order.id
                               AND manual_payment.status = 'awaiting_approval'
                        )
                    )
                )
           )
    ) AS occupied_seats;
$function$;

ALTER FUNCTION private.event_capacity_occupied_count(uuid,uuid,uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_capacity_occupied_count(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION private.parse_event_capacity(p_capacity_text text)
RETURNS integer
LANGUAGE plpgsql
IMMUTABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_capacity_text text := NULLIF(pg_catalog.btrim(COALESCE(p_capacity_text,'')), '');
    v_capacity integer;
BEGIN
    IF v_capacity_text IS NULL THEN
        RETURN NULL;
    END IF;

    IF pg_catalog.length(v_capacity_text) > 7
       OR v_capacity_text !~ '^[1-9][0-9]*$' THEN
        RAISE EXCEPTION 'Event capacity must be a whole number between 1 and 1,000,000, or left blank for unlimited.'
            USING ERRCODE='22023';
    END IF;

    v_capacity := v_capacity_text::integer;
    IF v_capacity NOT BETWEEN 1 AND 1000000 THEN
        RAISE EXCEPTION 'Event capacity must be between 1 and 1,000,000, or left blank for unlimited.'
            USING ERRCODE='22023';
    END IF;

    RETURN v_capacity;
END;
$function$;

ALTER FUNCTION private.parse_event_capacity(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.parse_event_capacity(text)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION private.enforce_event_registration_capacity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_capacity integer;
    v_occupied bigint;
    v_order_event_id uuid;
BEGIN
    IF TG_OP = 'UPDATE'
       AND NEW.event_id IS NOT DISTINCT FROM OLD.event_id
       AND NEW.event_ticket_order_id IS NOT DISTINCT FROM OLD.event_ticket_order_id THEN
        RETURN NEW;
    END IF;

    -- A paid attendee row is a child of an already-reserved ticket order.
    -- It must refer to the same event, and it is counted through its order only.
    IF NEW.event_ticket_order_id IS NOT NULL THEN
        SELECT ticket_order.event_id
          INTO v_order_event_id
          FROM public.event_ticket_orders AS ticket_order
         WHERE ticket_order.id = NEW.event_ticket_order_id;

        IF NOT FOUND OR v_order_event_id IS DISTINCT FROM NEW.event_id THEN
            RAISE EXCEPTION 'A paid attendee registration must reference a ticket order for the same event.'
                USING ERRCODE='23514';
        END IF;

        RETURN NEW;
    END IF;

    PERFORM private.lock_event_capacity(NEW.event_id);

    SELECT event_row.capacity
      INTO v_capacity
      FROM public.events AS event_row
     WHERE event_row.id = NEW.event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event for this registration does not exist.' USING ERRCODE='23503';
    END IF;

    IF v_capacity IS NULL THEN
        RETURN NEW;
    END IF;

    v_occupied := private.event_capacity_occupied_count(
        NEW.event_id,
        NULL,
        CASE WHEN TG_OP='UPDATE' THEN OLD.id ELSE NULL END
    );

    IF v_occupied >= v_capacity THEN
        RAISE EXCEPTION 'This event has reached its attendance capacity. No additional registration was created.'
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.enforce_event_registration_capacity() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.enforce_event_registration_capacity()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_capacity_guard_registration_trg
BEFORE INSERT OR UPDATE OF event_id, event_ticket_order_id
ON public.event_registrations
FOR EACH ROW
EXECUTE FUNCTION private.enforce_event_registration_capacity();

CREATE FUNCTION private.enforce_event_ticket_order_capacity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_capacity integer;
    v_occupied bigint;
    v_new_order_occupies_seat boolean;
BEGIN
    v_new_order_occupies_seat :=
        NEW.ticket_status IS DISTINCT FROM 'REVOKED'
        AND (
            NEW.payment_status = 'COMPLETED'
            OR (
                NEW.payment_status = 'PENDING'
                AND (
                    NEW.expires_at > pg_catalog.statement_timestamp()
                    OR NEW.transaction_id IS NOT NULL
                    OR EXISTS (
                        SELECT 1
                          FROM private.event_ticket_manual_payments AS manual_payment
                         WHERE manual_payment.order_id = NEW.id
                           AND manual_payment.status = 'awaiting_approval'
                    )
                )
            )
        );

    IF NOT v_new_order_occupies_seat THEN
        RETURN NEW;
    END IF;

    PERFORM private.lock_event_capacity(NEW.event_id);

    SELECT event_row.capacity
      INTO v_capacity
      FROM public.events AS event_row
     WHERE event_row.id = NEW.event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event for this ticket order does not exist.' USING ERRCODE='23503';
    END IF;

    IF v_capacity IS NULL THEN
        RETURN NEW;
    END IF;

    v_occupied := private.event_capacity_occupied_count(
        NEW.event_id,
        CASE WHEN TG_OP='UPDATE' THEN OLD.id ELSE NULL END,
        NULL
    );

    IF v_occupied >= v_capacity THEN
        RAISE EXCEPTION 'This event has reached its ticket capacity. No additional ticket order or payment completion can reserve a place.'
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.enforce_event_ticket_order_capacity() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.enforce_event_ticket_order_capacity()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_capacity_guard_ticket_order_trg
BEFORE INSERT OR UPDATE OF event_id, payment_status, ticket_status, expires_at, transaction_id
ON public.event_ticket_orders
FOR EACH ROW
EXECUTE FUNCTION private.enforce_event_ticket_order_capacity();

CREATE FUNCTION private.enforce_event_capacity_limit_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_occupied bigint;
BEGIN
    IF NEW.capacity IS NOT DISTINCT FROM OLD.capacity THEN
        RETURN NEW;
    END IF;

    IF NEW.capacity IS NOT NULL AND NEW.capacity NOT BETWEEN 1 AND 1000000 THEN
        RAISE EXCEPTION 'Event capacity must be between 1 and 1,000,000, or unlimited.'
            USING ERRCODE='22023';
    END IF;

    PERFORM private.lock_event_capacity(NEW.id);

    IF NEW.capacity IS NULL THEN
        RETURN NEW;
    END IF;

    v_occupied := private.event_capacity_occupied_count(NEW.id,NULL,NULL);
    IF v_occupied > NEW.capacity THEN
        RAISE EXCEPTION 'Capacity cannot be reduced below the number of active registrations and ticket reservations (%).',v_occupied
            USING ERRCODE='23514';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.enforce_event_capacity_limit_change() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.enforce_event_capacity_limit_change()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_capacity_guard_limit_change_trg
BEFORE UPDATE OF capacity
ON public.events
FOR EACH ROW
EXECUTE FUNCTION private.enforce_event_capacity_limit_change();

-- Direct event publication remains server-authorized by create_event_secure.
-- This wrapper adds the validated capacity in the same database transaction.
CREATE FUNCTION public.create_event_with_capacity_secure(
    p_title text,
    p_category text,
    p_event_date timestamptz,
    p_location text,
    p_description text,
    p_coupon_color text,
    p_image_url text,
    p_pricing_type text,
    p_ticket_price numeric,
    p_currency_code text,
    p_capacity integer
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_event_id uuid;
BEGIN
    IF p_capacity IS NOT NULL AND p_capacity NOT BETWEEN 1 AND 1000000 THEN
        RAISE EXCEPTION 'Event capacity must be between 1 and 1,000,000, or unlimited.'
            USING ERRCODE='22023';
    END IF;

    v_event_id := public.create_event_secure(
        p_title,p_category,p_event_date,p_location,p_description,
        p_coupon_color,p_image_url,p_pricing_type,p_ticket_price,p_currency_code
    );

    UPDATE public.events
       SET capacity = p_capacity
     WHERE id = v_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The new event was not available for capacity configuration.' USING ERRCODE='P0002';
    END IF;

    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.create_event_with_capacity_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_event_with_capacity_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_event_with_capacity_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer)
    TO authenticated;

-- The existing draft RPC remains the authority for ownership and content validation.
-- This wrapper adds one allowlisted field after that validation succeeds.
CREATE FUNCTION public.save_event_draft_with_capacity_secure(
    p_draft_id uuid,
    p_payload jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_capacity integer;
    v_draft_id uuid;
BEGIN
    IF p_payload IS NULL OR pg_catalog.jsonb_typeof(p_payload) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Event draft data must be a JSON object.' USING ERRCODE='22023';
    END IF;

    v_capacity := private.parse_event_capacity(p_payload->>'capacity');
    v_draft_id := public.save_event_draft_secure(p_draft_id,p_payload);

    UPDATE private.event_drafts AS draft
       SET payload = draft.payload || pg_catalog.jsonb_build_object('capacity',v_capacity),
           updated_at = pg_catalog.clock_timestamp()
     WHERE draft.id = v_draft_id
       AND draft.created_by = auth.uid();

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft could not be updated with its validated capacity.'
            USING ERRCODE='42501';
    END IF;

    RETURN v_draft_id;
END;
$function$;

ALTER FUNCTION public.save_event_draft_with_capacity_secure(uuid,jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_event_draft_with_capacity_secure(uuid,jsonb)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.save_event_draft_with_capacity_secure(uuid,jsonb)
    TO authenticated;

-- Publish the original, already-validated draft and set its capacity atomically.
-- If capacity validation or the final update fails, the event and draft changes roll back.
CREATE FUNCTION public.publish_event_draft_with_capacity_secure(p_draft_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_payload jsonb;
    v_capacity integer;
    v_event_id uuid;
BEGIN
    SELECT draft.payload
      INTO v_payload
      FROM private.event_drafts AS draft
     WHERE draft.id = p_draft_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft was not found.' USING ERRCODE='P0002';
    END IF;

    v_capacity := private.parse_event_capacity(v_payload->>'capacity');
    v_event_id := public.publish_event_draft_secure(p_draft_id);

    UPDATE public.events
       SET capacity = v_capacity
     WHERE id = v_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The published event was not available for capacity configuration.'
            USING ERRCODE='P0002';
    END IF;

    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.publish_event_draft_with_capacity_secure(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.publish_event_draft_with_capacity_secure(uuid)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.publish_event_draft_with_capacity_secure(uuid)
    TO authenticated;

-- Only visible events are returned. No attendee names, identities or payment details
-- are included in this capacity status endpoint.
CREATE FUNCTION public.get_event_capacity_status(p_event_ids uuid[])
RETURNS TABLE (
    event_id uuid,
    capacity integer,
    occupied_count bigint,
    remaining_count bigint,
    is_full boolean
)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to view event capacity.' USING ERRCODE='42501';
    END IF;

    IF p_event_ids IS NULL OR pg_catalog.cardinality(p_event_ids) > 200 THEN
        RAISE EXCEPTION 'Provide no more than 200 event IDs.' USING ERRCODE='22023';
    END IF;

    RETURN QUERY
    SELECT event_row.id,
           event_row.capacity,
           occupied.occupied_count,
           CASE
               WHEN event_row.capacity IS NULL THEN NULL::bigint
               ELSE GREATEST(event_row.capacity::bigint - occupied.occupied_count,0::bigint)
           END AS remaining_count,
           (event_row.capacity IS NOT NULL AND occupied.occupied_count >= event_row.capacity::bigint) AS is_full
      FROM public.events AS event_row
      CROSS JOIN LATERAL (
          SELECT private.event_capacity_occupied_count(event_row.id,NULL,NULL) AS occupied_count
      ) AS occupied
     WHERE event_row.id = ANY(p_event_ids)
       AND public.can_view_event(event_row.id)
     ORDER BY event_row.event_date ASC, event_row.id ASC;
END;
$function$;

ALTER FUNCTION public.get_event_capacity_status(uuid[]) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_event_capacity_status(uuid[])
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.get_event_capacity_status(uuid[])
    TO authenticated;

COMMENT ON FUNCTION public.get_event_capacity_status(uuid[]) IS
'Returns only capacity limits and aggregate occupied/remaining admission counts for events the authenticated caller may view.';

DO $postflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='events'
           AND column_name='capacity' AND data_type='integer' AND is_nullable='YES'
    ) THEN
        RAISE EXCEPTION 'Event capacity column postflight failed.';
    END IF;

    IF (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid='private.event_drafts'::regclass) IS NOT TRUE
       OR (SELECT relforcerowsecurity FROM pg_catalog.pg_class WHERE oid='private.event_drafts'::regclass) IS NOT TRUE THEN
        RAISE EXCEPTION 'Private event draft RLS/force-RLS state was unexpectedly changed.';
    END IF;

    IF pg_catalog.has_function_privilege('anon','public.get_event_capacity_status(uuid[])','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.get_event_capacity_status(uuid[])','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.get_event_capacity_status(uuid[])','EXECUTE') THEN
        RAISE EXCEPTION 'Event capacity status grants do not match the authenticated-only contract.';
    END IF;

END;
$postflight$;

COMMIT;
