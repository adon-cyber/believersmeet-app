CREATE OR REPLACE FUNCTION public.super_admin_list_moderation_audit_log(
    p_limit integer DEFAULT 100
)
RETURNS TABLE(
    audit_id uuid,
    action_type text,
    actor_user_id uuid,
    actor_name text,
    target_user_id uuid,
    target_name text,
    violation_id uuid,
    previous_value text,
    new_value text,
    created_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Super Admin access is required.'
            USING ERRCODE='42501';
    END IF;

    RETURN QUERY
    SELECT
        a.id,
        a.action_type,
        a.actor_user_id,
        COALESCE(NULLIF(actor.full_name,''),'Former administrator'),
        a.target_user_id,
        COALESCE(NULLIF(target.full_name,''),'Account unavailable'),
        a.violation_id,
        a.previous_value,
        a.new_value,
        a.created_at
    FROM private.moderation_audit_log a
    LEFT JOIN public.profiles actor ON actor.id=a.actor_user_id
    LEFT JOIN public.profiles target ON target.id=a.target_user_id
    ORDER BY a.created_at DESC
    LIMIT LEAST(GREATEST(COALESCE(p_limit,100),1),250);
END;
$function$;

ALTER FUNCTION public.super_admin_list_moderation_audit_log(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_list_moderation_audit_log(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_list_moderation_audit_log(integer) TO authenticated;

COMMENT ON FUNCTION public.super_admin_list_moderation_audit_log(integer) IS
'Returns protected moderation action history to allowlisted Super Admins. Direct reads from the private moderation audit table remain denied.';
