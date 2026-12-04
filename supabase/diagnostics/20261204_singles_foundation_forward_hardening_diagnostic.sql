-- Read-only diagnostic for the Singles forward-hardening reconciliation.
-- Does not modify schema, data, or migration history.
-- Each required object is reported as PASS, MISSING, or MISMATCH.

WITH expected_constraints(schema_name, table_name, constraint_name, expected_definition) AS (
    VALUES
        ('public', 'singles_consent_documents', 'singles_consent_documents_document_body_check',
         'CHECK (document_body ~ ''[^[:space:]]''::text AND length(btrim(document_body)) >= 1 AND length(btrim(document_body)) <= 100000)'),
        ('public', 'singles_consent_documents', 'singles_consent_documents_document_title_check',
         'CHECK (document_title ~ ''[^[:space:]]''::text AND length(btrim(document_title)) >= 1 AND length(btrim(document_title)) <= 160)'),
        ('public', 'singles_consent_documents', 'singles_consent_documents_document_version_check',
         'CHECK (document_version ~ ''[^[:space:]]''::text AND length(btrim(document_version)) >= 1 AND length(btrim(document_version)) <= 80)'),
        ('public', 'singles_consents', 'singles_consents_document_version_check',
         'CHECK (document_version ~ ''[^[:space:]]''::text AND length(btrim(document_version)) >= 1 AND length(btrim(document_version)) <= 80)'),
        ('public', 'singles_profiles', 'singles_profiles_display_name_check',
         'CHECK (display_name ~ ''[^[:space:]]''::text AND length(btrim(display_name)) >= 2 AND length(btrim(display_name)) <= 60)'),
        ('public', 'singles_reports', 'singles_reports_resolution_note_required',
         'CHECK ((report_status <> ALL (ARRAY[''resolved''::text, ''dismissed''::text])) OR resolution_note IS NOT NULL AND resolution_note ~ ''[^[:space:]]''::text)')
), constraint_results AS (
    SELECT format('%I.%I.%I', e.schema_name, e.table_name, e.constraint_name) AS object_name,
           CASE
               WHEN c.oid IS NULL THEN 'MISSING'
               WHEN pg_catalog.pg_get_constraintdef(c.oid, true) = e.expected_definition
                    AND c.convalidated THEN 'PASS'
               ELSE 'MISMATCH'
           END AS status,
           CASE WHEN c.oid IS NULL THEN NULL
                ELSE pg_catalog.pg_get_constraintdef(c.oid, true) END AS actual_definition,
           e.expected_definition
    FROM expected_constraints AS e
    LEFT JOIN pg_catalog.pg_class AS rel
      ON rel.oid = pg_catalog.to_regclass(format('%I.%I', e.schema_name, e.table_name))
    LEFT JOIN pg_catalog.pg_namespace AS ns ON ns.oid = rel.relnamespace
    LEFT JOIN pg_catalog.pg_constraint AS c
      ON c.conrelid = rel.oid AND c.conname = e.constraint_name
), function_row AS (
    SELECT p.oid, p.prosrc, p.prolang, p.provolatile, p.prosecdef,
           p.proconfig, p.proowner, p.proacl,
           lang.lanname, owner_role.rolname AS owner_name
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS ns ON ns.oid = p.pronamespace
    JOIN pg_catalog.pg_language AS lang ON lang.oid = p.prolang
    JOIN pg_catalog.pg_roles AS owner_role ON owner_role.oid = p.proowner
    WHERE ns.nspname = 'public'
      AND p.proname = 'can_view_singles_photo'
      AND p.proargtypes = '2950'::oidvector
), expected_function_source AS (
    SELECT $body$
    SELECT COALESCE(
        (SELECT auth.uid()) IS NOT NULL
        AND p_photo_id IS NOT NULL
        AND EXISTS (
            SELECT 1
            FROM public.singles_profile_photos AS target_photo
            JOIN public.singles_profiles AS target_singles
              ON target_singles.user_id = target_photo.user_id
            JOIN public.profiles AS target_account
              ON target_account.id = target_singles.user_id
            JOIN public.singles_age_gate AS target_age
              ON target_age.user_id = target_singles.user_id
            WHERE target_photo.photo_id = p_photo_id
              AND target_age.date_of_birth <= (CURRENT_DATE - INTERVAL '18 years')::date
              AND target_account.status = 'active'
              AND COALESCE(target_account.is_blocked, false) = false
              -- Super Admin moderation includes pending, approved and rejected
              -- photos only while existing account, age and consent safeguards
              -- remain satisfied. Ordinary members cannot view other members.
              AND target_photo.moderation_status IN ('pending', 'approved', 'rejected')
              AND public.is_super_admin()
              AND public.singles_has_current_consents(target_singles.user_id)
              AND public.singles_has_current_photo_consent(target_singles.user_id)
        ),
        false
    );
    $body$::text AS expected_source
), function_results AS (
    SELECT 'public.can_view_singles_photo(uuid) definition'::text AS object_name,
           CASE WHEN f.oid IS NULL THEN 'MISSING'
                WHEN pg_catalog.btrim(pg_catalog.regexp_replace(f.prosrc, '[[:space:]]+', ' ', 'g'))
                   = pg_catalog.btrim(pg_catalog.regexp_replace(e.expected_source, '[[:space:]]+', ' ', 'g'))
                 AND f.lanname = 'sql'
                 AND f.provolatile = 's'
                 AND f.prosecdef
                 AND f.proconfig = ARRAY['search_path=""']::text[]
                 AND f.owner_name = 'postgres'
                THEN 'PASS' ELSE 'MISMATCH' END AS status,
           CASE WHEN f.oid IS NULL THEN NULL
                ELSE format('language=%s volatility=%s security_definer=%s search_path=%s owner=%s',
                            f.lanname, f.provolatile, f.prosecdef, f.proconfig, f.owner_name) END AS actual_definition,
           'SQL, STABLE, SECURITY DEFINER, search_path="", owner postgres, exact body in report'::text AS expected_definition
    FROM (SELECT 1) AS singleton
    LEFT JOIN function_row AS f ON true
    CROSS JOIN expected_function_source AS e
    UNION ALL
    SELECT 'public.can_view_singles_photo(uuid) execute privileges',
           CASE WHEN f.oid IS NULL THEN 'MISSING'
                WHEN f.owner_name = 'postgres'
                 AND EXISTS (SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname = 'authenticated'
                             AND pg_catalog.has_function_privilege(r.oid, f.oid, 'EXECUTE'))
                 AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname = 'anon'
                                 AND pg_catalog.has_function_privilege(r.oid, f.oid, 'EXECUTE'))
                 AND NOT EXISTS (
                     SELECT 1 FROM pg_catalog.aclexplode(
                         COALESCE(f.proacl, pg_catalog.acldefault('f', f.proowner))
                     ) AS a WHERE a.grantee = 0
                 )
                 AND (SELECT count(*) FROM pg_catalog.aclexplode(
                          COALESCE(f.proacl, pg_catalog.acldefault('f', f.proowner))
                      )) = 2
                 AND EXISTS (
                     SELECT 1 FROM pg_catalog.aclexplode(
                         COALESCE(f.proacl, pg_catalog.acldefault('f', f.proowner))
                     ) AS a
                     JOIN pg_catalog.pg_roles r ON r.oid = a.grantee
                     WHERE r.rolname = 'authenticated' AND a.privilege_type = 'EXECUTE' AND NOT a.is_grantable
                 )
                 AND EXISTS (
                     SELECT 1 FROM pg_catalog.aclexplode(
                         COALESCE(f.proacl, pg_catalog.acldefault('f', f.proowner))
                     ) AS a
                     JOIN pg_catalog.pg_roles r ON r.oid = a.grantee
                     WHERE r.rolname = 'postgres' AND a.privilege_type = 'EXECUTE' AND NOT a.is_grantable
                 )
                THEN 'PASS' ELSE 'MISMATCH' END,
           CASE WHEN f.oid IS NULL THEN NULL ELSE f.proacl::text END,
           '{postgres=X/postgres,authenticated=X/postgres}; no PUBLIC or anon EXECUTE'::text
    FROM (SELECT 1) AS singleton
    LEFT JOIN function_row AS f ON true
), expected_policies(schema_name, table_name, policy_name, expected_roles, expected_using, expected_using_pg17) AS (
    VALUES
        ('public', 'singles_profile_photos', 'singles_profile_photos_select_visibility_guard', ARRAY['authenticated']::text[],
         '((user_id = ( SELECT auth.uid() AS uid)) OR can_view_singles_photo(photo_id))',
         'user_id = (( SELECT auth.uid() AS uid)) OR can_view_singles_photo(photo_id)'),
        ('storage', 'objects', 'singles_photos_select_visibility_guard', ARRAY['authenticated']::text[],
         $expr$((bucket_id <> 'singles-photos'::text) OR (split_part(name, '/'::text, 1) = (( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1 FROM singles_profile_photos photo WHERE ((photo.object_path = objects.name) AND can_view_singles_photo(photo.photo_id)))))$expr$,
         $expr$bucket_id <> 'singles-photos'::text OR split_part(name, '/'::text, 1) = ((( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1 FROM singles_profile_photos photo WHERE photo.object_path = objects.name AND can_view_singles_photo(photo.photo_id)))$expr$),
        ('storage', 'objects', 'singles_photos_select_anonymous_guard', ARRAY['anon']::text[],
         '(bucket_id <> ''singles-photos''::text)',
         'bucket_id <> ''singles-photos''::text')
), policy_results AS (
    SELECT format('%I.%I policy %I', e.schema_name, e.table_name, e.policy_name) AS object_name,
           CASE WHEN p.oid IS NULL THEN 'MISSING'
                WHEN p.polpermissive IS FALSE
                 AND p.polcmd = 'r'
                 AND p.polqual IS NOT NULL
                 AND pg_catalog.btrim(pg_catalog.regexp_replace(
                         pg_catalog.pg_get_expr(p.polqual, p.polrelid, true),
                         '[[:space:]]+', ' ', 'g'
                     ))
                     IN (pg_catalog.btrim(pg_catalog.regexp_replace(e.expected_using, '[[:space:]]+', ' ', 'g')),
                         pg_catalog.btrim(pg_catalog.regexp_replace(e.expected_using_pg17, '[[:space:]]+', ' ', 'g')))
                 AND p.polwithcheck IS NULL
                 AND ARRAY(
                     SELECT r.rolname::text
                     FROM pg_catalog.unnest(p.polroles) AS role_oid(oid)
                     JOIN pg_catalog.pg_roles AS r ON r.oid = role_oid.oid
                     ORDER BY r.rolname
                 ) = e.expected_roles
                THEN 'PASS' ELSE 'MISMATCH' END AS status,
           CASE WHEN p.oid IS NULL THEN NULL
                ELSE format('permissive=%s roles=%s command=%s using=%s with_check=%s',
                            p.polpermissive, ARRAY(
                                SELECT r.rolname::text
                                FROM pg_catalog.unnest(p.polroles) AS role_oid(oid)
                                JOIN pg_catalog.pg_roles AS r ON r.oid = role_oid.oid
                                ORDER BY r.rolname
                            ), p.polcmd, pg_catalog.pg_get_expr(p.polqual, p.polrelid, true),
                            pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid, true)) END AS actual_definition,
           format('RESTRICTIVE; roles=%s; SELECT; Staging USING=%s; PostgreSQL 17.12 USING=%s; WITH CHECK=NULL',
                  e.expected_roles, e.expected_using, e.expected_using_pg17) AS expected_definition
    FROM expected_policies AS e
    LEFT JOIN pg_catalog.pg_class AS rel
      ON rel.oid = pg_catalog.to_regclass(format('%I.%I', e.schema_name, e.table_name))
    LEFT JOIN pg_catalog.pg_policy AS p
      ON p.polrelid = rel.oid AND p.polname = e.policy_name
), bucket_results AS (
    SELECT 'storage.buckets singles-photos configuration'::text AS object_name,
           CASE WHEN b.id IS NULL THEN 'MISSING'
                WHEN b.name = 'singles-photos'
                 AND b.public IS FALSE
                 AND b.file_size_limit = 5242880
                 AND b.allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]
                THEN 'PASS' ELSE 'MISMATCH' END AS status,
           CASE WHEN b.id IS NULL THEN NULL
                ELSE format('name=%s public=%s file_size_limit=%s allowed_mime_types=%s',
                            b.name, b.public, b.file_size_limit, b.allowed_mime_types) END AS actual_definition,
           'name=singles-photos public=false file_size_limit=5242880 allowed_mime_types={image/jpeg,image/png,image/webp}'::text AS expected_definition
    FROM (SELECT 1) AS singleton
    LEFT JOIN storage.buckets AS b ON b.id = 'singles-photos'
), rls_results AS (
    SELECT format('%I.%I RLS enabled', e.schema_name, e.table_name) AS object_name,
           CASE WHEN c.oid IS NULL THEN 'MISSING'
                WHEN c.relrowsecurity THEN 'PASS'
                ELSE 'MISMATCH' END AS status,
           CASE WHEN c.oid IS NULL THEN NULL
                ELSE format('rls_enabled=%s force_rls=%s', c.relrowsecurity, c.relforcerowsecurity) END AS actual_definition,
           'rls_enabled=true'::text AS expected_definition
    FROM (VALUES
        ('public'::name, 'singles_profile_photos'::name),
        ('storage'::name, 'objects'::name)
    ) AS e(schema_name, table_name)
    LEFT JOIN pg_catalog.pg_class AS c
      ON c.oid = pg_catalog.to_regclass(format('%I.%I', e.schema_name, e.table_name))
), migration_results AS (
    SELECT format('supabase_migrations.schema_migrations version %s', e.version) AS object_name,
           CASE WHEN count(m.version) = 0 THEN 'MISSING'
                WHEN count(m.version) = 1 AND bool_and(m.name = e.migration_name) THEN 'PASS'
                ELSE 'MISMATCH' END AS status,
           CASE WHEN count(m.version) = 0 THEN NULL
                ELSE string_agg(format('version=%s name=%s', m.version, m.name), '; ' ORDER BY m.version) END AS actual_definition,
           format('version=%s name=%s', e.version, e.migration_name) AS expected_definition
    FROM (VALUES
        ('20261202110000'::text, 'singles_foundation'::text),
        ('20261203081339'::text, 'singles_consent_activation_and_faith_write_hardening'::text)
    ) AS e(version, migration_name)
    LEFT JOIN supabase_migrations.schema_migrations AS m ON m.version = e.version
    GROUP BY e.version, e.migration_name
)
SELECT object_name, status, actual_definition, expected_definition FROM constraint_results
UNION ALL
SELECT object_name, status, actual_definition, expected_definition FROM function_results
UNION ALL
SELECT object_name, status, actual_definition, expected_definition FROM policy_results
UNION ALL
SELECT object_name, status, actual_definition, expected_definition FROM bucket_results
UNION ALL
SELECT object_name, status, actual_definition, expected_definition FROM rls_results
UNION ALL
SELECT object_name, status, actual_definition, expected_definition FROM migration_results
ORDER BY object_name;
