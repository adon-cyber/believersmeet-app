-- Storage RLS evaluates a private helper to authorize private voice files.
-- Authenticated users need schema USAGE to resolve the function referenced by the
-- storage.objects policy. This grants no table privileges and does not expose the
-- private schema through the public PostgREST API.
REVOKE USAGE ON SCHEMA private FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA private TO authenticated;

COMMENT ON FUNCTION private.can_access_chat_voice_direct_message(uuid, uuid, text) IS
'Authorizes a direct-message participant to read a voice recording only when the participants remain connected and the department rules allow access.';
