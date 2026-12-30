-- P3.2-A: secure inter-branch collaboration requests.
-- Provides a metadata-only workflow for joint ministry programmes, outreach,
-- training, worship services and resource-sharing proposals.
-- No membership transfers, finance, donations or Pastoral Care data are exposed.
-- Candidate only. Not applied to Staging or Production.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

DO $p32_preflight$
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('public.branch_role_assignments') IS NULL
       OR to_regclass('private.organization_audit_log') IS NULL THEN
        RAISE EXCEPTION 'P3.2 requires the complete M2 organization/branch foundation and private organization audit log.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'organization_memberships'
           AND column_name = 'profile_status_snapshot'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'branch_memberships'
           AND column_name = 'profile_is_blocked_snapshot'
    ) THEN
        RAISE EXCEPTION 'P3.2 requires M2.4 account-eligibility snapshots.';
    END IF;
END;
$p32_preflight$;

CREATE TABLE private.organization_branch_collaborations (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    organization_id uuid NOT NULL,
    origin_church_id uuid NOT NULL,
    title text NOT NULL,
    summary text NOT NULL,
    category text NOT NULL
        CHECK (category IN (
            'joint_worship',
            'outreach',
            'training',
            'ministry_program',
            'resource_sharing'
        )),
    status text NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'active', 'completed', 'cancelled', 'declined')),
    starts_at timestamptz,
    ends_at timestamptz,
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    terminal_reason text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    completed_at timestamptz,
    cancelled_at timestamptz,
    CONSTRAINT organization_branch_collaborations_branch_fkey
        FOREIGN KEY (organization_id, origin_church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT organization_branch_collaborations_title_length
        CHECK (pg_catalog.char_length(pg_catalog.btrim(title)) BETWEEN 5 AND 120),
    CONSTRAINT organization_branch_collaborations_summary_length
        CHECK (pg_catalog.char_length(pg_catalog.btrim(summary)) BETWEEN 10 AND 2000),
    CONSTRAINT organization_branch_collaborations_schedule_order
        CHECK (starts_at IS NULL OR ends_at IS NULL OR ends_at > starts_at),
    CONSTRAINT organization_branch_collaborations_terminal_state
        CHECK (
            (status = 'completed') = (completed_at IS NOT NULL)
            AND (status = 'cancelled') = (cancelled_at IS NOT NULL)
        )
);

CREATE TABLE private.organization_branch_collaboration_participants (
    collaboration_id uuid NOT NULL
        REFERENCES private.organization_branch_collaborations(id) ON DELETE CASCADE,
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    participant_role text NOT NULL
        CHECK (participant_role IN ('host', 'partner')),
    response_status text NOT NULL
        CHECK (response_status IN ('accepted', 'pending', 'declined', 'withdrawn')),
    invited_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    responded_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    response_reason text,
    invited_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    responded_at timestamptz,
    PRIMARY KEY (collaboration_id, church_id),
    CONSTRAINT organization_branch_collaboration_participant_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT organization_branch_collaboration_participant_response_state
        CHECK (
            (response_status IN ('accepted', 'declined') AND responded_at IS NOT NULL)
            OR (response_status IN ('pending', 'withdrawn') AND responded_at IS NULL)
        )
);

CREATE UNIQUE INDEX organization_branch_collaboration_one_host_idx
    ON private.organization_branch_collaboration_participants (collaboration_id)
    WHERE participant_role = 'host';

CREATE INDEX organization_branch_collaborations_org_status_created_idx
    ON private.organization_branch_collaborations (
        organization_id,
        status,
        created_at DESC,
        id DESC
    );

CREATE INDEX organization_branch_collaboration_participants_branch_idx
    ON private.organization_branch_collaboration_participants (
        organization_id,
        church_id,
        response_status,
        collaboration_id
    );

ALTER TABLE private.organization_branch_collaborations ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.organization_branch_collaborations FORCE ROW LEVEL SECURITY;
ALTER TABLE private.organization_branch_collaboration_participants ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.organization_branch_collaboration_participants FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.organization_branch_collaborations,
    private.organization_branch_collaboration_participants
FROM PUBLIC, anon, authenticated, service_role;

