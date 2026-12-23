-- Restore the event/member uniqueness contract before the individual-invitation
-- access migration. Live Staging currently has the exact valid unique B-tree
-- index but not a pg_constraint row; attach that existing index rather than
-- rebuilding it. On clean installations, create the equivalent constraint.
-- This is a forward-only source migration and is not approved for live rollout.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
DECLARE
    v_table regclass := pg_catalog.to_regclass('public.event_invitations');
    v_event_attnum smallint;
    v_member_attnum smallint;
    v_constraint record;
    v_index record;
BEGIN
    IF v_table IS NULL THEN
        RAISE EXCEPTION 'Event invitation uniqueness recovery requires public.event_invitations.';
    END IF;

    SELECT a.attnum INTO v_event_attnum
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_table
      AND a.attname = 'event_id'
      AND a.attnum > 0
      AND NOT a.attisdropped;

    SELECT a.attnum INTO v_member_attnum
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_table
      AND a.attname = 'member_id'
      AND a.attnum > 0
      AND NOT a.attisdropped;

    IF v_event_attnum IS NULL OR v_member_attnum IS NULL THEN
        RAISE EXCEPTION 'Event invitation uniqueness recovery requires event_id and member_id columns.';
    END IF;

    SELECT c.conname,c.contype,c.conkey
      INTO v_constraint
      FROM pg_catalog.pg_constraint c
     WHERE c.conrelid = v_table
       AND c.conname = 'event_invitations_event_id_member_id_key';

    IF FOUND THEN
        IF v_constraint.contype <> 'u'
           OR v_constraint.conkey IS DISTINCT FROM ARRAY[v_event_attnum,v_member_attnum]::smallint[] THEN
            RAISE EXCEPTION 'Existing event_invitations_event_id_member_id_key constraint has an unexpected definition.';
        END IF;
        RETURN;
    END IF;

    SELECT
        i.indisunique,
        i.indisvalid,
        i.indisready,
        i.indimmediate,
        am.amname,
        i.indnkeyatts,
        i.indnatts,
        i.indpred IS NULL AS no_predicate,
        i.indexprs IS NULL AS no_expressions,
        i.indkey[0] AS first_attnum,
        i.indkey[1] AS second_attnum,
        idx.relkind
      INTO v_index
      FROM pg_catalog.pg_index i
      JOIN pg_catalog.pg_class idx ON idx.oid = i.indexrelid
      JOIN pg_catalog.pg_am am ON am.oid = idx.relam
     WHERE i.indexrelid = pg_catalog.to_regclass('public.event_invitations_event_id_member_id_key')
       AND i.indrelid = v_table;

    IF FOUND THEN
        IF v_index.indisunique IS NOT TRUE
           OR v_index.indisvalid IS NOT TRUE
           OR v_index.indisready IS NOT TRUE
           OR v_index.indimmediate IS NOT TRUE
           OR v_index.amname IS DISTINCT FROM 'btree'
           OR v_index.indnkeyatts <> 2
           OR v_index.indnatts <> 2
           OR v_index.no_predicate IS NOT TRUE
           OR v_index.no_expressions IS NOT TRUE
           OR v_index.first_attnum IS DISTINCT FROM v_event_attnum
           OR v_index.second_attnum IS DISTINCT FROM v_member_attnum
           OR v_index.relkind <> 'i' THEN
            RAISE EXCEPTION 'Existing event_invitations_event_id_member_id_key index is not a valid unique (event_id,member_id) B-tree index.';
        END IF;

        ALTER TABLE public.event_invitations
            ADD CONSTRAINT event_invitations_event_id_member_id_key
            UNIQUE USING INDEX event_invitations_event_id_member_id_key;
    ELSE
        IF EXISTS (
            SELECT 1
            FROM public.event_invitations
            GROUP BY event_id,member_id
            HAVING pg_catalog.count(*) > 1
        ) THEN
            RAISE EXCEPTION 'Duplicate event/member invitations prevent restoring the uniqueness contract.';
        END IF;

        ALTER TABLE public.event_invitations
            ADD CONSTRAINT event_invitations_event_id_member_id_key
            UNIQUE (event_id,member_id);
    END IF;
END;
$preflight$;

DO $postflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint c
        WHERE c.conrelid = 'public.event_invitations'::regclass
          AND c.conname = 'event_invitations_event_id_member_id_key'
          AND c.contype = 'u'
          AND (
              SELECT pg_catalog.array_agg(a.attname::text ORDER BY k.ordinality)
              FROM pg_catalog.unnest(c.conkey) WITH ORDINALITY AS k(attnum,ordinality)
              JOIN pg_catalog.pg_attribute a
                ON a.attrelid = c.conrelid
               AND a.attnum = k.attnum
          ) = ARRAY['event_id','member_id']::text[]
    ) THEN
        RAISE EXCEPTION 'Postflight failed: expected event/member unique constraint was not restored.';
    END IF;
END;
$postflight$;

COMMIT;
