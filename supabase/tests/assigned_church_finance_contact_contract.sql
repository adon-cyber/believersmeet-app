-- Contract checks for assigned and event-specific Finance contact resolution.
-- Run after applying 20261207170000_secure_assigned_church_finance_contact_rpc.sql
-- on a fresh disposable database. This script performs no application-data writes.

DO $test$
DECLARE
    v_definition TEXT;
    v_security_definer BOOLEAN;
    v_policy_text TEXT;
BEGIN
    -- Own-church Finance contact.
    SELECT pg_get_functiondef(p.oid), p.prosecdef
      INTO v_definition, v_security_definer
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'get_assigned_church_finance_contact'
       AND pg_get_function_identity_arguments(p.oid) = '';

    IF v_definition IS NULL OR NOT v_security_definer THEN
        RAISE EXCEPTION 'Own-church Finance contact resolver is missing or not SECURITY DEFINER.';
    END IF;
    IF position('auth.uid()' IN v_definition) = 0
       OR position('church_financial_user_roles' IN v_definition) = 0
       OR position('revoked_at' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Own-church Finance contact resolver is missing identity or active-assignment checks.';
    END IF;

    -- Active financial-role assignments must grant access to the Finance inbox.
    SELECT pg_get_functiondef(p.oid), p.prosecdef
      INTO v_definition, v_security_definer
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'can_access_church_finance_inbox'
       AND pg_get_function_identity_arguments(p.oid) = '';

    IF v_definition IS NULL OR NOT v_security_definer
       OR position('auth.uid()' IN v_definition) = 0
       OR position('church_financial_user_roles' IN v_definition) = 0
       OR position('financial_approver' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Finance inbox access must derive from the authenticated user active financial-role assignments.';
    END IF;

    IF has_function_privilege('anon', 'public.can_access_church_finance_inbox()', 'EXECUTE') THEN
        RAISE EXCEPTION 'Anonymous users must not execute Finance inbox access.';
    END IF;
    IF NOT has_function_privilege('authenticated', 'public.can_access_church_finance_inbox()', 'EXECUTE') THEN
        RAISE EXCEPTION 'Authenticated users must be able to check their Finance inbox access.';
    END IF;

    SELECT pg_get_functiondef(p.oid), p.prosecdef
      INTO v_definition, v_security_definer
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'can_access_finance_message'
       AND pg_get_function_identity_arguments(p.oid) =
           'p_sender_id uuid, p_receiver_id uuid, p_legacy_recipient_id uuid';

    IF v_definition IS NULL OR NOT v_security_definer
       OR position('church_financial_user_roles' IN v_definition) = 0
       OR position('sender.church_id = receiver.church_id' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Same-church Finance messages must honor active financial-role assignments.';
    END IF;

    -- Event Finance contact: visible paid event, assigned recipient-church officer.
    SELECT pg_get_functiondef(p.oid), p.prosecdef
      INTO v_definition, v_security_definer
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'get_event_finance_contact'
       AND pg_get_function_identity_arguments(p.oid) = 'p_event_id uuid';

    IF v_definition IS NULL OR NOT v_security_definer
       OR position('can_access_event_finance_message' IN v_definition) = 0
       OR position('pricing_type' IN v_definition) = 0
       OR position('church_financial_user_roles' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Event Finance contact resolver is missing paid-event or assigned-officer checks.';
    END IF;

    -- Narrow cross-church Finance message authorization.
    SELECT pg_get_functiondef(p.oid), p.prosecdef
      INTO v_definition, v_security_definer
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'can_access_event_finance_message'
       AND pg_get_function_identity_arguments(p.oid) =
           'p_sender_id uuid, p_receiver_id uuid, p_legacy_recipient_id uuid';

    IF v_definition IS NULL OR NOT v_security_definer
       OR position('auth.uid()' IN v_definition) = 0
       OR position('church_financial_user_roles' IN v_definition) = 0
       OR position('event_ticket_orders' IN v_definition) = 0
       OR position('invited_church_ids' IN v_definition) = 0
       OR position('event_invitations' IN v_definition) = 0
       OR position('department' IN v_definition) <> 0 THEN
        RAISE EXCEPTION 'Event Finance permission must be identity-scoped, assignment-scoped and event/ticket-scoped; department must be enforced by RLS policies.';
    END IF;

    IF has_function_privilege('anon', 'public.can_access_event_finance_message(uuid,uuid,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Anonymous users must not execute event Finance message authorization.';
    END IF;
    IF NOT has_function_privilege('authenticated', 'public.can_access_event_finance_message(uuid,uuid,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Authenticated users must execute event Finance message authorization through RLS.';
    END IF;

    -- Ensure the general direct-message policy has not been broadened by this migration.
    SELECT COALESCE(with_check, '') INTO v_policy_text
      FROM pg_policies
     WHERE schemaname = 'public'
       AND tablename = 'messages'
       AND policyname = 'direct_messages_insert_participants'
       AND cmd = 'INSERT';

    IF v_policy_text IS NULL
       OR position('department = ''general''' IN v_policy_text) = 0
       OR position('can_access_direct_message' IN v_policy_text) = 0
       OR position('department = ''finance''' IN v_policy_text) = 0
       OR position('can_access_event_finance_message' IN v_policy_text) = 0 THEN
        RAISE EXCEPTION 'Message INSERT policy must preserve same-church general chat and isolate event Finance exception.';
    END IF;

    -- Chat contact lookup may expose a different-church contact only through
    -- the event Finance authorization helper (including personal event invitations).
    SELECT pg_get_functiondef(p.oid)
      INTO v_definition
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'get_chat_contact'
       AND pg_get_function_identity_arguments(p.oid) = 'p_user_id uuid';

    IF v_definition IS NULL
       OR position('get_chat_directory' IN v_definition) = 0
       OR position('can_access_event_finance_message' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Chat contact lookup must keep the normal directory and use the narrow event Finance exception.';
    END IF;

    -- Finance inbox must include event-support threads without dropping same-church threads.
    SELECT pg_get_functiondef(p.oid)
      INTO v_definition
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'get_finance_inquiries'
       AND pg_get_function_identity_arguments(p.oid) = '';

    IF v_definition IS NULL
       OR position('can_access_event_finance_message' IN v_definition) = 0
       OR position('is_event_support' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Finance inbox must include authorised event-support conversations.';
    END IF;
END;
$test$;
