-- BelieversMeet Staging security hardening.
-- New public objects must not inherit API-role permissions from supabase_admin.
-- Existing object grants are not changed by ALTER DEFAULT PRIVILEGES.
-- Follow-up migrations must explicitly grant the minimum required access.

BEGIN;

-- PostgreSQL's built-in default grants EXECUTE on new functions to PUBLIC.
-- Revoke that global default for functions created by supabase_admin.
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin
    REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- New public tables start with no API-role access. RLS and explicit grants
-- must be designed in the same feature migration before the object is exposed.
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public
    REVOKE ALL ON TABLES FROM anon, authenticated, service_role;

-- New sequences must not be readable or advanceable by API roles by default.
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public
    REVOKE ALL ON SEQUENCES FROM anon, authenticated, service_role;

-- New public functions must be explicitly granted to their intended callers.
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public
    REVOKE EXECUTE ON FUNCTIONS FROM anon, authenticated, service_role;

COMMIT;
