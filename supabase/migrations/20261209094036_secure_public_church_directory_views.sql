-- Make the public church directory views honor caller privileges and base-table RLS.
-- The view output remains unchanged; base-table SELECT is limited to its public columns.

ALTER TABLE public.churches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.church_giving_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Authenticated users can view church public identity" ON public.churches;
DROP POLICY IF EXISTS churches_public_directory_anon_read ON public.churches;
DROP POLICY IF EXISTS churches_public_directory_authenticated_read ON public.churches;

CREATE POLICY churches_public_directory_anon_read
ON public.churches
FOR SELECT
TO anon
USING (status = 'approved');

CREATE POLICY churches_public_directory_authenticated_read
ON public.churches
FOR SELECT
TO authenticated
USING (
    status = 'approved'
    OR applicant_user_id = (select auth.uid())
    OR public.is_super_admin()
    OR EXISTS (
        SELECT 1
        FROM public.profiles p
        WHERE p.id = (select auth.uid())
          AND p.church_id = churches.id
    )
);

DROP POLICY IF EXISTS church_giving_settings_published_public_read ON public.church_giving_settings;
CREATE POLICY church_giving_settings_published_public_read
ON public.church_giving_settings
FOR SELECT
TO anon, authenticated
USING (
    is_published IS TRUE
    AND EXISTS (
        SELECT 1
        FROM public.churches c
        WHERE c.id = church_giving_settings.church_id
          AND c.status = 'approved'
    )
);

GRANT SELECT (
    id, name, location, description, created_at, latitude, longitude,
    address, logo_url, live_stream_id, is_live, status
)
ON public.churches TO anon, authenticated;

GRANT SELECT (
    church_id, bank_name, account_name, account_number, branch,
    momo_name, momo_number, airtel_name, airtel_number, is_published
)
ON public.church_giving_settings TO anon, authenticated;

ALTER VIEW public.church_directory
SET (security_invoker = true, security_barrier = true);

ALTER VIEW public.church_giving_directory
SET (security_invoker = true, security_barrier = true);
