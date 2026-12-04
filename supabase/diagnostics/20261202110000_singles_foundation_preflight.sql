-- READ-ONLY preflight for the Singles Foundation migration.
-- Run in BelieversMeet-Staging SQL Editor before any migration execution.

-- 1. Expected objects/bucket/migration state.
SELECT
    to_regclass('public.singles_age_gate') AS singles_age_gate,
    to_regclass('public.singles_consent_documents') AS singles_consent_documents,
    to_regclass('public.singles_profiles') AS singles_profiles,
    to_regclass('public.singles_preferences') AS singles_preferences,
    to_regclass('public.singles_consents') AS singles_consents,
    to_regclass('public.singles_profile_photos') AS singles_profile_photos,
    to_regclass('public.singles_blocks') AS singles_blocks,
    to_regclass('public.singles_reports') AS singles_reports,
    to_regclass('storage.objects') AS storage_objects,
    EXISTS (
        SELECT 1 FROM storage.buckets WHERE id = 'singles-photos'
    ) AS singles_photos_bucket_exists,
    EXISTS (
        SELECT 1 FROM supabase_migrations.schema_migrations
        WHERE version = '20261202110000'
    ) AS migration_version_already_recorded;

-- 2. Verify the exact zero-argument Super Admin helper used by this migration.
-- The overloaded is_super_admin(uuid) is not used by the migration.
SELECT
    p.proname AS function_name,
    pg_catalog.pg_get_function_identity_arguments(p.oid) AS arguments,
    pg_catalog.pg_get_function_result(p.oid) AS return_type,
    p.prosecdef AS security_definer,
    pg_catalog.pg_get_userbyid(p.proowner) AS function_owner,
    has_function_privilege('authenticated', p.oid, 'EXECUTE') AS authenticated_can_execute
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname = 'is_super_admin'
ORDER BY arguments;

-- 3. Detect collisions with all Singles Foundation function names.
SELECT
    p.proname AS function_name,
    pg_catalog.pg_get_function_identity_arguments(p.oid) AS arguments,
    pg_catalog.pg_get_function_result(p.oid) AS return_type,
    p.prosecdef AS security_definer
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
      'record_singles_age_gate',
      'list_my_singles_reports',
      'singles_guard_consent_document_mutation',
      'singles_guard_consent_document_hash',
      'singles_touch_updated_at',
      'singles_has_current_consents',
      'singles_has_current_photo_consent',
      'singles_has_profile_collection_consents',
      'record_singles_consent',
      'singles_guard_profile_write',
      'activate_singles_profile',
      'pause_singles_profile',
      'singles_guard_profile_photo_insert',
      'singles_guard_photo_moderation_audit',
      'singles_guard_report_moderation_audit',
      'can_view_singles_photo',
      'can_upload_singles_photo'
  )
ORDER BY p.proname, arguments;

-- 4. Detect existing Singles tables and RLS settings.
SELECT
    c.relname AS table_name,
    c.relrowsecurity AS rls_enabled,
    c.relforcerowsecurity AS force_rls
FROM pg_catalog.pg_class AS c
JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname LIKE 'singles_%'
  AND c.relkind IN ('r', 'p')
ORDER BY c.relname;

-- 5. Detect existing policy-name collisions.
SELECT
    schemaname,
    tablename,
    policyname,
    roles,
    cmd,
    qual,
    with_check
FROM pg_catalog.pg_policies
WHERE (schemaname = 'public' AND tablename LIKE 'singles_%')
   OR (schemaname = 'storage' AND tablename = 'objects' AND policyname LIKE 'singles_photos_%')
ORDER BY schemaname, tablename, policyname;

-- 6. Inspect any pre-existing Singles photo bucket.
SELECT id, name, public, file_size_limit, allowed_mime_types
FROM storage.buckets
WHERE id = 'singles-photos';

-- 7. Confirm Storage object RLS remains enabled.
SELECT
    c.relrowsecurity AS storage_objects_rls_enabled,
    c.relforcerowsecurity AS storage_objects_force_rls
FROM pg_catalog.pg_class AS c
JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
WHERE n.nspname = 'storage'
  AND c.relname = 'objects';

-- 8. Verify the pgcrypto digest function used for consent-document integrity.
SELECT
    e.extname,
    e.extversion,
    n.nspname AS extension_schema,
    pg_catalog.to_regprocedure('extensions.digest(bytea,text)') AS sha256_digest_function
FROM pg_catalog.pg_extension AS e
JOIN pg_catalog.pg_namespace AS n ON n.oid = e.extnamespace
WHERE e.extname = 'pgcrypto';

-- 9. Verify required public.profiles columns and types used by Singles guards.
SELECT
    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'profiles'
          AND column_name = 'id' AND udt_name = 'uuid'
    ) AS profiles_id_is_uuid,
    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'profiles'
          AND column_name = 'status' AND data_type = 'text'
    ) AS profiles_status_is_text,
    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'profiles'
          AND column_name = 'is_blocked' AND data_type = 'boolean'
    ) AS profiles_is_blocked_is_boolean;


-- 10. Verify new age-gate and safe reporter-RPC objects are absent before migration.
SELECT
    pg_catalog.to_regclass('public.singles_age_gate') AS singles_age_gate_table,
    pg_catalog.to_regprocedure('public.record_singles_age_gate(date)') AS record_singles_age_gate_function,
    pg_catalog.to_regprocedure('public.list_my_singles_reports()') AS list_my_singles_reports_function;
