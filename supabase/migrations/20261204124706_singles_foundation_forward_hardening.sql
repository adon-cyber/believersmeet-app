-- BelieversMeet Singles Corner — forward hardening reconciliation.
-- Reconciles the committed 20261202110000 foundation with the exact
-- definitions verified in BelieversMeet-Staging on 2026-12-04.
-- The already-applied foundation and consent-hardening migrations are not
-- rewritten. Known predecessor definitions from the committed foundation are
-- upgraded; unknown conflicting definitions stop the transaction.

BEGIN;

DO $preflight$
BEGIN
    IF pg_catalog.to_regclass('public.singles_consent_documents') IS NULL
       OR pg_catalog.to_regclass('public.singles_consents') IS NULL
       OR pg_catalog.to_regclass('public.singles_profiles') IS NULL
       OR pg_catalog.to_regclass('public.singles_reports') IS NULL
       OR pg_catalog.to_regclass('public.singles_profile_photos') IS NULL
       OR pg_catalog.to_regclass('storage.objects') IS NULL
       OR pg_catalog.to_regclass('storage.buckets') IS NULL
       OR pg_catalog.to_regprocedure('public.singles_has_current_consents(uuid)') IS NULL
       OR pg_catalog.to_regprocedure('public.singles_has_current_photo_consent(uuid)') IS NULL
       OR pg_catalog.to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'Singles forward hardening prerequisites are missing; no changes were made.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class AS c
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'singles_profile_photos'
          AND c.relrowsecurity
    ) THEN
        RAISE EXCEPTION 'RLS is not enabled on public.singles_profile_photos; refusing Singles forward hardening.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class AS c
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'storage'
          AND c.relname = 'objects'
          AND c.relrowsecurity
    ) THEN
        RAISE EXCEPTION 'RLS is not enabled on storage.objects; refusing Singles forward hardening.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'postgres')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'authenticated')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'anon') THEN
        RAISE EXCEPTION 'Expected postgres, authenticated, or anon role is missing; no changes were made.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM storage.buckets AS b
        WHERE b.id = 'singles-photos'
          AND b.name = 'singles-photos'
          AND b.public IS FALSE
          AND b.file_size_limit = 5242880
          AND b.allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]
    ) THEN
        RAISE EXCEPTION 'The existing Singles photo bucket is missing or differs from the verified private 5 MiB JPEG/PNG/WebP configuration; no changes were made.';
    END IF;
END;
$preflight$;

-- The five original inline checks in the committed foundation are the only
-- permitted predecessor definitions. Desired Staging definitions are left
-- untouched; missing checks are added; any other definition aborts.
DO $constraints$
DECLARE
    r record;
    v_constraint_oid oid;
    v_definition text;
    v_normalized text;
    v_count integer;
    v_expected_legacy_a text;
    v_expected_legacy_b text;