-- One authorization predicate is reused by create, list, respond and close.
-- It never treats organization membership by itself as branch membership.
CREATE OR REPLACE FUNCTION private.can_manage_branch_collaboration(
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM public.profiles AS actor
          JOIN public.organization_memberships AS organization_membership
            ON organization_membership.organization_id = p_organization_id
           AND organization_membership.user_id = actor.id
          JOIN public.church_organizations AS organization
            ON organization.id = p_organization_id
          JOIN public.church_organization_branches AS branch
            ON branch.organization_id = p_organization_id
           AND branch.church_id = p_church_id
         WHERE actor.id = auth.uid()
           AND actor.status = 'active'
           AND COALESCE(actor.is_blocked, false) IS FALSE
           AND organization.status = 'active'
           AND branch.branch_status = 'approved'
           AND organization_membership.membership_status = 'active'
           AND organization_membership.profile_status_snapshot = 'active'
           AND organization_membership.profile_is_blocked_snapshot IS FALSE
           AND (
                EXISTS (
                    SELECT 1
                      FROM public.organization_role_assignments AS organization_role
                     WHERE organization_role.organization_id = p_organization_id
                       AND organization_role.user_id = actor.id
                       AND organization_role.role_code = 'owner'
                       AND organization_role.assignment_status = 'active'
                       AND organization_role.revoked_at IS NULL
                )
                OR EXISTS (
                    SELECT 1
                      FROM public.branch_memberships AS branch_membership
                      JOIN public.branch_role_assignments AS branch_role
                        ON branch_role.organization_id = branch_membership.organization_id
                       AND branch_role.church_id = branch_membership.church_id
                       AND branch_role.user_id = branch_membership.user_id
                     WHERE branch_membership.organization_id = p_organization_id
                       AND branch_membership.church_id = p_church_id
                       AND branch_membership.user_id = actor.id
                       AND branch_membership.membership_status = 'active'
                       AND branch_membership.is_approved IS TRUE
                       AND branch_membership.profile_status_snapshot = 'active'
                       AND branch_membership.profile_is_blocked_snapshot IS FALSE
                       AND branch_role.assignment_status = 'active'
                       AND branch_role.revoked_at IS NULL
                       AND branch_role.role_code IN (
                            'branch_admin', 'pastor', 'deacon',
                            'group_leader', 'event_manager'
                       )
                )
           )
    );
$function$;

REVOKE ALL ON FUNCTION private.can_manage_branch_collaboration(uuid, uuid)
FROM PUBLIC, anon, authenticated, service_role;

-- A response must come from a real, eligible leader of the invited branch.
-- An Organization Owner can view/manage the organization, but cannot accept an
-- invitation on behalf of a branch whose leaders have not responded.
CREATE OR REPLACE FUNCTION private.can_respond_to_branch_collaboration(
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM public.profiles AS actor
          JOIN public.organization_memberships AS organization_membership
            ON organization_membership.organization_id = p_organization_id
           AND organization_membership.user_id = actor.id
          JOIN public.church_organizations AS organization
            ON organization.id = p_organization_id
          JOIN public.church_organization_branches AS branch
            ON branch.organization_id = p_organization_id
           AND branch.church_id = p_church_id
          JOIN public.branch_memberships AS branch_membership
            ON branch_membership.organization_id = p_organization_id
           AND branch_membership.church_id = p_church_id
           AND branch_membership.user_id = actor.id
          JOIN public.branch_role_assignments AS branch_role
            ON branch_role.organization_id = p_organization_id
           AND branch_role.church_id = p_church_id
           AND branch_role.user_id = actor.id
         WHERE actor.id = auth.uid()
           AND actor.status = 'active'
           AND COALESCE(actor.is_blocked, false) IS FALSE
           AND organization.status = 'active'
           AND branch.branch_status = 'approved'
           AND organization_membership.membership_status = 'active'
           AND organization_membership.profile_status_snapshot = 'active'
           AND organization_membership.profile_is_blocked_snapshot IS FALSE
           AND branch_membership.membership_status = 'active'
           AND branch_membership.is_approved IS TRUE
           AND branch_membership.profile_status_snapshot = 'active'
           AND branch_membership.profile_is_blocked_snapshot IS FALSE
           AND branch_role.assignment_status = 'active'
           AND branch_role.revoked_at IS NULL
           AND branch_role.role_code IN (
                'branch_admin', 'pastor', 'deacon',
                'group_leader', 'event_manager'
           )
    );
$function$;

