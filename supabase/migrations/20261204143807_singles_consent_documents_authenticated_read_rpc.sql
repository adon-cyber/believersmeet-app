BEGIN;

CREATE OR REPLACE FUNCTION public.get_singles_consent_documents()
RETURNS TABLE (
    id uuid,
    consent_type text,
    document_version text,
    document_title text,
    document_body text,
    document_sha256 text,
    is_published boolean,
    is_current boolean,
    published_at timestamp with time zone,
    created_at timestamp with time zone,
    is_approved boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION
            'Authentication is required to read Singles consent documents.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        d.id,
        d.consent_type,
        d.document_version,
        d.document_title,
        d.document_body,
        pg_catalog.btrim(d.document_sha256::text),
        d.is_published,
        d.is_current,
        d.published_at,
        d.created_at,
        COALESCE(
            private.singles_consent_document_is_approved(
                d.consent_type,
                d.document_version,
                pg_catalog.btrim(d.document_sha256::text)
            ),
            false
        )
    FROM public.singles_consent_documents AS d
    WHERE d.is_published IS TRUE
      AND d.is_current IS TRUE
    ORDER BY d.consent_type;

END;
$function$;

REVOKE ALL ON FUNCTION public.get_singles_consent_documents()
FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.get_singles_consent_documents()
TO authenticated;

COMMENT ON FUNCTION public.get_singles_consent_documents() IS
'Returns current published Singles consent documents and their exact-version operational approval status to authenticated users. Does not expose the private approval-event ledger.';

COMMIT;