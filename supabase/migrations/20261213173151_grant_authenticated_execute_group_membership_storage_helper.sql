-- This helper is called directly by the private chat-identity Storage SELECT policy.
-- The function checks auth.uid(), group ownership/administration and active status;
-- it returns only a boolean and does not return private group or member data.
REVOKE ALL ON FUNCTION private.can_manage_group_membership(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_manage_group_membership(uuid) TO authenticated;