REVOKE ALL ON FUNCTION private.can_respond_to_branch_collaboration(uuid, uuid)
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_my_branch_collaboration(
    p_organization_id uuid,
    p_origin_church_id uuid,
    p_title text,
    p_summary text,
    p_category text,
    p_partner_church_ids uuid[],
    p_starts_at timestamptz DEFAULT NULL,
    p_ends_at timestamptz DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_partner_count integer;
    v_valid_partner_count integer;
    v_collaboration_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to propose a branch collaboration.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL
       OR p_origin_church_id IS NULL
       OR p_partner_church_ids IS NULL
       OR pg_catalog.cardinality(p_partner_church_ids) NOT BETWEEN 1 AND 19 THEN
        RAISE EXCEPTION 'Choose one host branch and between 1 and 19 partner branches.'
            USING ERRCODE = '22023';
    END IF;

    IF p_title IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_title)) NOT BETWEEN 5 AND 120
       OR p_summary IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_summary)) NOT BETWEEN 10 AND 2000 THEN
        RAISE EXCEPTION 'Enter a title of 5–120 characters and a summary of 10–2,000 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF p_category IS NULL OR p_category NOT IN (
        'joint_worship', 'outreach', 'training',
        'ministry_program', 'resource_sharing'
    ) THEN
        RAISE EXCEPTION 'Choose a supported collaboration category.'
            USING ERRCODE = '22023';
    END IF;

    IF p_starts_at IS NOT NULL
       AND p_ends_at IS NOT NULL
       AND p_ends_at <= p_starts_at THEN
        RAISE EXCEPTION 'The collaboration end must be after its start.'
            USING ERRCODE = '22023';
    END IF;

    IF p_origin_church_id = ANY(p_partner_church_ids)
       OR (
            SELECT pg_catalog.count(DISTINCT partner_id)
              FROM pg_catalog.unnest(p_partner_church_ids) AS partners(partner_id)
          ) <> pg_catalog.cardinality(p_partner_church_ids) THEN
        RAISE EXCEPTION 'The host branch cannot be invited as a partner, and partner branches must be unique.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id = p_organization_id
       AND organization.status = 'active'
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This organization is not available for collaboration.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM branch.church_id
      FROM public.church_organization_branches AS branch
     WHERE branch.organization_id = p_organization_id
       AND branch.church_id = p_origin_church_id
       AND branch.branch_status = 'approved'
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.can_manage_branch_collaboration(
            p_organization_id, p_origin_church_id
       ) THEN
        RAISE EXCEPTION 'You do not have permission to propose collaboration from this approved branch.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM branch.church_id
      FROM public.church_organization_branches AS branch
     WHERE branch.organization_id = p_organization_id
       AND branch.church_id = ANY(p_partner_church_ids)
       AND branch.branch_status = 'approved'
     ORDER BY branch.church_id
     FOR UPDATE;

    SELECT pg_catalog.count(*)
      INTO v_valid_partner_count
      FROM public.church_organization_branches AS branch
     WHERE branch.organization_id = p_organization_id
       AND branch.church_id = ANY(p_partner_church_ids)
       AND branch.branch_status = 'approved';

    v_partner_count := pg_catalog.cardinality(p_partner_church_ids);

    IF v_valid_partner_count <> v_partner_count THEN
        RAISE EXCEPTION 'Every partner must be an approved branch in the same organization.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.organization_branch_collaborations (
        organization_id,
        origin_church_id,
        title,
        summary,
        category,
        status,
        starts_at,
        ends_at,
        created_by
    )
    VALUES (
        p_organization_id,
        p_origin_church_id,
        pg_catalog.btrim(p_title),
        pg_catalog.btrim(p_summary),
        p_category,
        'pending',
        p_starts_at,
        p_ends_at,
        v_actor_id
    )
    RETURNING id INTO v_collaboration_id;

    INSERT INTO private.organization_branch_collaboration_participants (
        collaboration_id,
        organization_id,
        church_id,
        participant_role,
        response_status,
        invited_by,
        responded_by,
        responded_at
    )
    VALUES (
        v_collaboration_id,
        p_organization_id,
        p_origin_church_id,
        'host',
        'accepted',
        v_actor_id,
        v_actor_id,
        pg_catalog.statement_timestamp()
    );

    INSERT INTO private.organization_branch_collaboration_participants (
        collaboration_id,
        organization_id,
        church_id,
        participant_role,
        response_status,
        invited_by
    )
    SELECT
        v_collaboration_id,
        p_organization_id,
        branch.church_id,
        'partner',
        'pending',
        v_actor_id
    FROM public.church_organization_branches AS branch
    WHERE branch.organization_id = p_organization_id
      AND branch.church_id = ANY(p_partner_church_ids)
      AND branch.branch_status = 'approved';

    INSERT INTO private.organization_audit_log (
        organization_id,
        branch_church_id,
        actor_user_id,
        action,
        details
    )
    VALUES (
        p_organization_id,
        p_origin_church_id,
        v_actor_id,
        'branch_collaboration_created',
        pg_catalog.jsonb_build_object(
            'collaboration_id', v_collaboration_id,
            'category', p_category,
            'partner_count', v_partner_count
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'pending',
        'collaboration_id', v_collaboration_id,
        'partner_count', v_partner_count
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_branch_collaborations(
    p_organization_id uuid,
    p_limit integer DEFAULT 50
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to review branch collaborations.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'Choose an organization and a list size between 1 and 100.'
            USING ERRCODE = '22023';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(result_row.payload ORDER BY result_row.created_at DESC, result_row.collaboration_id DESC),
        '[]'::jsonb
    )
      INTO v_result
      FROM (
        SELECT
            collaboration.id AS collaboration_id,
            collaboration.created_at,
            pg_catalog.jsonb_build_object(
                'collaboration_id', collaboration.id,
                'origin_church_id', collaboration.origin_church_id,
                'origin_branch_name', origin_church.name,
                'title', collaboration.title,
                'summary', collaboration.summary,
                'category', collaboration.category,
                'status', collaboration.status,
                'starts_at', collaboration.starts_at,
                'ends_at', collaboration.ends_at,
                'created_at', collaboration.created_at,
                'participants', (
                    SELECT COALESCE(
                        pg_catalog.jsonb_agg(
                            pg_catalog.jsonb_build_object(
                                'church_id', participant.church_id,
                                'branch_name', participant_church.name,
                                'participant_role', participant.participant_role,
                                'response_status', participant.response_status,
                                'invited_at', participant.invited_at,
                                'responded_at', participant.responded_at
                            )
                            ORDER BY participant.participant_role, participant_church.name
                        ),
                        '[]'::jsonb
                    )
                    FROM private.organization_branch_collaboration_participants AS participant
                    JOIN public.churches AS participant_church
                      ON participant_church.id = participant.church_id
                    WHERE participant.collaboration_id = collaboration.id
                )
            ) AS payload
        FROM private.organization_branch_collaborations AS collaboration
        JOIN public.churches AS origin_church
          ON origin_church.id = collaboration.origin_church_id
        WHERE collaboration.organization_id = p_organization_id
          AND EXISTS (
              SELECT 1
                FROM private.organization_branch_collaboration_participants AS visible_participant
               WHERE visible_participant.collaboration_id = collaboration.id
                 AND private.can_manage_branch_collaboration(
                     collaboration.organization_id,
                     visible_participant.church_id
                 )
          )
        ORDER BY collaboration.created_at DESC, collaboration.id DESC
        LIMIT p_limit
      ) AS result_row;

    RETURN COALESCE(v_result, '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION public.respond_to_my_branch_collaboration(
    p_collaboration_id uuid,
    p_church_id uuid,
    p_decision text,
    p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_status text;
    v_participant_status text;
    v_new_status text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to respond to a branch collaboration.'
            USING ERRCODE = '42501';
    END IF;

    IF p_collaboration_id IS NULL
       OR p_church_id IS NULL
       OR p_decision IS NULL
       OR p_decision NOT IN ('accept', 'decline') THEN
        RAISE EXCEPTION 'Choose a collaboration, your branch and an accept or decline decision.'
            USING ERRCODE = '22023';
    END IF;

    IF p_reason IS NOT NULL
       AND pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A response reason must contain 10–500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT collaboration.organization_id
      INTO v_organization_id
      FROM private.organization_branch_collaborations AS collaboration
     WHERE collaboration.id = p_collaboration_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This collaboration is not available.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id = v_organization_id
       AND organization.status = 'active'
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This organization is not available for collaboration.'
            USING ERRCODE = '42501';
    END IF;

    SELECT collaboration.status
      INTO v_status
      FROM private.organization_branch_collaborations AS collaboration
     WHERE collaboration.id = p_collaboration_id
       AND collaboration.organization_id = v_organization_id
     FOR UPDATE;

    IF NOT FOUND OR v_status NOT IN ('pending', 'active') THEN
        RAISE EXCEPTION 'This collaboration is no longer accepting responses.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.can_respond_to_branch_collaboration(v_organization_id, p_church_id) THEN
        RAISE EXCEPTION 'You do not have permission to respond for this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT participant.response_status
      INTO v_participant_status
      FROM private.organization_branch_collaboration_participants AS participant
     WHERE participant.collaboration_id = p_collaboration_id
       AND participant.organization_id = v_organization_id
       AND participant.church_id = p_church_id
       AND participant.participant_role = 'partner'
     FOR UPDATE;

    IF NOT FOUND OR v_participant_status <> 'pending' THEN
        RAISE EXCEPTION 'This branch has no pending invitation for the selected collaboration.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.organization_branch_collaboration_participants
       SET response_status = CASE WHEN p_decision = 'accept' THEN 'accepted' ELSE 'declined' END,
           responded_by = v_actor_id,
           response_reason = NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), ''),
           responded_at = pg_catalog.statement_timestamp()
     WHERE collaboration_id = p_collaboration_id
       AND organization_id = v_organization_id
       AND church_id = p_church_id
       AND participant_role = 'partner';

    IF p_decision = 'accept' THEN
        v_new_status := 'active';
    ELSIF EXISTS (
        SELECT 1
          FROM private.organization_branch_collaboration_participants AS participant
         WHERE participant.collaboration_id = p_collaboration_id
           AND participant.participant_role = 'partner'
           AND participant.response_status = 'accepted'
    ) THEN
        v_new_status := 'active';
    ELSIF EXISTS (
        SELECT 1
          FROM private.organization_branch_collaboration_participants AS participant
         WHERE participant.collaboration_id = p_collaboration_id
           AND participant.participant_role = 'partner'
           AND participant.response_status = 'pending'
    ) THEN
        v_new_status := 'pending';
    ELSE
        v_new_status := 'declined';
    END IF;

    UPDATE private.organization_branch_collaborations
       SET status = v_new_status,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_collaboration_id;

    INSERT INTO private.organization_audit_log (
        organization_id,
        branch_church_id,
        actor_user_id,
        action,
        details
    )
    VALUES (
        v_organization_id,
        p_church_id,
        v_actor_id,
        CASE WHEN p_decision = 'accept'
             THEN 'branch_collaboration_partner_accepted'
             ELSE 'branch_collaboration_partner_declined'
        END,
        pg_catalog.jsonb_build_object(
            'collaboration_id', p_collaboration_id,
            'decision', p_decision
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', p_decision || 'ed',
        'collaboration_status', v_new_status
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.finish_my_branch_collaboration(
    p_collaboration_id uuid,
    p_action text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_origin_church_id uuid;
    v_status text;
    v_new_status text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to update a branch collaboration.'
            USING ERRCODE = '42501';
    END IF;

    IF p_collaboration_id IS NULL
       OR p_action IS NULL
       OR p_action NOT IN ('complete', 'cancel')
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Choose a collaboration action and enter a reason between 10 and 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT collaboration.organization_id, collaboration.origin_church_id
      INTO v_organization_id, v_origin_church_id
      FROM private.organization_branch_collaborations AS collaboration
     WHERE collaboration.id = p_collaboration_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This collaboration is not available.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id = v_organization_id
       AND organization.status = 'active'
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.can_manage_branch_collaboration(v_organization_id, v_origin_church_id) THEN
        RAISE EXCEPTION 'You do not have permission to close this collaboration.'
            USING ERRCODE = '42501';
    END IF;

    SELECT collaboration.status
      INTO v_status
      FROM private.organization_branch_collaborations AS collaboration
     WHERE collaboration.id = p_collaboration_id
       AND collaboration.organization_id = v_organization_id
     FOR UPDATE;

    IF NOT FOUND OR v_status NOT IN ('pending', 'active') THEN
        RAISE EXCEPTION 'This collaboration is already closed.'
            USING ERRCODE = '42501';
    END IF;

    IF p_action = 'complete' AND v_status <> 'active' THEN
        RAISE EXCEPTION 'Only an accepted, active collaboration can be completed.'
            USING ERRCODE = '22023';
    END IF;

    v_new_status := CASE WHEN p_action = 'complete' THEN 'completed' ELSE 'cancelled' END;

    UPDATE private.organization_branch_collaborations
       SET status = v_new_status,
           terminal_reason = pg_catalog.btrim(p_reason),
           completed_at = CASE WHEN p_action = 'complete' THEN pg_catalog.statement_timestamp() ELSE NULL END,
           cancelled_at = CASE WHEN p_action = 'cancel' THEN pg_catalog.statement_timestamp() ELSE NULL END,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_collaboration_id;

    UPDATE private.organization_branch_collaboration_participants
       SET response_status = 'withdrawn'
     WHERE collaboration_id = p_collaboration_id
       AND participant_role = 'partner'
       AND response_status = 'pending';

    INSERT INTO private.organization_audit_log (
        organization_id,
        branch_church_id,
        actor_user_id,
        action,
        details
    )
    VALUES (
        v_organization_id,
        v_origin_church_id,
        v_actor_id,
        CASE WHEN p_action = 'complete'
             THEN 'branch_collaboration_completed'
             ELSE 'branch_collaboration_cancelled'
        END,
        pg_catalog.jsonb_build_object(
            'collaboration_id', p_collaboration_id,
            'reason', pg_catalog.btrim(p_reason)
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', v_new_status,
        'collaboration_id', p_collaboration_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_branch_collaboration_options()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_options jsonb;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to review branch collaboration access.'
            USING ERRCODE = '42501';
    END IF;

    WITH eligible_organizations AS (
        SELECT organization.id AS organization_id, organization.name
          FROM public.church_organizations AS organization
         WHERE organization.status = 'active'
           -- A collaboration workspace requires at least two approved
           -- branches. A single-branch church keeps its existing experience.
           AND (
               SELECT pg_catalog.count(*)
               FROM public.church_organization_branches AS approved_branch
               WHERE approved_branch.organization_id = organization.id
                 AND approved_branch.branch_status = 'approved'
           ) >= 2
           AND EXISTS (
                SELECT 1
                  FROM public.church_organization_branches AS branch
                 WHERE branch.organization_id = organization.id
                   AND branch.branch_status = 'approved'
                   AND private.can_manage_branch_collaboration(
                        organization.id, branch.church_id
                   )
           )
    ),
    branch_directory AS (
        SELECT
            eligible.organization_id,
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'church_id', branch.church_id,
                    'branch_name', church.name,
                    'can_host', private.can_manage_branch_collaboration(
                        branch.organization_id, branch.church_id
                    ),
                    'can_respond', private.can_respond_to_branch_collaboration(
                        branch.organization_id, branch.church_id
                    )
                )
                ORDER BY church.name, branch.church_id
            ) AS branches
        FROM eligible_organizations AS eligible
        JOIN public.church_organization_branches AS branch
          ON branch.organization_id = eligible.organization_id
         AND branch.branch_status = 'approved'
        JOIN public.churches AS church
          ON church.id = branch.church_id
        GROUP BY eligible.organization_id
    )
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'organization_id', eligible.organization_id,
                'organization_name', eligible.name,
                'branches', directory.branches
            )
            ORDER BY eligible.name, eligible.organization_id
        ),
        '[]'::jsonb
    )
      INTO v_options
      FROM eligible_organizations AS eligible
      JOIN branch_directory AS directory
        ON directory.organization_id = eligible.organization_id;

    RETURN v_options;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_my_branch_collaboration(
    uuid, uuid, text, text, text, uuid[], timestamptz, timestamptz
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.list_my_branch_collaborations(uuid, integer)
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.respond_to_my_branch_collaboration(uuid, uuid, text, text)
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.finish_my_branch_collaboration(uuid, text, text)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.list_my_branch_collaboration_options()
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_branch_collaboration(
    uuid, uuid, text, text, text, uuid[], timestamptz, timestamptz
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_branch_collaborations(uuid, integer)
TO authenticated;
GRANT EXECUTE ON FUNCTION public.respond_to_my_branch_collaboration(uuid, uuid, text, text)
TO authenticated;
GRANT EXECUTE ON FUNCTION public.finish_my_branch_collaboration(uuid, text, text)
TO authenticated;

GRANT EXECUTE ON FUNCTION public.list_my_branch_collaboration_options()
TO authenticated;

COMMENT ON TABLE private.organization_branch_collaborations IS
'Private metadata-only workspace for cross-branch ministry collaboration proposals. No member, finance, donation or Pastoral Care records.';
COMMENT ON TABLE private.organization_branch_collaboration_participants IS
'Private per-branch participation and response state for an organization collaboration.';

COMMIT;
