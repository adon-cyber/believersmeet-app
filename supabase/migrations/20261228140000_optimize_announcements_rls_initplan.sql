-- Keep the Super Admin broadcast policy semantics while evaluating
-- session identity functions once per statement instead of once per row.

BEGIN;

DO $preflight$
DECLARE
    v_policy record;
BEGIN
    SELECT roles, cmd
      INTO v_policy
      FROM pg_policies
     WHERE schemaname='public'
       AND tablename='announcements'
       AND policyname='announcements_super_admin_broadcast_insert';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Expected Super Admin broadcast insert policy was not found.';
    END IF;

    IF v_policy.cmd IS DISTINCT FROM 'INSERT'
       OR v_policy.roles IS DISTINCT FROM ARRAY['authenticated']::name[] THEN
        RAISE EXCEPTION 'The announcements broadcast policy shape differs from the reviewed Staging policy.';
    END IF;
END;
$preflight$;

ALTER POLICY announcements_super_admin_broadcast_insert
ON public.announcements
WITH CHECK (
    (SELECT public.is_super_admin())
    AND sender_id = (SELECT auth.uid())
    AND church_id IS NULL
    AND target_type = ANY (ARRAY['all'::text, 'admins'::text, 'church'::text])
    AND starts_at IS NOT NULL
    AND expires_at IS NOT NULL
    AND expires_at > starts_at
    AND expires_at > now()
    AND (
        (target_type = ANY (ARRAY['all'::text, 'admins'::text]) AND target_id IS NULL)
        OR
        (target_type = 'church'::text
         AND target_id IS NOT NULL
         AND public.is_approved_public_church(target_id))
    )
);

COMMIT;
