-- BelieversMeet — private Pesapal Event Ticket confirmation reference
-- Stores Pesapal confirmation_code outside browser-readable transaction records.
-- Source-only until explicitly reviewed and separately applied to Staging.

BEGIN;

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Event-ticket confirmation persistence must be installed by postgres.';
    END IF;

    IF to_regnamespace('private') IS NULL
       OR to_regclass('public.transactions') IS NULL
       OR to_regclass('public.event_ticket_orders') IS NULL THEN
        RAISE EXCEPTION 'Pesapal confirmation persistence prerequisites are missing.';
    END IF;

    IF to_regprocedure('public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_get_provider_confirmation_code(uuid)') IS NOT NULL
       OR to_regclass('private.event_ticket_provider_confirmations') IS NOT NULL THEN
        RAISE EXCEPTION 'Pesapal confirmation persistence objects already exist; refusing to replace them.';
    END IF;

    IF (
        SELECT count(*)
          FROM information_schema.columns
         WHERE table_schema='public' AND table_name='transactions'
           AND column_name IN ('id','church_id','user_id','merchant_reference','amount','currency','payment_type','payment_method','status')
    ) <> 9 THEN
        RAISE EXCEPTION 'Transactions table does not match the audited event-ticket payment schema.';
    END IF;

    IF (
        SELECT count(*)
          FROM information_schema.columns
         WHERE table_schema='public' AND table_name='event_ticket_orders'
           AND column_name IN ('id','church_id','event_id','buyer_user_id','merchant_reference','transaction_id','amount','currency_code')
    ) <> 8 THEN
        RAISE EXCEPTION 'Event ticket orders table does not match the audited checkout schema.';
    END IF;
END;
$preflight$;

CREATE TABLE private.event_ticket_provider_confirmations (
    transaction_id uuid PRIMARY KEY
        REFERENCES public.transactions(id) ON DELETE RESTRICT,
    order_id uuid NOT NULL UNIQUE
        REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT,
    merchant_reference text NOT NULL UNIQUE,
    confirmation_code text NOT NULL,
    capture_source text NOT NULL
        CHECK (capture_source IN ('ipn','member_verification')),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_provider_confirmation_code_chk
        CHECK (
            pg_catalog.length(confirmation_code) BETWEEN 1 AND 128
            AND confirmation_code !~ '[[:cntrl:]]'
            AND confirmation_code = pg_catalog.btrim(confirmation_code)
        )
);

ALTER TABLE private.event_ticket_provider_confirmations
    ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_provider_confirmations
    FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.event_ticket_provider_confirmations
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.event_ticket_provider_confirmations IS
'Private server-only Pesapal confirmation references for event-ticket transactions. Never expose through browser-readable transaction or order queries.';

CREATE FUNCTION private.prevent_event_ticket_provider_confirmation_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Pesapal event-ticket confirmation evidence is immutable.'
        USING ERRCODE='55000';
END;
$function$;

ALTER FUNCTION private.prevent_event_ticket_provider_confirmation_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.prevent_event_ticket_provider_confirmation_mutation()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_provider_confirmation_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_provider_confirmations
FOR EACH ROW
EXECUTE FUNCTION private.prevent_event_ticket_provider_confirmation_mutation();

CREATE FUNCTION public.event_ticket_store_provider_confirmation_code(
    p_transaction_id uuid,
    p_merchant_reference text,
    p_confirmation_code text,
    p_capture_source text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_transaction record;
    v_existing record;
    v_code text := pg_catalog.btrim(COALESCE(p_confirmation_code,''));
    v_source text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_capture_source,'')));
    v_inserted_rows integer := 0;
