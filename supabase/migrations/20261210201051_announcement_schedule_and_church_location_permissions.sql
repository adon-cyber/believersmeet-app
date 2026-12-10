BEGIN;

-- The location API uses the server-only service_role client after verifying
-- the caller's active Church Admin / Platform Super Admin identity.
-- Grant only the two additional public text-location columns it now reads/writes.
GRANT SELECT (location, address)
ON TABLE public.churches TO service_role;

GRANT UPDATE (location, address)
ON TABLE public.churches TO service_role;

-- Announcement scheduling. Existing announcements retain their original
-- creation time and remain unexpired; all newly created announcements are
-- required by RLS and UI validation to provide a future expiry.
ALTER TABLE public.announcements
    ADD COLUMN IF NOT EXISTS starts_at timestamptz;

ALTER TABLE public.announcements
    ADD COLUMN IF NOT EXISTS expires_at timestamptz;

UPDATE public.announcements
SET starts_at = created_at
WHERE starts_at IS NULL;

ALTER TABLE public.announcements
    ALTER COLUMN starts_at SET DEFAULT now();

ALTER TABLE public.announcements
    ALTER COLUMN starts_at SET NOT NULL;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conrelid = 'public.announcements'::regclass
          AND conname = 'announcements_valid_schedule_chk'
    ) THEN
        ALTER TABLE public.announcements
            ADD CONSTRAINT announcements_valid_schedule_chk
            CHECK (expires_at IS NULL OR expires_at > starts_at);
    END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS announcements_platform_schedule_idx
    ON public.announcements (target_type, target_id, starts_at, expires_at)
    WHERE church_id IS NULL;

CREATE INDEX IF NOT EXISTS announcements_church_schedule_idx
    ON public.announcements (church_id, starts_at, expires_at)
    WHERE church_id IS NOT NULL;

-- Recipients see only announcements inside their valid date range.
-- Authorized Church Admins can still view expired/scheduled church bulletins
-- to review or delete them; Platform Super Admins can inspect all broadcasts.
DROP POLICY IF EXISTS announcements_scoped_select
    ON public.announcements;

CREATE POLICY announcements_scoped_select
ON public.announcements
FOR SELECT
TO authenticated
USING (
    (
        church_id IS NOT NULL
        AND (
            public.can_manage_church_content(church_id)
            OR (
                church_id = public.current_user_church_id()
                AND starts_at <= now()
                AND (expires_at IS NULL OR expires_at > now())
            )
        )
    )
    OR (
        church_id IS NULL
        AND public.is_super_admin()
    )
    OR (
        church_id IS NULL
        AND target_type = 'all'
        AND starts_at <= now()
        AND (expires_at IS NULL OR expires_at > now())
        AND EXISTS (
            SELECT 1
            FROM public.profiles AS p
            WHERE p.id = (SELECT auth.uid())
              AND p.status = 'active'
              AND p.is_blocked IS FALSE
        )
    )
    OR (
        church_id IS NULL
        AND target_type = 'admins'
        AND starts_at <= now()
        AND (expires_at IS NULL OR expires_at > now())
        AND EXISTS (
            SELECT 1
            FROM public.profiles AS p
            WHERE p.id = (SELECT auth.uid())
              AND p.status = 'active'
              AND p.is_blocked IS FALSE
              AND p.role IN ('admin', 'church_admin', 'super_admin', 'super-admin')
        )
    )
    OR (
        church_id IS NULL
        AND target_type = 'church'
        AND target_id = public.current_user_church_id()
        AND starts_at <= now()
        AND (expires_at IS NULL OR expires_at > now())
        AND EXISTS (
            SELECT 1
            FROM public.profiles AS p
            WHERE p.id = (SELECT auth.uid())
              AND p.status = 'active'
              AND p.is_blocked IS FALSE
        )
    )
);

-- All new church bulletins must include a valid start and expiry range.
DROP POLICY IF EXISTS announcements_church_bulletin_insert
    ON public.announcements;

CREATE POLICY announcements_church_bulletin_insert
ON public.announcements
FOR INSERT
TO authenticated
WITH CHECK (
    church_id IS NOT NULL
    AND public.can_manage_church_content(church_id)
    AND target_type = 'all'
    AND target_id IS NULL
    AND sender_id IS NULL
    AND starts_at IS NOT NULL
    AND expires_at IS NOT NULL
    AND expires_at > starts_at
    AND expires_at > now()
);

-- Official platform broadcasts also require an expiry window.
DROP POLICY IF EXISTS announcements_super_admin_broadcast_insert
    ON public.announcements;

CREATE POLICY announcements_super_admin_broadcast_insert
ON public.announcements
FOR INSERT
TO authenticated
WITH CHECK (
    public.is_super_admin()
    AND sender_id = auth.uid()
    AND church_id IS NULL
    AND target_type IN ('all', 'admins', 'church')
    AND starts_at IS NOT NULL
    AND expires_at IS NOT NULL
    AND expires_at > starts_at
    AND expires_at > now()
    AND (
        (
            target_type IN ('all', 'admins')
            AND target_id IS NULL
        )
        OR (
            target_type = 'church'
            AND target_id IS NOT NULL
            AND public.is_approved_public_church(target_id)
        )
    )
);

-- Preserve least-privilege insert columns and add only the schedule fields.
GRANT INSERT (title, content, pinned, church_id, starts_at, expires_at)
ON TABLE public.announcements TO authenticated;

GRANT INSERT (title, content, sender_id, target_type, target_id, created_at, starts_at, expires_at)
ON TABLE public.announcements TO authenticated;

COMMIT;