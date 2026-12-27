-- Super Admin-only platform announcement workflow and private audit history.
CREATE TABLE IF NOT EXISTS private.platform_announcement_audit_log (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    announcement_id uuid NOT NULL,
    actor_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    action text NOT NULL CHECK (action IN ('created','updated','expired','deleted')),
    reason text,
    before_data jsonb,
    after_data jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
ALTER TABLE private.platform_announcement_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.platform_announcement_audit_log FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.super_admin_create_platform_announcement(p_title text, p_content text, p_target_type text, p_target_id uuid, p_starts_at timestamp with time zone, p_expires_at timestamp with time zone, p_pinned boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_title text := NULLIF(pg_catalog.btrim(COALESCE(p_title,'')),'');
    v_content text := NULLIF(pg_catalog.btrim(COALESCE(p_content,'')),'');
    v_id uuid;
    v_after jsonb;
BEGIN
    IF v_actor IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Super Admin access is required.' USING ERRCODE='42501';
    END IF;
    IF v_title IS NULL OR pg_catalog.length(v_title)<2 OR pg_catalog.length(v_title)>160 THEN
        RAISE EXCEPTION 'Announcement title must contain 2 to 160 characters.' USING ERRCODE='22023';
    END IF;
    IF v_content IS NULL OR pg_catalog.length(v_content)>10000 THEN
        RAISE EXCEPTION 'Announcement content must contain 1 to 10,000 characters.' USING ERRCODE='22023';
    END IF;
    IF p_target_type NOT IN ('all','admins','church') THEN
        RAISE EXCEPTION 'Choose all members, administrators or one church.' USING ERRCODE='22023';
    END IF;
    IF p_target_type='church' THEN
        IF p_target_id IS NULL OR NOT EXISTS (
            SELECT 1 FROM public.churches c WHERE c.id=p_target_id AND c.status='approved'
        ) THEN
            RAISE EXCEPTION 'Choose an approved church for this announcement.' USING ERRCODE='22023';
        END IF;
    ELSIF p_target_id IS NOT NULL THEN
        RAISE EXCEPTION 'A target church must be blank for platform-wide or admin-only announcements.' USING ERRCODE='22023';
    END IF;
    IF p_starts_at IS NULL OR p_expires_at IS NULL OR p_expires_at<=p_starts_at
       OR p_expires_at<=pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Choose a valid start and future expiry date; expiry must be later than start.' USING ERRCODE='22023';
    END IF;

    INSERT INTO public.announcements(
        title,content,church_id,sender_id,target_type,target_id,created_at,
        starts_at,expires_at,pinned,is_pinned
    )
    VALUES(
        v_title,v_content,NULL,v_actor,p_target_type,p_target_id,
        pg_catalog.clock_timestamp(),p_starts_at,p_expires_at,
        COALESCE(p_pinned,false),COALESCE(p_pinned,false)
    )
    RETURNING id INTO v_id;

    v_after := pg_catalog.jsonb_build_object(
        'title',v_title,'content',v_content,'target_type',p_target_type,
        'target_id',p_target_id,'starts_at',p_starts_at,'expires_at',p_expires_at,
        'pinned',COALESCE(p_pinned,false)
    );
    INSERT INTO private.platform_announcement_audit_log(
        announcement_id,actor_user_id,action,reason,before_data,after_data
    )
    VALUES(v_id,v_actor,'created','Created platform announcement',NULL,v_after);

    RETURN v_id;
END;
$function$;

ALTER FUNCTION public.super_admin_create_platform_announcement(text,text,text,uuid,timestamp with time zone,timestamp with time zone,boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_create_platform_announcement(text,text,text,uuid,timestamp with time zone,timestamp with time zone,boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_create_platform_announcement(text,text,text,uuid,timestamp with time zone,timestamp with time zone,boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.super_admin_delete_platform_announcement(p_announcement_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_current public.announcements%ROWTYPE;
BEGIN
    IF v_actor IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Super Admin access is required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,'')))<10
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,'')))>500 THEN
        RAISE EXCEPTION 'Provide an audit reason between 10 and 500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT a.* INTO v_current
    FROM public.announcements a
    WHERE a.id=p_announcement_id AND a.church_id IS NULL
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Platform announcement not found.' USING ERRCODE='P0002';
    END IF;

    INSERT INTO private.platform_announcement_audit_log(
        announcement_id,actor_user_id,action,reason,before_data,after_data
    )
    VALUES(
        p_announcement_id,v_actor,'deleted',pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object(
            'title',v_current.title,'content',v_current.content,'target_type',v_current.target_type,
            'target_id',v_current.target_id,'starts_at',v_current.starts_at,'expires_at',v_current.expires_at
        ),NULL
    );

    DELETE FROM public.announcements WHERE id=p_announcement_id AND church_id IS NULL;
