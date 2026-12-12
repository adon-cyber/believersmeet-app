-- Fail closed when a caller omits the platform announcement audience.
DO $$
DECLARE
    v_create text;
    v_update text;
BEGIN
    v_create := pg_catalog.pg_get_functiondef(
        'public.super_admin_create_platform_announcement(text,text,text,uuid,timestamptz,timestamptz,boolean)'::regprocedure
    );
    v_create := pg_catalog.replace(
        v_create,
        'IF p_target_type NOT IN (',
        'IF p_target_type IS NULL OR p_target_type NOT IN ('
    );
    EXECUTE v_create;

    v_update := pg_catalog.pg_get_functiondef(
        'public.super_admin_update_platform_announcement(uuid,text,text,text,uuid,timestamptz,timestamptz,boolean,text)'::regprocedure
    );
    v_update := pg_catalog.replace(
        v_update,
        'IF p_target_type NOT IN (',
        'IF p_target_type IS NULL OR p_target_type NOT IN ('
    );
    EXECUTE v_update;
END;
$$;