BEGIN
    IF p_transaction_id IS NULL
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_merchant_reference,''))) NOT BETWEEN 1 AND 120
       OR pg_catalog.length(v_code) NOT BETWEEN 1 AND 128
       OR v_code ~ '[[:cntrl:]]'
       OR v_source NOT IN ('ipn','member_verification') THEN
        RAISE EXCEPTION 'A valid event-ticket transaction, merchant reference, provider confirmation code and capture source are required.'
            USING ERRCODE='22023';
    END IF;

    SELECT
        t.id AS transaction_id,
        t.church_id,
        t.user_id,
        t.merchant_reference,
        t.amount,
        pg_catalog.upper(COALESCE(t.currency,'')) AS currency_code,
        t.payment_type,
        pg_catalog.lower(COALESCE(t.payment_method,'')) AS payment_method,
        t.status,
        o.id AS order_id,
        o.church_id AS order_church_id,
        o.buyer_user_id,
        o.merchant_reference AS order_reference,
        o.amount AS order_amount,
        pg_catalog.upper(COALESCE(o.currency_code,'')) AS order_currency
    INTO v_transaction
    FROM public.transactions AS t
    JOIN public.event_ticket_orders AS o
      ON o.transaction_id=t.id
    WHERE t.id=p_transaction_id
    FOR SHARE OF t,o;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No event-ticket order is linked to this payment transaction.'
            USING ERRCODE='23503';
    END IF;

    IF v_transaction.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_transaction.payment_method IS DISTINCT FROM 'pesapal'
       OR v_transaction.status IS DISTINCT FROM 'COMPLETED'
       OR v_transaction.merchant_reference IS DISTINCT FROM p_merchant_reference
       OR v_transaction.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$'
       OR v_transaction.order_church_id IS DISTINCT FROM v_transaction.church_id
       OR v_transaction.buyer_user_id IS DISTINCT FROM v_transaction.user_id
       OR v_transaction.order_reference IS DISTINCT FROM v_transaction.merchant_reference
       OR v_transaction.order_amount IS DISTINCT FROM v_transaction.amount
       OR v_transaction.order_currency IS DISTINCT FROM v_transaction.currency_code THEN
        RAISE EXCEPTION 'The completed Pesapal event-ticket transaction does not match its ticket order.'
            USING ERRCODE='23514';
    END IF;
    INSERT INTO private.event_ticket_provider_confirmations (
        transaction_id,order_id,merchant_reference,confirmation_code,capture_source
    )
    VALUES (
        v_transaction.transaction_id,v_transaction.order_id,
        v_transaction.merchant_reference,v_code,v_source
    )
    ON CONFLICT (transaction_id) DO NOTHING;

    GET DIAGNOSTICS v_inserted_rows = ROW_COUNT;

    SELECT stored.order_id,stored.merchant_reference,stored.confirmation_code
      INTO v_existing
      FROM private.event_ticket_provider_confirmations AS stored
     WHERE stored.transaction_id=p_transaction_id;

    IF NOT FOUND
       OR v_existing.order_id IS DISTINCT FROM v_transaction.order_id
       OR v_existing.merchant_reference IS DISTINCT FROM v_transaction.merchant_reference
       OR v_existing.confirmation_code IS DISTINCT FROM v_code THEN
        RAISE EXCEPTION 'A different provider confirmation code is already stored for this event-ticket payment. Manual review is required.'
            USING ERRCODE='23514';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'stored',true,
        'already_stored',v_inserted_rows=0
    );
END;
$function$;

ALTER FUNCTION public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)
    TO service_role;

CREATE FUNCTION public.event_ticket_get_provider_confirmation_code(p_transaction_id uuid)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT stored.confirmation_code
      FROM private.event_ticket_provider_confirmations AS stored
      JOIN public.transactions AS transaction
        ON transaction.id=stored.transaction_id
      JOIN public.event_ticket_orders AS ticket_order
        ON ticket_order.id=stored.order_id
       AND ticket_order.transaction_id=transaction.id
     WHERE transaction.id=p_transaction_id
       AND transaction.payment_type='event_ticket'
       AND transaction.payment_method='pesapal'
       AND transaction.status='COMPLETED'
       AND ticket_order.payment_status='COMPLETED'
     LIMIT 1;
$function$;

