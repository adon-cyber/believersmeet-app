-- Disable the Singles Corner module in Staging without deleting existing member data.
-- Historical migrations remain in place; this forward migration closes feature access.
BEGIN;

-- Keep all existing discovery preferences, profiles, consent history, reports and photos.
-- Any existing opt-in must not become active if the feature is restored later.
UPDATE private.singles_discovery_settings
SET discovery_enabled = false,
    updated_at = clock_timestamp()
WHERE discovery_enabled IS DISTINCT FROM false;

DO $disable_singles$
DECLARE
    item record;
BEGIN
    -- Remove Data API table privileges for the feature's public and private records.
    FOR item IN
        SELECT schemaname, tablename
        FROM pg_tables
        WHERE schemaname IN ('public', 'private')
          AND left(tablename, 8) = 'singles_'
    LOOP
        EXECUTE format(
            'REVOKE ALL PRIVILEGES ON TABLE %I.%I FROM PUBLIC, anon, authenticated',
            item.schemaname,
            item.tablename
        );
    END LOOP;

    -- Disable every callable Singles Corner RPC/helper without dropping functions
    -- used by retained triggers or keeping the historical migration chain intact.
    FOR item IN
        SELECT n.nspname AS schema_name,
               p.proname AS function_name,
               pg_get_function_identity_arguments(p.oid) AS identity_args
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname IN ('public', 'private')
          AND p.prokind = 'f'
          AND p.proname ILIKE '%singles%'
    LOOP
        EXECUTE format(
            'REVOKE EXECUTE ON FUNCTION %I.%I(%s) FROM PUBLIC, anon, authenticated',
            item.schema_name,
            item.function_name,
            item.identity_args
        );
    END LOOP;

    -- Remove only the Singles photo-storage policies. The private bucket and
    -- its stored objects remain intact for retention and later owner review.
    FOR item IN
        SELECT policyname
        FROM pg_policies
        WHERE schemaname = 'storage'
          AND tablename = 'objects'
          AND policyname LIKE 'singles_photos%'
    LOOP
        EXECUTE format('DROP POLICY %I ON storage.objects', item.policyname);
    END LOOP;
END;
$disable_singles$;

COMMIT;