END;
$function$;

ALTER FUNCTION public.super_admin_delete_platform_announcement(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_delete_platform_announcement(uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_delete_platform_announcement(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.super_admin_expire_platform_announcement(p_announcement_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_current public.announcements%ROWTYPE;
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_expiry timestamptz;
    v_start timestamptz;
BEGIN
    IF v_actor IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Super Admin access is required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,'')))<10
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,'')))>500 THEN
        RAISE EXCEPTION 'Provide an audit reason between 10 and 500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT a.* INTO v_current
    FROM public.announcements a
    WHERE a.id=p_announcement_id AND a.church_id IS NULL
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Platform announcement not found.' USING ERRCODE='P0002';
    END IF;

    v_expiry := v_now - INTERVAL '1 second';
    v_start := LEAST(COALESCE(v_current.starts_at,v_expiry-INTERVAL '1 second'),v_expiry-INTERVAL '1 second');

    UPDATE public.announcements
       SET starts_at=v_start,expires_at=v_expiry,pinned=false,is_pinned=false
     WHERE id=p_announcement_id AND church_id IS NULL;

    INSERT INTO private.platform_announcement_audit_log(
        announcement_id,actor_user_id,action,reason,before_data,after_data
    )
    VALUES(
        p_announcement_id,v_actor,'expired',pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('title',v_current.title,'starts_at',v_current.starts_at,
            'expires_at',v_current.expires_at,'target_type',v_current.target_type,'target_id',v_current.target_id),
        pg_catalog.jsonb_build_object('title',v_current.title,'starts_at',v_start,
            'expires_at',v_expiry,'target_type',v_current.target_type,'target_id',v_current.target_id)
    );
END;
$function$;