BEGIN
    FOR r IN
        SELECT *
        FROM (VALUES
            (
                'public.singles_consent_documents'::regclass,
                'singles_consent_documents_document_version_check',
                'CHECK (document_version ~ ''[^[:space:]]''::text AND length(btrim(document_version)) >= 1 AND length(btrim(document_version)) <= 80)',
                'document_version ~ ''[^[:space:]]'' AND length(btrim(document_version)) BETWEEN 1 AND 80',
                'checklength(btrim(document_version))between1and80',
                'checklength(btrim(document_version))>=1andlength(btrim(document_version))<=80'
            ),
            (
                'public.singles_consent_documents'::regclass,
                'singles_consent_documents_document_title_check',
                'CHECK (document_title ~ ''[^[:space:]]''::text AND length(btrim(document_title)) >= 1 AND length(btrim(document_title)) <= 160)',
                'document_title ~ ''[^[:space:]]'' AND length(btrim(document_title)) BETWEEN 1 AND 160',
                'checklength(btrim(document_title))between1and160',
                'checklength(btrim(document_title))>=1andlength(btrim(document_title))<=160'
            ),
            (
                'public.singles_consent_documents'::regclass,
                'singles_consent_documents_document_body_check',
                'CHECK (document_body ~ ''[^[:space:]]''::text AND length(btrim(document_body)) >= 1 AND length(btrim(document_body)) <= 100000)',
                'document_body ~ ''[^[:space:]]'' AND length(btrim(document_body)) BETWEEN 1 AND 100000',
                'checklength(btrim(document_body))between1and100000',
                'checklength(btrim(document_body))>=1andlength(btrim(document_body))<=100000'
            ),
            (
                'public.singles_consents'::regclass,
                'singles_consents_document_version_check',
                'CHECK (document_version ~ ''[^[:space:]]''::text AND length(btrim(document_version)) >= 1 AND length(btrim(document_version)) <= 80)',
                'document_version ~ ''[^[:space:]]'' AND length(btrim(document_version)) BETWEEN 1 AND 80',
                'checklength(btrim(document_version))between1and80',
                'checklength(btrim(document_version))>=1andlength(btrim(document_version))<=80'
            ),
            (
                'public.singles_profiles'::regclass,
                'singles_profiles_display_name_check',
                'CHECK (display_name ~ ''[^[:space:]]''::text AND length(btrim(display_name)) >= 2 AND length(btrim(display_name)) <= 60)',
                'display_name ~ ''[^[:space:]]'' AND length(btrim(display_name)) BETWEEN 2 AND 60',
                'checklength(btrim(display_name))between2and60',
                'checklength(btrim(display_name))>=2andlength(btrim(display_name))<=60'
            ),
            (
                'public.singles_reports'::regclass,
                'singles_reports_resolution_note_required',
                'CHECK ((report_status <> ALL (ARRAY[''resolved''::text, ''dismissed''::text])) OR resolution_note IS NOT NULL AND resolution_note ~ ''[^[:space:]]''::text)',
                'report_status NOT IN (''resolved'', ''dismissed'') OR (resolution_note IS NOT NULL AND resolution_note ~ ''[^[:space:]]'')',
                NULL,
                NULL
            )
        ) AS expected(table_oid, constraint_name, expected_definition,
                      add_expression, legacy_between, legacy_comparisons)
    LOOP
        SELECT count(*)::integer
          INTO v_count
          FROM pg_catalog.pg_constraint AS c
         WHERE c.conrelid = r.table_oid
           AND c.conname = r.constraint_name;

        IF v_count > 1 THEN
            RAISE EXCEPTION 'Multiple constraints named % exist on %.', r.constraint_name, r.table_oid::regclass;
        ELSIF v_count = 0 THEN
            EXECUTE pg_catalog.format(
                'ALTER TABLE %s ADD CONSTRAINT %I CHECK (%s)',
                r.table_oid::regclass,
                r.constraint_name,
                r.add_expression
            );
            CONTINUE;
        END IF;

        SELECT c.oid, pg_catalog.pg_get_constraintdef(c.oid, true)
          INTO v_constraint_oid, v_definition
          FROM pg_catalog.pg_constraint AS c
         WHERE c.conrelid = r.table_oid
           AND c.conname = r.constraint_name;

        IF v_definition = r.expected_definition THEN
            IF NOT EXISTS (
                SELECT 1 FROM pg_catalog.pg_constraint AS c
                WHERE c.oid = v_constraint_oid AND c.convalidated
            ) THEN
                RAISE EXCEPTION 'Constraint % exists with the expected expression but is not validated.', r.constraint_name;
            END IF;
            CONTINUE;
        END IF;

        IF r.legacy_between IS NULL THEN
            RAISE EXCEPTION 'Constraint % on % conflicts with the verified Staging definition: %',
                r.constraint_name, r.table_oid::regclass, v_definition;
        END IF;

        v_normalized := pg_catalog.regexp_replace(
            pg_catalog.lower(v_definition), '[[:space:]()]', '', 'g'
        );
        v_expected_legacy_a := pg_catalog.regexp_replace(
            pg_catalog.lower(r.legacy_between), '[[:space:]()]', '', 'g'
        );
        v_expected_legacy_b := pg_catalog.regexp_replace(
            pg_catalog.lower(r.legacy_comparisons), '[[:space:]()]', '', 'g'
        );

        IF v_normalized NOT IN (v_expected_legacy_a, v_expected_legacy_b) THEN
            RAISE EXCEPTION 'Constraint % on % is neither the known committed-foundation definition nor the verified Staging definition: %',
                r.constraint_name, r.table_oid::regclass, v_definition;
        END IF;

        EXECUTE pg_catalog.format(
            'ALTER TABLE %s DROP CONSTRAINT %I',
            r.table_oid::regclass,
            r.constraint_name
        );
        EXECUTE pg_catalog.format(
            'ALTER TABLE %s ADD CONSTRAINT %I CHECK (%s)',
            r.table_oid::regclass,
            r.constraint_name,
            r.add_expression
        );
    END LOOP;
END;
$constraints$;

