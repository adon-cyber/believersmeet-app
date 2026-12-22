\set ON_ERROR_STOP on

SELECT set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000001',false);
SELECT set_config('app.test_super_admin','false',false);
SET ROLE authenticated;

DO $test$
DECLARE
    v_user_one_draft uuid;
    v_user_two_draft uuid;
    v_published_event uuid;
    v_image_path text;
    v_count integer;
BEGIN
    -- A draft may be saved before all mandatory publication fields are complete.
    v_user_one_draft := public.save_event_draft_secure(
        NULL,
        pg_catalog.jsonb_build_object(
            'title','USD 25.50 event draft',
            'pricing_type','paid',
            'ticket_price','25.50',
            'currency_code','KES',
            'coupon_color','#2563eb',
            'image_path','events/draft_banner.png'
        )
    );

    SELECT count(*)::integer INTO v_count
    FROM public.list_my_event_drafts_secure();
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Church One should see exactly its own draft; got %', v_count;
    END IF;

    -- A second church can save a draft but must not see or alter Church One's draft.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000002',false);
    v_user_two_draft := public.save_event_draft_secure(
        NULL,
        pg_catalog.jsonb_build_object('title','Church Two private draft')
    );

    SELECT count(*)::integer INTO v_count
    FROM public.list_my_event_drafts_secure();
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Church Two should see exactly its own draft; got %', v_count;
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000001',false);
    BEGIN
        PERFORM public.save_event_draft_secure(
            v_user_two_draft,
            pg_catalog.jsonb_build_object('title','Attempted cross-church overwrite')
        );
        RAISE EXCEPTION 'Cross-church draft update was unexpectedly allowed';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN NULL;
    END;

    -- Even platform Super Admin status must not move a church-owned draft
    -- into the current administrator's different church context.
    PERFORM pg_catalog.set_config('app.test_super_admin','true',false);
    SELECT count(*)::integer INTO v_count
    FROM public.list_my_event_drafts_secure();
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Super Admin listing must remain scoped to the active church context; got %', v_count;
    END IF;
    BEGIN
        PERFORM public.save_event_draft_secure(
            v_user_two_draft,
            pg_catalog.jsonb_build_object('title','Super Admin cross-church overwrite')
        );
        RAISE EXCEPTION 'Super Admin cross-church draft update was unexpectedly allowed';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN NULL;
    END;
    PERFORM pg_catalog.set_config('app.test_super_admin','false',false);

    -- Publishing an incomplete draft must fail and leave the draft intact.
    BEGIN
        PERFORM public.publish_event_draft_secure(v_user_one_draft);
        RAISE EXCEPTION 'Incomplete draft was unexpectedly published';
    EXCEPTION
        WHEN SQLSTATE '22023' THEN NULL;
    END;

    SELECT count(*)::integer INTO v_count
    FROM public.list_my_event_drafts_secure();
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Failed publish must preserve the draft; found %', v_count;
    END IF;

    -- Complete the draft, preserving the selected event currency and decimal price.
    PERFORM public.save_event_draft_secure(
        v_user_one_draft,
        pg_catalog.jsonb_build_object(
            'title','USD / KES Multicurrency Draft',
            'category','Conference',
            'event_date','2027-01-15T15:00:00Z',
            'location','Main Church Hall',
            'description','A published test event after draft review.',
            'coupon_color','#2563eb',
            'pricing_type','paid',
            'ticket_price','25.50',
            'currency_code','KES',
            'image_path','events/draft_banner.png',
            'image_url','https://example.com/draft_banner.png',
            'unexpected_server_flag',true
        )
    );

    IF EXISTS (
        SELECT 1
        FROM public.list_my_event_drafts_secure()
        WHERE payload ? 'unexpected_server_flag'
    ) THEN
        RAISE EXCEPTION 'Unapproved client JSON key was persisted in a draft';
    END IF;

    v_published_event := public.publish_event_draft_secure(v_user_one_draft);
    IF v_published_event IS NULL THEN
        RAISE EXCEPTION 'Publishing a completed draft did not return an event ID';
    END IF;

    SELECT count(*)::integer INTO v_count
    FROM public.list_my_event_drafts_secure();
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'A successfully published draft was not removed from My Drafts';
    END IF;

    -- Delete a separate draft and return only its stored event-bucket path for cleanup.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000002',false);
    v_image_path := public.delete_event_draft_secure(v_user_two_draft);
    IF v_image_path IS DISTINCT FROM NULL THEN
        RAISE EXCEPTION 'Unexpected image path on Church Two draft: %', v_image_path;
    END IF;

    IF EXISTS (SELECT 1 FROM public.list_my_event_drafts_secure()) THEN
        RAISE EXCEPTION 'Deleted draft is still listed';
    END IF;
END;
$test$;

RESET ROLE;

-- Verify the newly published public event as the privileged test owner. The
-- authenticated API role intentionally has no direct SELECT grant on events.
DO $published_audit$
DECLARE
    v_count integer;
BEGIN
    SELECT count(*)::integer INTO v_count
    FROM public.events
    WHERE title = 'USD / KES Multicurrency Draft'
      AND currency_code = 'KES'
      AND ticket_price = 25.50
      AND pricing_type = 'paid';

    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Published event did not preserve its saved currency and ticket amount; matching rows: %', v_count;
    END IF;
END;
$published_audit$;

DO $test$
BEGIN
    IF has_table_privilege('anon','private.event_drafts','SELECT')
       OR has_table_privilege('authenticated','private.event_drafts','SELECT')
       OR has_table_privilege('service_role','private.event_drafts','SELECT') THEN
        RAISE EXCEPTION 'API roles have direct access to the private draft table';
    END IF;

    IF has_function_privilege('anon','public.save_event_draft_secure(uuid,jsonb)','EXECUTE')
       OR has_function_privilege('anon','public.list_my_event_drafts_secure()','EXECUTE')
       OR has_function_privilege('anon','public.delete_event_draft_secure(uuid)','EXECUTE')
       OR has_function_privilege('anon','public.publish_event_draft_secure(uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'Anonymous users can execute event draft RPCs';
    END IF;

    IF NOT has_function_privilege('authenticated','public.save_event_draft_secure(uuid,jsonb)','EXECUTE')
       OR NOT has_function_privilege('authenticated','public.list_my_event_drafts_secure()','EXECUTE')
       OR NOT has_function_privilege('authenticated','public.delete_event_draft_secure(uuid)','EXECUTE')
       OR NOT has_function_privilege('authenticated','public.publish_event_draft_secure(uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'Authenticated draft RPC grants are missing';
    END IF;

    IF (SELECT relrowsecurity FROM pg_class WHERE oid='private.event_drafts'::regclass) IS NOT TRUE
       OR (SELECT relforcerowsecurity FROM pg_class WHERE oid='private.event_drafts'::regclass) IS NOT TRUE THEN
        RAISE EXCEPTION 'Private event draft RLS must be enabled and forced';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_drafts
        WHERE payload ? 'unexpected_server_flag'
    ) THEN
        RAISE EXCEPTION 'Unapproved client JSON keys were stored in a draft';
    END IF;
END;
$test$;

SELECT 'EVENT DRAFT WORKFLOW POSTGRESQL CONTRACT PASSED' AS result;