ALTER FUNCTION public.super_admin_expire_platform_announcement(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_expire_platform_announcement(uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_expire_platform_announcement(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.super_admin_list_platform_announcement_audit(p_limit integer DEFAULT 100)
 RETURNS TABLE(audit_id bigint, announcement_id uuid, announcement_title text, action text, reason text, actor_name text, created_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Super Admin access is required.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT al.id,al.announcement_id,
           COALESCE(al.after_data->>'title',al.before_data->>'title','Deleted announcement'),
           al.action,al.reason,
           COALESCE(NULLIF(p.full_name,''),'Super Admin'),
           al.created_at
    FROM private.platform_announcement_audit_log al
    LEFT JOIN public.profiles p ON p.id=al.actor_user_id
    ORDER BY al.created_at DESC
    LIMIT LEAST(GREATEST(COALESCE(p_limit,100),1),250);
END;
$function$;

ALTER FUNCTION public.super_admin_list_platform_announcement_audit(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_list_platform_announcement_audit(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_list_platform_announcement_audit(integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.super_admin_list_platform_announcements(p_limit integer DEFAULT 100)
 RETURNS TABLE(announcement_id uuid, title text, content text, target_type text, target_id uuid, target_church_name text, starts_at timestamp with time zone, expires_at timestamp with time zone, pinned boolean, created_at timestamp with time zone, sender_id uuid)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Super Admin access is required.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT a.id,a.title,a.content,a.target_type,a.target_id,c.name,
           a.starts_at,a.expires_at,COALESCE(a.pinned,false) OR COALESCE(a.is_pinned,false),
           a.created_at,a.sender_id
    FROM public.announcements a
    LEFT JOIN public.churches c ON c.id=a.target_id
    WHERE a.church_id IS NULL
    ORDER BY a.created_at DESC
    LIMIT LEAST(GREATEST(COALESCE(p_limit,100),1),250);
END;
$function$;

ALTER FUNCTION public.super_admin_list_platform_announcements(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_list_platform_announcements(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_list_platform_announcements(integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.super_admin_list_role_audit_log(p_limit integer DEFAULT 100)
 RETURNS TABLE(audit_id bigint, actor_id uuid, actor_name text, target_profile_id uuid, target_name text, church_id uuid, church_name text, old_role text, new_role text, action text, changed_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Super Admin access is required.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT al.id,al.actor_id,
           COALESCE(NULLIF(actor.full_name,''),'Platform Admin'),
           al.target_profile_id,
           COALESCE(NULLIF(target.full_name,''),'Unknown account'),
           al.church_id,c.name,al.old_role,al.new_role,al.action,al.changed_at
    FROM public.role_audit_log al
    LEFT JOIN public.profiles actor ON actor.id=al.actor_id
    LEFT JOIN public.profiles target ON target.id=al.target_profile_id
    LEFT JOIN public.churches c ON c.id=al.church_id
    ORDER BY al.changed_at DESC
    LIMIT LEAST(GREATEST(COALESCE(p_limit,100),1),250);
END;
$function$;

ALTER FUNCTION public.super_admin_list_role_audit_log(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_list_role_audit_log(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_list_role_audit_log(integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.super_admin_update_platform_announcement(p_announcement_id uuid, p_title text, p_content text, p_target_type text, p_target_id uuid, p_starts_at timestamp with time zone, p_expires_at timestamp with time zone, p_pinned boolean, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_current public.announcements%ROWTYPE;
    v_title text := NULLIF(pg_catalog.btrim(COALESCE(p_title,'')),'');
    v_content text := NULLIF(pg_catalog.btrim(COALESCE(p_content,'')),'');
    v_reason text := pg_catalog.btrim(COALESCE(p_reason,''));
    v_after jsonb;
BEGIN
    IF v_actor IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Super Admin access is required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(v_reason)<10 OR pg_catalog.length(v_reason)>500 THEN
        RAISE EXCEPTION 'Provide an audit reason between 10 and 500 characters.' USING ERRCODE='22023';
    END IF;
    IF p_announcement_id IS NULL THEN
        RAISE EXCEPTION 'Announcement ID is required.' USING ERRCODE='22023';
    END IF;
    SELECT a.* INTO v_current
    FROM public.announcements a
    WHERE a.id=p_announcement_id AND a.church_id IS NULL
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Platform announcement not found.' USING ERRCODE='P0002';
    END IF;
    IF v_title IS NULL OR pg_catalog.length(v_title)<2 OR pg_catalog.length(v_title)>160 THEN
        RAISE EXCEPTION 'Announcement title must contain 2 to 160 characters.' USING ERRCODE='22023';
    END IF;
    IF v_content IS NULL OR pg_catalog.length(v_content)>10000 THEN
        RAISE EXCEPTION 'Announcement content must contain 1 to 10,000 characters.' USING ERRCODE='22023';
    END IF;
    IF p_target_type NOT IN ('all','admins','church') THEN
        RAISE EXCEPTION 'Choose all members, administrators or one church.' USING ERRCODE='22023';
    END IF;
    IF p_target_type='church' THEN
        IF p_target_id IS NULL OR NOT EXISTS (
            SELECT 1 FROM public.churches c WHERE c.id=p_target_id AND c.status='approved'
        ) THEN
            RAISE EXCEPTION 'Choose an approved church for this announcement.' USING ERRCODE='22023';
        END IF;
    ELSIF p_target_id IS NOT NULL THEN
        RAISE EXCEPTION 'A target church must be blank for platform-wide or admin-only announcements.' USING ERRCODE='22023';
    END IF;
    IF p_starts_at IS NULL OR p_expires_at IS NULL OR p_expires_at<=p_starts_at
       OR p_expires_at<=pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Choose a valid start and future expiry date; expiry must be later than start.' USING ERRCODE='22023';
    END IF;

    UPDATE public.announcements
       SET title=v_title,content=v_content,target_type=p_target_type,target_id=p_target_id,
           starts_at=p_starts_at,expires_at=p_expires_at,
           pinned=COALESCE(p_pinned,false),is_pinned=COALESCE(p_pinned,false)
     WHERE id=p_announcement_id AND church_id IS NULL;

    v_after := pg_catalog.jsonb_build_object(
        'title',v_title,'content',v_content,'target_type',p_target_type,
        'target_id',p_target_id,'starts_at',p_starts_at,'expires_at',p_expires_at,
        'pinned',COALESCE(p_pinned,false)
    );
    INSERT INTO private.platform_announcement_audit_log(
        announcement_id,actor_user_id,action,reason,before_data,after_data
    )
    VALUES(
        p_announcement_id,v_actor,'updated',v_reason,
        pg_catalog.jsonb_build_object(
            'title',v_current.title,'content',v_current.content,
            'target_type',v_current.target_type,'target_id',v_current.target_id,
            'starts_at',v_current.starts_at,'expires_at',v_current.expires_at,
            'pinned',COALESCE(v_current.pinned,false) OR COALESCE(v_current.is_pinned,false)
        ),
        v_after
    );
END;
$function$;

ALTER FUNCTION public.super_admin_update_platform_announcement(uuid,text,text,text,uuid,timestamp with time zone,timestamp with time zone,boolean,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_update_platform_announcement(uuid,text,text,text,uuid,timestamp with time zone,timestamp with time zone,boolean,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_update_platform_announcement(uuid,text,text,text,uuid,timestamp with time zone,timestamp with time zone,boolean,text) TO authenticated;