-- Replace only the exact helper shipped by the committed foundation. The
-- Staging definition is left unchanged; an unknown body, owner, security
-- setting, or ACL is a hard error. This permits clean replay without silently
-- overwriting an independently modified privileged function.
DO $photo_helper$
DECLARE
    v_oid oid;
    v_owner name;
    v_source text;
    v_language name;
    v_volatility "char";
    v_security_definer boolean;
    v_config text[];
    v_acl_count integer;
    v_owner_execute boolean;
    v_authenticated_execute boolean;
    v_acl_only_expected boolean;
    v_expected_source text := $expected_source$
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
    $expected_source$;
    v_legacy_source text := $legacy_source$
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
              AND (
                  -- Super Admin review includes pending, approved and rejected photos
                  -- while the target's five required and optional photo consents
                  -- remain current.
                  (
                      target_photo.moderation_status IN ('pending', 'approved', 'rejected')
                      AND public.is_super_admin()
                      AND public.singles_has_current_consents(target_singles.user_id)
                      AND public.singles_has_current_photo_consent(target_singles.user_id)
                  )
                  OR
                  (
                      target_photo.moderation_status = 'approved'
                      AND target_singles.profile_status = 'active'
                      AND target_singles.christian_declaration = true
                      AND public.singles_has_current_consents(target_singles.user_id)
                      AND public.singles_has_current_photo_consent(target_singles.user_id)
                      AND EXISTS (
                          SELECT 1
                          FROM public.singles_profiles AS viewer_singles
                          JOIN public.profiles AS viewer_account
                            ON viewer_account.id = viewer_singles.user_id
                          JOIN public.singles_age_gate AS viewer_age
                            ON viewer_age.user_id = viewer_singles.user_id
                          WHERE viewer_singles.user_id = (SELECT auth.uid())
                            AND viewer_singles.profile_status = 'active'
                            AND viewer_singles.christian_declaration = true
                            AND viewer_age.date_of_birth <= (CURRENT_DATE - INTERVAL '18 years')::date
                            AND viewer_account.status = 'active'
                            AND COALESCE(viewer_account.is_blocked, false) = false
                            AND public.singles_has_current_consents(viewer_singles.user_id)
                      )
                      AND NOT EXISTS (
                          SELECT 1
                          FROM public.singles_blocks AS b
                          WHERE (b.blocker_user_id = (SELECT auth.uid()) AND b.blocked_user_id = target_singles.user_id)
                             OR (b.blocker_user_id = target_singles.user_id AND b.blocked_user_id = (SELECT auth.uid()))
                      )
                  )
              )
        ),
        false
    );
    $legacy_source$;
    v_source_normalized text;
    v_expected_normalized text;
    v_legacy_normalized text;
    v_metadata_ok boolean;
    v_acl_ok boolean;
    v_apply_privileges boolean := false;
