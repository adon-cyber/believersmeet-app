BEGIN;

-- Storage RLS must not query public.churches as the authenticated caller:
-- authenticated intentionally has no direct SELECT privilege on that table.
-- The helper is isolated in a schema that is not exposed through the Data API.
CREATE SCHEMA IF NOT EXISTS private_storage AUTHORIZATION postgres;
REVOKE ALL ON SCHEMA private_storage FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON SCHEMA private_storage TO authenticated;

CREATE OR REPLACE FUNCTION private_storage.can_manage_own_church_application_document_storage_path(
    p_path text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        (SELECT auth.uid()) IS NOT NULL
        AND p_path IS NOT NULL
        AND p_path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/[A-Za-z0-9._-]+$'
        AND pg_catalog.split_part(p_path, '/', 1) = (SELECT auth.uid())::text
        AND EXISTS (
            SELECT 1
            FROM public.churches AS c
            WHERE c.id::text = pg_catalog.split_part(p_path, '/', 2)
              AND c.applicant_user_id = (SELECT auth.uid())
              AND c.status = ANY (
                  ARRAY[
                      'pending',
                      'changes requested',
                      'changes_requested',
                      'rejected'
                  ]::text[]
              )
        );
$function$;

-- Run the lookup as postgres, but expose only this bounded authorization check.
ALTER FUNCTION private_storage.can_manage_own_church_application_document_storage_path(text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION private_storage.can_manage_own_church_application_document_storage_path(text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION private_storage.can_manage_own_church_application_document_storage_path(text)
    TO authenticated;

DROP POLICY IF EXISTS church_application_documents_storage_insert
    ON storage.objects;
CREATE POLICY church_application_documents_storage_insert
    ON storage.objects
    FOR INSERT TO authenticated
    WITH CHECK (
        storage.objects.bucket_id = 'church-application-documents'
        AND private_storage.can_manage_own_church_application_document_storage_path(
            storage.objects.name
        )
    );

DROP POLICY IF EXISTS church_application_documents_storage_delete
    ON storage.objects;
CREATE POLICY church_application_documents_storage_delete
    ON storage.objects
    FOR DELETE TO authenticated
    USING (
        storage.objects.bucket_id = 'church-application-documents'
        AND (
            public.is_super_admin()
            OR private_storage.can_manage_own_church_application_document_storage_path(
                storage.objects.name
            )
        )
    );

COMMIT;
;
