BEGIN;

-- Remove anonymous table-wide SELECT so the internal account link cannot be
-- returned by SELECT * or by an explicit public API request.
REVOKE SELECT ON TABLE public.church_leaders FROM anon;

-- Regrant only fields required to render the public church leadership cards.
GRANT SELECT (
    id,
    church_id,
    name,
    role,
    bio,
    image_url,
    created_at
)
ON TABLE public.church_leaders
TO anon;

-- Keep the profile_id column available to authenticated Church Admin functions
-- and exclude it from all anonymous column grants.
REVOKE SELECT (profile_id) ON TABLE public.church_leaders FROM anon;

COMMENT ON COLUMN public.church_leaders.profile_id IS
    'Internal link to an appointed Pastor or Deacon account; not available to anonymous public queries.';

COMMIT;
