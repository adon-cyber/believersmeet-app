BEGIN;

DROP POLICY IF EXISTS church_application_documents_storage_insert
    ON storage.objects;
CREATE POLICY church_application_documents_storage_insert
    ON storage.objects
    FOR INSERT TO authenticated
    WITH CHECK (
        storage.objects.bucket_id = 'church-application-documents'
        AND split_part(storage.objects.name, '/', 1) = (SELECT auth.uid())::text
        AND storage.objects.name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/[A-Za-z0-9._-]+$'
        AND EXISTS (
            SELECT 1
            FROM public.churches AS c
            WHERE c.id::text = split_part(storage.objects.name, '/', 2)
              AND c.applicant_user_id = (SELECT auth.uid())
              AND c.status IN ('pending', 'changes requested', 'changes_requested', 'rejected')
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
            OR (
                split_part(storage.objects.name, '/', 1) = (SELECT auth.uid())::text
                AND EXISTS (
                    SELECT 1
                    FROM public.churches AS c
                    WHERE c.id::text = split_part(storage.objects.name, '/', 2)
                      AND c.applicant_user_id = (SELECT auth.uid())
                      AND c.status IN ('pending', 'changes requested', 'changes_requested', 'rejected')
                )
            )
        )
    );

COMMIT;
