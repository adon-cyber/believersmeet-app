BEGIN;

-- The profile link is an internal account identifier used to authorize
-- Church Admin board management. Public visitors need only the display fields.
REVOKE SELECT (profile_id)
    ON TABLE public.church_leaders
    FROM anon;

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

COMMENT ON COLUMN public.church_leaders.profile_id IS
    'Internal link to an appointed Pastor or Deacon account; intentionally not selectable by the anonymous public role.';

COMMIT;
