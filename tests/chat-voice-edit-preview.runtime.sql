-- Runtime contract for author-only text edits with private immutable audit history.
\set ON_ERROR_STOP on

BEGIN;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);

DO $author_direct_edit$
DECLARE
    v_result jsonb;
    v_updated public.messages%ROWTYPE;
BEGIN
    v_result := public.edit_chat_message(
        'd1111111-1111-4111-8111-111111111111',
        'This message was corrected long after the original delivery.'
    );

    IF v_result->>'content' <> 'This message was corrected long after the original delivery.'
       OR (v_result->>'edit_count')::integer <> 1
       OR (v_result->>'edited_at')::timestamptz IS NULL THEN
        RAISE EXCEPTION 'FAIL: author could not edit their old direct text message.';
    END IF;

    SELECT * INTO v_updated FROM public.messages
     WHERE id='d1111111-1111-4111-8111-111111111111';

    IF v_updated.created_at > pg_catalog.clock_timestamp() - INTERVAL '10 minutes'
       OR v_updated.edit_count <> 1
       OR v_updated.edited_at IS NULL THEN
        RAISE EXCEPTION 'FAIL: edit did not work for a message older than ten minutes or metadata was not stored.';
    END IF;

    v_result := public.edit_chat_message(
        'd1111111-1111-4111-8111-111111111111',
        'Second correction to the same old message.'
    );

    IF (v_result->>'edit_count')::integer <> 2 THEN
        RAISE EXCEPTION 'FAIL: subsequent edit did not increment edit_count.';
    END IF;

    IF (SELECT pg_catalog.count(*) FROM private.chat_message_edit_audit
        WHERE message_id='d1111111-1111-4111-8111-111111111111') <> 2 THEN
        RAISE EXCEPTION 'FAIL: each text edit was not preserved in private audit history.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.chat_message_edit_audit
        WHERE message_id='d1111111-1111-4111-8111-111111111111'
          AND edit_number=1
          AND previous_content='An old direct message created more than ten minutes ago.'
          AND new_content='This message was corrected long after the original delivery.'
    ) THEN
        RAISE EXCEPTION 'FAIL: audit history did not preserve the original and replacement text.';
    END IF;
END;
$author_direct_edit$;

DO $author_group_edit$
DECLARE
    v_result jsonb;
BEGIN
    v_result := public.edit_chat_message(
        'e1111111-1111-4111-8111-111111111111',
        'The appointed group leader corrected this group message.'
    );

    IF v_result->>'content' <> 'The appointed group leader corrected this group message.'
       OR (v_result->>'edit_count')::integer <> 1 THEN
        RAISE EXCEPTION 'FAIL: group author could not edit their own text message.';
    END IF;
END;
$author_group_edit$;

DO $media_immutable$
BEGIN
    BEGIN
        PERFORM public.edit_chat_message(
            'd2222222-2222-4222-8222-222222222222',
            'Attempt to replace a voice message with text.'
        );
        RAISE EXCEPTION 'FAIL: voice message was editable.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;

    BEGIN
        PERFORM public.edit_chat_message(
            'd3333333-3333-4333-8333-333333333333',
            'Attempt to replace a file attachment with text.'
        );
        RAISE EXCEPTION 'FAIL: file attachment message was editable.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;

    BEGIN
        PERFORM public.edit_chat_message(
            'd1111111-1111-4111-8111-111111111111',
            'BMVOICE1:{"version":1,"path":"not-a-voice-file"}'
        );
        RAISE EXCEPTION 'FAIL: new voice marker was accepted as editable text.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;
END;
$media_immutable$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);

DO $non_author_denied$
BEGIN
    BEGIN
        PERFORM public.edit_chat_message(
            'd1111111-1111-4111-8111-111111111111',
            'A recipient must not rewrite the sender text.'
        );
        RAISE EXCEPTION 'FAIL: a recipient edited a message authored by someone else.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$non_author_denied$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',true);

DO $unrelated_member_denied$
BEGIN
    BEGIN
        PERFORM public.edit_chat_message(
            'd1111111-1111-4111-8111-111111111111',
            'Another member must not edit this message.'
        );
        RAISE EXCEPTION 'FAIL: an unrelated member edited another user's direct message.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$unrelated_member_denied$;

RESET ROLE;

DO $private_acl$
BEGIN
    IF pg_catalog.has_table_privilege('authenticated','private.chat_message_edit_audit','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.chat_message_edit_audit','INSERT')
       OR pg_catalog.has_table_privilege('anon','private.chat_message_edit_audit','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.chat_message_edit_audit','SELECT') THEN
        RAISE EXCEPTION 'FAIL: private chat edit audit table exposes direct API-role access.';
    END IF;

    IF pg_catalog.has_table_privilege('authenticated','public.messages','UPDATE') THEN
        RAISE EXCEPTION 'FAIL: message edit implementation widened direct client UPDATE privileges.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.chat_message_edit_audit
        WHERE message_id='e1111111-1111-4111-8111-111111111111'
          AND previous_content='A group message from several weeks ago.'
          AND new_content='The appointed group leader corrected this group message.'
    ) THEN
        RAISE EXCEPTION 'FAIL: group message edit was not preserved in the private audit history.';
    END IF;
END;
$private_acl$;

SELECT 'CHAT VOICE PREVIEW AND UNLIMITED-AGE MESSAGE EDIT RUNTIME TESTS PASSED' AS result;
ROLLBACK;