BEGIN
    SELECT p.oid,
           owner_role.rolname,
           p.prosrc,
           language_row.lanname,
           p.provolatile,
           p.prosecdef,
           p.proconfig
      INTO v_oid, v_owner, v_source, v_language, v_volatility,
           v_security_definer, v_config
      FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      JOIN pg_catalog.pg_roles AS owner_role ON owner_role.oid = p.proowner
      JOIN pg_catalog.pg_language AS language_row ON language_row.oid = p.prolang
     WHERE n.nspname = 'public'
       AND p.proname = 'can_view_singles_photo'
       AND p.proargtypes = '2950'::oidvector;

    v_source_normalized := pg_catalog.regexp_replace(pg_catalog.btrim(v_source), '[[:space:]]+', ' ', 'g');
    v_expected_normalized := pg_catalog.regexp_replace(pg_catalog.btrim(v_expected_source), '[[:space:]]+', ' ', 'g');
    v_legacy_normalized := pg_catalog.regexp_replace(pg_catalog.btrim(v_legacy_source), '[[:space:]]+', ' ', 'g');

    IF v_oid IS NOT NULL THEN
        SELECT count(*)::integer = 2
               AND bool_or(a.grantee = v_oid_owner.proowner AND a.privilege_type = 'EXECUTE' AND NOT a.is_grantable)
               AND bool_or(a.grantee = authenticated_role.oid AND a.privilege_type = 'EXECUTE' AND NOT a.is_grantable)
               AND bool_and(a.grantee IN (v_oid_owner.proowner, authenticated_role.oid)
                            AND a.privilege_type = 'EXECUTE' AND NOT a.is_grantable)
          INTO v_acl_ok
          FROM pg_catalog.pg_proc AS v_oid_owner
          CROSS JOIN pg_catalog.pg_roles AS authenticated_role
          CROSS JOIN LATERAL pg_catalog.aclexplode(
              COALESCE(v_oid_owner.proacl, pg_catalog.acldefault('f', v_oid_owner.proowner))
          ) AS a
         WHERE v_oid_owner.oid = v_oid
           AND authenticated_role.rolname = 'authenticated';

        v_metadata_ok := v_owner = 'postgres'
            AND v_language = 'sql'
            AND v_volatility = 's'
            AND v_security_definer
            AND v_config = ARRAY['search_path=""']::text[]
            AND v_acl_ok IS TRUE
            AND NOT pg_catalog.has_function_privilege('anon', v_oid, 'EXECUTE')
            AND NOT EXISTS (
                SELECT 1
                FROM pg_catalog.aclexplode(
                    COALESCE((SELECT p.proacl FROM pg_catalog.pg_proc AS p WHERE p.oid = v_oid),
                             pg_catalog.acldefault('f', (SELECT p.proowner FROM pg_catalog.pg_proc AS p WHERE p.oid = v_oid)))
                ) AS a
                WHERE a.grantee = 0
            );

        IF v_source_normalized = v_expected_normalized THEN
            IF NOT v_metadata_ok THEN
                RAISE EXCEPTION 'can_view_singles_photo(uuid) has the verified body but conflicting owner, security configuration, or ACL; refusing to alter it.';
            END IF;
        ELSIF v_source_normalized = v_legacy_normalized AND v_metadata_ok THEN
            v_apply_privileges := true;
            EXECUTE $create_target$
                CREATE OR REPLACE FUNCTION public.can_view_singles_photo(p_photo_id uuid)
                RETURNS boolean
                LANGUAGE sql
                STABLE
                SECURITY DEFINER
                SET search_path TO ''
                AS $function$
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
                $function$;
            $create_target$;
        ELSE
            RAISE EXCEPTION 'can_view_singles_photo(uuid) differs from both the verified Staging definition and the exact committed-foundation predecessor; refusing to overwrite it.';
        END IF;
    ELSE
        v_apply_privileges := true;
        EXECUTE $create_target$
            CREATE FUNCTION public.can_view_singles_photo(p_photo_id uuid)
            RETURNS boolean
            LANGUAGE sql
            STABLE
            SECURITY DEFINER
            SET search_path TO ''
            AS $function$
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
            $function$;
        $create_target$;
    END IF;

    IF v_apply_privileges THEN
        ALTER FUNCTION public.can_view_singles_photo(uuid) OWNER TO postgres;
        REVOKE ALL ON FUNCTION public.can_view_singles_photo(uuid) FROM PUBLIC, anon, authenticated;
        GRANT EXECUTE ON FUNCTION public.can_view_singles_photo(uuid) TO authenticated;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc AS p
        JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
        JOIN pg_catalog.pg_roles AS owner_role ON owner_role.oid = p.proowner
        WHERE n.nspname = 'public'
          AND p.proname = 'can_view_singles_photo'
          AND p.proargtypes = '2950'::oidvector
          AND owner_role.rolname = 'postgres'
          AND p.prolang = (SELECT oid FROM pg_catalog.pg_language WHERE lanname = 'sql')
          AND p.provolatile = 's'
          AND p.prosecdef
          AND p.proconfig = ARRAY['search_path=""']::text[]
          AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
          AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
          AND NOT EXISTS (
              SELECT 1 FROM pg_catalog.aclexplode(
                  COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))
              ) AS a WHERE a.grantee = 0
          )
    ) THEN
        RAISE EXCEPTION 'can_view_singles_photo(uuid) did not retain the required owner, security configuration, and execution grants.';
    END IF;
END;
$photo_helper$;

-- Restrictive policies do not grant access. They bound the already-existing
-- owner/moderator permissive policies and are created only when absent.
DO $photo_policies$
DECLARE
    r record;
    v_policy_oid oid;
    v_using text;
    v_roles text[];
    v_permissive boolean;
    v_command "char";
    v_with_check text;