ALTER FUNCTION public.event_ticket_get_provider_confirmation_code(uuid)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_get_provider_confirmation_code(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_get_provider_confirmation_code(uuid)
    TO service_role;

COMMENT ON FUNCTION public.event_ticket_store_provider_confirmation_code(uuid,text,text,text) IS
'Stores a verified Pesapal event-ticket confirmation code in a private immutable table. Service-role only; never returns the code.';
COMMENT ON FUNCTION public.event_ticket_get_provider_confirmation_code(uuid) IS
'Returns a confirmation code only to the trusted server service role for a completed Pesapal event-ticket payment.';

DO $postflight$
BEGIN
    IF (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid='private.event_ticket_provider_confirmations'::regclass) IS NOT TRUE
       OR (SELECT relforcerowsecurity FROM pg_catalog.pg_class WHERE oid='private.event_ticket_provider_confirmations'::regclass) IS NOT TRUE THEN
        RAISE EXCEPTION 'Private confirmation evidence RLS/Force-RLS postflight failed.';
    END IF;

    IF pg_catalog.has_table_privilege('anon','private.event_ticket_provider_confirmations','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_provider_confirmations','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_provider_confirmations','SELECT') THEN
        RAISE EXCEPTION 'Direct table SELECT privilege exists for an API role.';
    END IF;

    IF pg_catalog.has_function_privilege('anon','public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_get_provider_confirmation_code(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_get_provider_confirmation_code(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_get_provider_confirmation_code(uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'Confirmation persistence RPC grants do not match the service-role-only contract.';
    END IF;
END;
$postflight$;

COMMIT;

       OR v_transaction.order_church_id IS DISTINCT FROM v_transaction.church_id
       OR v_transaction.buyer_user_id IS DISTINCT FROM v_transaction.user_id
       OR v_transaction.order_reference IS DISTINCT FROM v_transaction.merchant_reference
       OR v_transaction.order_amount IS DISTINCT FROM v_transaction.amount
       OR v_transaction.order_currency IS DISTINCT FROM v_transaction.currency_code THEN
        RAISE EXCEPTION 'The completed Pesapal event-ticket transaction does not match its ticket order.'
            USING ERRCODE='23514';
    END IF;

    INSERT INTO private.event_ticket_provider_confirmations (
        transaction_id,order_id,merchant_reference,confirmation_code,capture_source
    )
    VALUES (
        v_transaction.transaction_id,v_transaction.order_id,
        v_transaction.merchant_reference,v_code,v_source
    )
    ON CONFLICT (transaction_id) DO NOTHING;

    GET DIAGNOSTICS v_inserted_rows = ROW_COUNT;

    SELECT stored.order_id,stored.merchant_reference,stored.confirmation_code
      INTO v_existing
      FROM private.event_ticket_provider_confirmations AS stored
     WHERE stored.transaction_id=p_transaction_id;

    IF NOT FOUND
       OR v_existing.order_id IS DISTINCT FROM v_transaction.order_id
       OR v_existing.merchant_reference IS DISTINCT FROM v_transaction.merchant_reference
       OR v_existing.confirmation_code IS DISTINCT FROM v_code THEN
        RAISE EXCEPTION 'A different provider confirmation code is already stored for this event-ticket payment. Manual review is required.'
            USING ERRCODE='23514';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'stored',true,
        'already_stored',v_inserted_rows=0
    );
END;
$function$;

ALTER FUNCTION public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)
    TO service_role;

CREATE FUNCTION public.event_ticket_get_provider_confirmation_code(p_transaction_id uuid)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT stored.confirmation_code
      FROM private.event_ticket_provider_confirmations AS stored
      JOIN public.transactions AS transaction
        ON transaction.id=stored.transaction_id
      JOIN public.event_ticket_orders AS ticket_order
        ON ticket_order.id=stored.order_id
       AND ticket_order.transaction_id=transaction.id
     WHERE transaction.id=p_transaction_id
       AND transaction.payment_type='event_ticket'
       AND transaction.payment_method='pesapal'
       AND transaction.status='COMPLETED'
       AND ticket_order.payment_status='COMPLETED'
     LIMIT 1;
$function$;

ALTER FUNCTION public.event_ticket_get_provider_confirmation_code(uuid)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_get_provider_confirmation_code(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_get_provider_confirmation_code(uuid)
    TO service_role;

COMMENT ON FUNCTION public.event_ticket_store_provider_confirmation_code(uuid,text,text,text) IS
'Stores a verified Pesapal event-ticket confirmation code in a private immutable table. Service-role only; never returns the code.';
COMMENT ON FUNCTION public.event_ticket_get_provider_confirmation_code(uuid) IS
'Returns a confirmation code only to the trusted server service role for a completed Pesapal event-ticket payment.';

DO $postflight$
BEGIN
    IF (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid='private.event_ticket_provider_confirmations'::regclass) IS NOT TRUE
       OR (SELECT relforcerowsecurity FROM pg_catalog.pg_class WHERE oid='private.event_ticket_provider_confirmations'::regclass) IS NOT TRUE THEN
        RAISE EXCEPTION 'Private confirmation evidence RLS/Force-RLS postflight failed.';
    END IF;

    IF pg_catalog.has_table_privilege('anon','private.event_ticket_provider_confirmations','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_provider_confirmations','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_provider_confirmations','SELECT') THEN
        RAISE EXCEPTION 'Direct table SELECT privilege exists for an API role.';
    END IF;

    IF pg_catalog.has_function_privilege('anon','public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_store_provider_confirmation_code(uuid,text,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_get_provider_confirmation_code(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_get_provider_confirmation_code(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_get_provider_confirmation_code(uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'Confirmation persistence RPC grants do not match the service-role-only contract.';
    END IF;
END;
$postflight$;

COMMIT;