BEGIN
    FOR r IN
        SELECT *
        FROM (VALUES
            (
                'public'::name, 'singles_profile_photos'::name,
                'singles_profile_photos_select_visibility_guard'::name,
                '((user_id = ( SELECT auth.uid() AS uid)) OR can_view_singles_photo(photo_id))',
                'user_id = (( SELECT auth.uid() AS uid)) OR can_view_singles_photo(photo_id)',
                $create$
                    CREATE POLICY singles_profile_photos_select_visibility_guard
                    ON public.singles_profile_photos AS RESTRICTIVE FOR SELECT TO authenticated
                    USING (
                        user_id = (SELECT auth.uid())
                        OR public.can_view_singles_photo(photo_id)
                    )
                $create$
            ),
            (
                'storage'::name, 'objects'::name,
                'singles_photos_select_visibility_guard'::name,
                $expr$((bucket_id <> 'singles-photos'::text) OR (split_part(name, '/'::text, 1) = (( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1 FROM singles_profile_photos photo WHERE ((photo.object_path = objects.name) AND can_view_singles_photo(photo.photo_id)))))$expr$,
                $expr$bucket_id <> 'singles-photos'::text OR split_part(name, '/'::text, 1) = ((( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1 FROM singles_profile_photos photo WHERE photo.object_path = objects.name AND can_view_singles_photo(photo.photo_id)))$expr$,
                $create$
                    CREATE POLICY singles_photos_select_visibility_guard
                    ON storage.objects AS RESTRICTIVE FOR SELECT TO authenticated
                    USING (
                        bucket_id <> 'singles-photos'
                        OR split_part(name, '/', 1) = (SELECT auth.uid())::text
                        OR EXISTS (
                            SELECT 1
                            FROM public.singles_profile_photos AS photo
                            WHERE photo.object_path = storage.objects.name
                              AND public.can_view_singles_photo(photo.photo_id)
                        )
                    )
                $create$
            ),
            (
                'storage'::name, 'objects'::name,
                'singles_photos_select_anonymous_guard'::name,
                '(bucket_id <> ''singles-photos''::text)',
                'bucket_id <> ''singles-photos''::text',
                $create$
                    CREATE POLICY singles_photos_select_anonymous_guard
                    ON storage.objects AS RESTRICTIVE FOR SELECT TO anon
                    USING (bucket_id <> 'singles-photos')
                $create$
            )
        ) AS expected(schema_name, table_name, policy_name, expected_using, expected_using_pg17, create_sql)
    LOOP
        SELECT p.oid,
               pg_catalog.pg_get_expr(p.polqual, p.polrelid, true),
               ARRAY(
                   SELECT role_row.rolname::text
                   FROM pg_catalog.unnest(p.polroles) AS role_oid(oid)
                   JOIN pg_catalog.pg_roles AS role_row ON role_row.oid = role_oid.oid
                   ORDER BY role_row.rolname
               ),
               p.polpermissive,
               p.polcmd,
               pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid, true)
          INTO v_policy_oid, v_using, v_roles, v_permissive, v_command, v_with_check
          FROM pg_catalog.pg_policy AS p
          JOIN pg_catalog.pg_class AS c ON c.oid = p.polrelid
          JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
         WHERE n.nspname = r.schema_name
           AND c.relname = r.table_name
           AND p.polname = r.policy_name;

        IF v_policy_oid IS NULL THEN
            EXECUTE r.create_sql;
            CONTINUE;
        END IF;

        IF v_permissive IS DISTINCT FROM false
           OR v_roles IS DISTINCT FROM (CASE
                WHEN r.policy_name = 'singles_photos_select_anonymous_guard'
                    THEN ARRAY['anon']::text[]
                ELSE ARRAY['authenticated']::text[]
              END)
           OR v_command IS DISTINCT FROM 'r'
           OR (
                pg_catalog.btrim(pg_catalog.regexp_replace(v_using, '[[:space:]]+', ' ', 'g'))
                    IS DISTINCT FROM
                pg_catalog.btrim(pg_catalog.regexp_replace(r.expected_using, '[[:space:]]+', ' ', 'g'))
                AND pg_catalog.btrim(pg_catalog.regexp_replace(v_using, '[[:space:]]+', ' ', 'g'))
                    IS DISTINCT FROM
                pg_catalog.btrim(pg_catalog.regexp_replace(r.expected_using_pg17, '[[:space:]]+', ' ', 'g'))
           )
           OR v_with_check IS NOT NULL THEN
            RAISE EXCEPTION 'Policy %.%.% matches neither approved Staging nor PostgreSQL 17.12 definition; refusing to replace it.',
                r.schema_name, r.table_name, r.policy_name;
        END IF;
    END LOOP;
END;
$photo_policies$;

COMMIT;
