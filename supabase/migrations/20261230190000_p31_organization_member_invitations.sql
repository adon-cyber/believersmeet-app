-- P3.1-F: one-time Organization/Branch member invitations.
-- Invitation acceptance is bound to the verified Supabase Auth email.
-- Organization invitations create only organization membership.
-- Branch invitations create only that explicit branch membership in addition.
-- No leadership or financial role is granted by invitation acceptance.
-- Candidate only; depends on M2.3/M2.4 and P3.1-A through P3.1-D.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

CREATE TABLE private.organization_member_invitations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    church_id uuid,
    invitee_email text NOT NULL,
    invitation_token uuid NOT NULL DEFAULT gen_random_uuid(),
    status text NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'accepted', 'revoked', 'expired')),
    invited_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    expires_at timestamptz NOT NULL,
    accepted_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    accepted_at timestamptz,
    revoked_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    revoked_at timestamptz,
    revocation_reason text,
    CONSTRAINT organization_member_invitations_token_key UNIQUE (invitation_token),
    CONSTRAINT organization_member_invitations_email_format
        CHECK (
            pg_catalog.char_length(invitee_email) BETWEEN 6 AND 254
            AND invitee_email = pg_catalog.lower(pg_catalog.btrim(invitee_email))
            AND invitee_email ~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
        ),
    CONSTRAINT organization_member_invitations_scope_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches(organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT organization_member_invitations_state_shape
        CHECK (
            (status = 'accepted' AND accepted_by IS NOT NULL AND accepted_at IS NOT NULL)
            OR status <> 'accepted'
        ),
    CONSTRAINT organization_member_invitations_revocation_shape
        CHECK (
            (status = 'revoked' AND revoked_by IS NOT NULL AND revoked_at IS NOT NULL
                AND revocation_reason IS NOT NULL)
            OR status <> 'revoked'
        )
);

CREATE UNIQUE INDEX organization_member_invitations_one_pending_per_target_scope
    ON private.organization_member_invitations (
        organization_id,
        COALESCE(church_id, '00000000-0000-0000-0000-000000000000'::uuid),
        invitee_email
    )
    WHERE status = 'pending';

CREATE INDEX organization_member_invitations_org_created_idx
    ON private.organization_member_invitations (organization_id, created_at DESC, id DESC);

CREATE INDEX organization_member_invitations_pending_expiry_idx
    ON private.organization_member_invitations (expires_at)
    WHERE status = 'pending';

ALTER TABLE private.organization_member_invitations ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.organization_member_invitations FORCE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.organization_member_invitations
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_my_organization_member_invitation(
    p_organization_id uuid,
    p_invitee_email text,
    p_church_id uuid DEFAULT NULL,
    p_expires_in_hours integer DEFAULT 168
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_email text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_invitee_email, '')));
    v_organization_status text;
    v_branch_status text;
    v_actor_role text;
    v_is_owner boolean := false;
    v_is_administrator boolean := false;
    v_has_branch_admin boolean := false;
    v_invitation_id uuid;
    v_invitation_token uuid;
    v_expires_at timestamptz;
    v_invite_scope text := CASE WHEN p_church_id IS NULL THEN 'organization' ELSE 'branch' END;
    v_branch_name text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to invite a member.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL THEN
        RAISE EXCEPTION 'Choose an organization before creating an invitation.'
            USING ERRCODE = '22023';
    END IF;

    IF pg_catalog.char_length(v_email) NOT BETWEEN 6 AND 254
       OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN
        RAISE EXCEPTION 'Enter a valid email address for the invitation.'
            USING ERRCODE = '22023';
    END IF;

    IF p_expires_in_hours IS NULL OR p_expires_in_hours NOT BETWEEN 1 AND 720 THEN
        RAISE EXCEPTION 'Invitation expiry must be between 1 and 720 hours.'
            USING ERRCODE = '22023';
    END IF;

    -- Lock the organization first. All invitation create/revoke/accept routines
    -- use the same lock order to serialize scope changes and avoid duplicates.
    SELECT organization.status
      INTO v_organization_status
      FROM public.church_organizations AS organization
     WHERE organization.id = p_organization_id
     FOR UPDATE;

    IF NOT FOUND OR v_organization_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'This organization is not available for new invitations.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM profile.id
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your account is not eligible to invite organization members.'
            USING ERRCODE = '42501';
    END IF;

    SELECT EXISTS (
        SELECT 1
          FROM public.organization_memberships AS membership
          JOIN public.organization_role_assignments AS role_assignment
            ON role_assignment.organization_id = membership.organization_id
           AND role_assignment.user_id = membership.user_id
         WHERE membership.organization_id = p_organization_id
           AND membership.user_id = v_actor_id
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND role_assignment.role_code = 'owner'
           AND role_assignment.assignment_status = 'active'
           AND role_assignment.revoked_at IS NULL
    )
      INTO v_is_owner;

    IF p_church_id IS NULL THEN
        -- Organization-wide invitations are Owner-controlled. They do not
        -- create branch access or copy the inviter's organization role.
        IF NOT v_is_owner THEN
            RAISE EXCEPTION 'Only an Organization Owner can invite a member to the whole organization.'
                USING ERRCODE = '42501';
        END IF;
    ELSE
        SELECT branch.branch_status, church.name
          INTO v_branch_status, v_branch_name
          FROM public.church_organization_branches AS branch
          JOIN public.churches AS church
            ON church.id = branch.church_id
         WHERE branch.organization_id = p_organization_id
           AND branch.church_id = p_church_id
         FOR UPDATE OF branch;

        IF NOT FOUND OR v_branch_status IS DISTINCT FROM 'approved' THEN
            RAISE EXCEPTION 'Choose an approved branch belonging to this organization.'
                USING ERRCODE = '42501';
        END IF;

        SELECT EXISTS (
            SELECT 1
              FROM public.organization_memberships AS membership
              JOIN public.organization_role_assignments AS role_assignment
                ON role_assignment.organization_id = membership.organization_id
               AND role_assignment.user_id = membership.user_id
             WHERE membership.organization_id = p_organization_id
               AND membership.user_id = v_actor_id
               AND membership.membership_status = 'active'
               AND membership.profile_status_snapshot = 'active'
               AND membership.profile_is_blocked_snapshot IS FALSE
               AND role_assignment.role_code = 'administrator'
               AND role_assignment.assignment_status = 'active'
               AND role_assignment.revoked_at IS NULL
        )
          INTO v_is_administrator;

        IF NOT v_is_owner AND NOT v_is_administrator THEN
            RAISE EXCEPTION 'You do not have permission to invite members to this branch.'
                USING ERRCODE = '42501';
        END IF;

        IF NOT v_is_owner THEN
            SELECT EXISTS (
                SELECT 1
                  FROM public.branch_memberships AS branch_membership
                  JOIN public.branch_role_assignments AS branch_role
                    ON branch_role.organization_id = branch_membership.organization_id
                   AND branch_role.church_id = branch_membership.church_id
                   AND branch_role.user_id = branch_membership.user_id
                 WHERE branch_membership.organization_id = p_organization_id
                   AND branch_membership.church_id = p_church_id
                   AND branch_membership.user_id = v_actor_id
                   AND branch_membership.membership_status = 'active'
                   AND branch_membership.is_approved IS TRUE
                   AND branch_membership.profile_status_snapshot = 'active'
                   AND branch_membership.profile_is_blocked_snapshot IS FALSE
                   AND branch_role.role_code = 'branch_admin'
                   AND branch_role.assignment_status = 'active'
                   AND branch_role.revoked_at IS NULL
            )
              INTO v_has_branch_admin;

            IF NOT v_has_branch_admin THEN
                RAISE EXCEPTION 'Your Administrator role has not been delegated to invite members to this branch.'
                    USING ERRCODE = '42501';
            END IF;
        END IF;
    END IF;

    -- Mark expired duplicates first so a new one may be issued for this scope.
    UPDATE private.organization_member_invitations AS invitation
       SET status = 'expired'
     WHERE invitation.organization_id = p_organization_id
       AND invitation.church_id IS NOT DISTINCT FROM p_church_id
       AND invitation.invitee_email = v_email
       AND invitation.status = 'pending'
       AND invitation.expires_at <= pg_catalog.statement_timestamp();

    IF EXISTS (
        SELECT 1
          FROM private.organization_member_invitations AS invitation
         WHERE invitation.organization_id = p_organization_id
           AND invitation.church_id IS NOT DISTINCT FROM p_church_id
           AND invitation.invitee_email = v_email
           AND invitation.status = 'pending'
           AND invitation.expires_at > pg_catalog.statement_timestamp()
    ) THEN
        RAISE EXCEPTION 'A pending invitation already exists for this email and membership scope.'
            USING ERRCODE = '23505';
    END IF;

    v_expires_at := pg_catalog.statement_timestamp()
        + pg_catalog.make_interval(hours => p_expires_in_hours);

    INSERT INTO private.organization_member_invitations (
        organization_id,
        church_id,
        invitee_email,
        invitation_token,
        status,
        invited_by,
        expires_at
    )
    VALUES (
        p_organization_id,
        p_church_id,
        v_email,
        gen_random_uuid(),
        'pending',
        v_actor_id,
        v_expires_at
    )
    RETURNING id, invitation_token
         INTO v_invitation_id, v_invitation_token;

    INSERT INTO private.organization_audit_log (
        organization_id,
        branch_church_id,
        actor_user_id,
        target_user_id,
        action,
        details
    )
    VALUES (
        p_organization_id,
        p_church_id,
        v_actor_id,
        NULL,
        v_invite_scope || '_invitation_created',
        jsonb_build_object(
            'invitation_id', v_invitation_id,
            'scope', v_invite_scope,
            'expires_at', v_expires_at
        )
    );

    RETURN jsonb_build_object(
        'status', 'created',
        'invitation_id', v_invitation_id,
        'invitation_token', v_invitation_token,
        'scope', v_invite_scope,
        'branch_name', v_branch_name,
        'expires_at', v_expires_at
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_organization_member_invitations(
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
    v_is_owner boolean := false;
    v_is_administrator boolean := false;
    v_invitations jsonb := '[]'::jsonb;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to review member invitations.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL
       OR p_limit IS NULL
       OR p_limit NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'Choose a valid organization and a list size between 1 and 100.'
            USING ERRCODE = '22023';
    END IF;

    SELECT EXISTS (
        SELECT 1
          FROM public.profiles AS actor
          JOIN public.organization_memberships AS membership
            ON membership.user_id = actor.id
           AND membership.organization_id = p_organization_id
          JOIN public.organization_role_assignments AS role_assignment
            ON role_assignment.user_id = actor.id
           AND role_assignment.organization_id = p_organization_id
         WHERE actor.id = v_actor_id
           AND actor.status = 'active'
           AND COALESCE(actor.is_blocked, false) IS FALSE
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND role_assignment.role_code = 'owner'
           AND role_assignment.assignment_status = 'active'
           AND role_assignment.revoked_at IS NULL
    )
      INTO v_is_owner;

    SELECT EXISTS (
        SELECT 1
          FROM public.profiles AS actor
          JOIN public.organization_memberships AS membership
            ON membership.user_id = actor.id
           AND membership.organization_id = p_organization_id
          JOIN public.organization_role_assignments AS role_assignment
            ON role_assignment.user_id = actor.id
           AND role_assignment.organization_id = p_organization_id
         WHERE actor.id = v_actor_id
           AND actor.status = 'active'
           AND COALESCE(actor.is_blocked, false) IS FALSE
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND role_assignment.role_code = 'administrator'
           AND role_assignment.assignment_status = 'active'
           AND role_assignment.revoked_at IS NULL
    )
      INTO v_is_administrator;

    IF NOT v_is_owner AND NOT v_is_administrator THEN
        RAISE EXCEPTION 'You do not have permission to view member invitations for this organization.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        jsonb_agg(invitation_row.payload ORDER BY invitation_row.created_at DESC, invitation_row.invitation_id DESC),
        '[]'::jsonb
    )
      INTO v_invitations
      FROM (
        SELECT
            invitation.id AS invitation_id,
            invitation.created_at,
            jsonb_build_object(
                'invitation_id', invitation.id,
                'invitee_email', invitation.invitee_email,
                'scope', CASE WHEN invitation.church_id IS NULL THEN 'organization' ELSE 'branch' END,
                'church_id', invitation.church_id,
                'branch_name', church.name,
                'status', CASE
                    WHEN invitation.status = 'pending'
                     AND invitation.expires_at <= pg_catalog.statement_timestamp()
                    THEN 'expired'
                    ELSE invitation.status
                END,
                'inviter_name', COALESCE(
                    NULLIF(pg_catalog.btrim(inviter.display_name), ''),
                    NULLIF(pg_catalog.btrim(inviter.full_name), ''),
                    'Former or unavailable account'
                ),
                'created_at', invitation.created_at,
                'expires_at', invitation.expires_at,
                'accepted_at', invitation.accepted_at,
                'revoked_at', invitation.revoked_at,
                'revocation_reason', CASE
                    WHEN v_is_owner THEN invitation.revocation_reason
                    ELSE NULL
                END
            ) AS payload
        FROM private.organization_member_invitations AS invitation
        LEFT JOIN public.churches AS church
          ON church.id = invitation.church_id
        LEFT JOIN public.profiles AS inviter
          ON inviter.id = invitation.invited_by
        WHERE invitation.organization_id = p_organization_id
          AND (
                v_is_owner
                OR (
                    invitation.church_id IS NOT NULL
                    AND EXISTS (
                        SELECT 1
                          FROM public.branch_memberships AS branch_membership
                          JOIN public.branch_role_assignments AS branch_role
                            ON branch_role.organization_id = branch_membership.organization_id
                           AND branch_role.church_id = branch_membership.church_id
                           AND branch_role.user_id = branch_membership.user_id
                         WHERE branch_membership.organization_id = invitation.organization_id
                           AND branch_membership.church_id = invitation.church_id
                           AND branch_membership.user_id = v_actor_id
                           AND branch_membership.membership_status = 'active'
                           AND branch_membership.is_approved IS TRUE
                           AND branch_membership.profile_status_snapshot = 'active'
                           AND branch_membership.profile_is_blocked_snapshot IS FALSE
                           AND branch_role.role_code = 'branch_admin'
                           AND branch_role.assignment_status = 'active'
                           AND branch_role.revoked_at IS NULL
                    )
                )
          )
        ORDER BY invitation.created_at DESC, invitation.id DESC
        LIMIT p_limit
      ) AS invitation_row;

    RETURN v_invitations;
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_my_organization_member_invitation(
    p_invitation_id uuid,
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
    v_church_id uuid;
    v_status text;
    v_is_owner boolean := false;
    v_is_administrator boolean := false;
    v_has_branch_admin boolean := false;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to revoke a member invitation.'
            USING ERRCODE = '42501';
    END IF;

    IF p_invitation_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Choose an invitation and enter a reason between 10 and 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT invitation.organization_id
      INTO v_organization_id
      FROM private.organization_member_invitations AS invitation
     WHERE invitation.id = p_invitation_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This invitation is not available.'
            USING ERRCODE = '42501';
    END IF;

    SELECT organization.id
      INTO v_organization_id
      FROM public.church_organizations AS organization
     WHERE organization.id = v_organization_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This invitation is not available.'
            USING ERRCODE = '42501';
    END IF;

    SELECT invitation.church_id, invitation.status
      INTO v_church_id, v_status
      FROM private.organization_member_invitations AS invitation
     WHERE invitation.id = p_invitation_id
       AND invitation.organization_id = v_organization_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This invitation is not available.'
            USING ERRCODE = '42501';
    END IF;

    SELECT EXISTS (
        SELECT 1
          FROM public.profiles AS actor
          JOIN public.organization_memberships AS membership
            ON membership.user_id = actor.id
           AND membership.organization_id = v_organization_id
          JOIN public.organization_role_assignments AS role_assignment
            ON role_assignment.user_id = actor.id
           AND role_assignment.organization_id = v_organization_id
         WHERE actor.id = v_actor_id
           AND actor.status = 'active'
           AND COALESCE(actor.is_blocked, false) IS FALSE
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND role_assignment.role_code = 'owner'
           AND role_assignment.assignment_status = 'active'
           AND role_assignment.revoked_at IS NULL
    )
      INTO v_is_owner;

    IF NOT v_is_owner AND v_church_id IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1
              FROM public.profiles AS actor
              JOIN public.organization_memberships AS membership
                ON membership.user_id = actor.id
               AND membership.organization_id = v_organization_id
              JOIN public.organization_role_assignments AS org_role
                ON org_role.user_id = actor.id
               AND org_role.organization_id = v_organization_id
              JOIN public.branch_memberships AS branch_membership
                ON branch_membership.organization_id = v_organization_id
               AND branch_membership.church_id = v_church_id
               AND branch_membership.user_id = actor.id
              JOIN public.branch_role_assignments AS branch_role
                ON branch_role.organization_id = v_organization_id
               AND branch_role.church_id = v_church_id
               AND branch_role.user_id = actor.id
             WHERE actor.id = v_actor_id
               AND actor.status = 'active'
               AND COALESCE(actor.is_blocked, false) IS FALSE
               AND membership.membership_status = 'active'
               AND membership.profile_status_snapshot = 'active'
               AND membership.profile_is_blocked_snapshot IS FALSE
               AND org_role.role_code = 'administrator'
               AND org_role.assignment_status = 'active'
               AND org_role.revoked_at IS NULL
               AND branch_membership.membership_status = 'active'
               AND branch_membership.is_approved IS TRUE
               AND branch_membership.profile_status_snapshot = 'active'
               AND branch_membership.profile_is_blocked_snapshot IS FALSE
               AND branch_role.role_code = 'branch_admin'
               AND branch_role.assignment_status = 'active'
               AND branch_role.revoked_at IS NULL
        )
          INTO v_has_branch_admin;
    END IF;

    IF NOT v_is_owner AND (v_church_id IS NULL OR NOT v_has_branch_admin) THEN
        RAISE EXCEPTION 'You do not have permission to revoke this invitation.'
            USING ERRCODE = '42501';
    END IF;

    IF v_status <> 'pending' THEN
        RAISE EXCEPTION 'Only a pending invitation can be revoked.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE private.organization_member_invitations
       SET status = 'revoked',
           revoked_by = v_actor_id,
           revoked_at = pg_catalog.statement_timestamp(),
           revocation_reason = pg_catalog.btrim(p_reason)
     WHERE id = p_invitation_id;

    INSERT INTO private.organization_audit_log (
        organization_id,
        branch_church_id,
        actor_user_id,
        target_user_id,
        action,
        details
    )
    VALUES (
        v_organization_id,
        v_church_id,
        v_actor_id,
        NULL,
        CASE WHEN v_church_id IS NULL THEN 'organization_invitation_revoked' ELSE 'branch_invitation_revoked' END,
        jsonb_build_object(
            'invitation_id', p_invitation_id,
            'reason', pg_catalog.btrim(p_reason)
        )
    );

    RETURN jsonb_build_object(
        'status', 'success',
        'message', 'The invitation has been revoked.'
    );
END;
$function$;

-- Service-only signup preflight. The browser cannot enumerate invite tokens.
CREATE OR REPLACE FUNCTION public.check_organization_member_invitation_signup(
    p_invitation_token uuid,
    p_email text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM private.organization_member_invitations AS invitation
          JOIN public.church_organizations AS organization
            ON organization.id = invitation.organization_id
           AND organization.status = 'active'
          LEFT JOIN public.church_organization_branches AS branch
            ON branch.organization_id = invitation.organization_id
           AND branch.church_id = invitation.church_id
         WHERE invitation.invitation_token = p_invitation_token
           AND invitation.invitee_email = pg_catalog.lower(pg_catalog.btrim(COALESCE(p_email, '')))
           AND invitation.status = 'pending'
           AND invitation.expires_at > pg_catalog.statement_timestamp()
           AND (
                invitation.church_id IS NULL
                OR branch.branch_status = 'approved'
           )
    );
$function$;

CREATE OR REPLACE FUNCTION public.accept_my_organization_member_invitation(
    p_invitation_token uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_auth_email text;
    v_email_confirmed_at timestamptz;
    v_confirmed_at timestamptz;
    v_profile_role text;
    v_organization_id uuid;
    v_church_id uuid;
    v_invitation_id uuid;
    v_invitation_email text;
    v_invitation_status text;
    v_inviter_id uuid;
    v_expires_at timestamptz;
    v_branch_status text;
    v_membership_status text;
    v_membership_profile_status text;
    v_membership_profile_is_blocked boolean;
    v_branch_membership_status text;
    v_branch_is_approved boolean;
    v_branch_profile_status text;
    v_branch_profile_is_blocked boolean;
    v_org_membership_created boolean := false;
    v_branch_membership_created boolean := false;
    v_scope text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in with the invited email address to accept this invitation.'
            USING ERRCODE = '42501';
    END IF;

    IF p_invitation_token IS NULL THEN
        RAISE EXCEPTION 'This invitation link is incomplete.'
            USING ERRCODE = '22023';
    END IF;

    SELECT
        pg_catalog.lower(pg_catalog.btrim(auth_user.email)),
        auth_user.email_confirmed_at,
        auth_user.confirmed_at
      INTO v_auth_email, v_email_confirmed_at, v_confirmed_at
      FROM auth.users AS auth_user
     WHERE auth_user.id = v_actor_id;

    IF NOT FOUND OR v_email_confirmed_at IS NULL AND v_confirmed_at IS NULL THEN
        RAISE EXCEPTION 'Verify your email address before accepting this invitation.'
            USING ERRCODE = '42501';
    END IF;

    SELECT invitation.organization_id
      INTO v_organization_id
      FROM private.organization_member_invitations AS invitation
     WHERE invitation.invitation_token = p_invitation_token;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This invitation is invalid or no longer available.'
            USING ERRCODE = '42501';
    END IF;

    -- Lock organization before invitation row; create/revoke use the same order.
    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id = v_organization_id
     FOR UPDATE;

    SELECT
        invitation.id,
        invitation.organization_id,
        invitation.church_id,
        invitation.invitee_email,
        invitation.status,
        invitation.invited_by,
        invitation.expires_at
      INTO
        v_invitation_id,
        v_organization_id,
        v_church_id,
        v_invitation_email,
        v_invitation_status,
        v_inviter_id,
        v_expires_at
      FROM private.organization_member_invitations AS invitation
     WHERE invitation.invitation_token = p_invitation_token
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This invitation is invalid or no longer available.'
            USING ERRCODE = '42501';
    END IF;

    IF v_invitation_status = 'accepted' THEN
        IF EXISTS (
            SELECT 1
              FROM private.organization_member_invitations AS invitation
             WHERE invitation.id = v_invitation_id
               AND invitation.accepted_by = v_actor_id
        ) THEN
            RETURN jsonb_build_object(
                'status', 'already_accepted',
                'scope', CASE WHEN v_church_id IS NULL THEN 'organization' ELSE 'branch' END
            );
        END IF;
        RAISE EXCEPTION 'This invitation has already been used.'
            USING ERRCODE = '55000';
    END IF;

    IF v_invitation_status <> 'pending' THEN
        RAISE EXCEPTION 'This invitation is no longer active.'
            USING ERRCODE = '55000';
    END IF;

    IF v_expires_at <= pg_catalog.statement_timestamp() THEN
        UPDATE private.organization_member_invitations
           SET status = 'expired'
         WHERE id = v_invitation_id;

        INSERT INTO private.organization_audit_log (
            organization_id,
            branch_church_id,
            actor_user_id,
            target_user_id,
            action,
            details
        )
        VALUES (
            v_organization_id,
            v_church_id,
            v_actor_id,
            NULL,
            CASE WHEN v_church_id IS NULL THEN 'organization_invitation_expired' ELSE 'branch_invitation_expired' END,
            jsonb_build_object('invitation_id', v_invitation_id)
        );

        RETURN jsonb_build_object(
            'status', 'expired',
            'message', 'This invitation has expired. Ask the organization to send a new link.'
        );
    END IF;

    IF v_auth_email IS DISTINCT FROM v_invitation_email THEN
        RAISE EXCEPTION 'Sign in with the email address this invitation was sent to.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.church_organizations AS organization
         WHERE organization.id = v_organization_id
           AND organization.status = 'active'
    ) THEN
        RAISE EXCEPTION 'This organization is not currently accepting invitations.'
            USING ERRCODE = '55000';
    END IF;

    SELECT profile.role
      INTO v_profile_role
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your account is not eligible to accept this invitation.'
            USING ERRCODE = '42501';
    END IF;

    IF v_church_id IS NOT NULL THEN
        SELECT branch.branch_status
          INTO v_branch_status
          FROM public.church_organization_branches AS branch
         WHERE branch.organization_id = v_organization_id
           AND branch.church_id = v_church_id
         FOR SHARE;

        IF NOT FOUND OR v_branch_status IS DISTINCT FROM 'approved' THEN
            RAISE EXCEPTION 'The invited branch is no longer approved.'
                USING ERRCODE = '55000';
        END IF;
    END IF;

    SELECT membership.membership_status,
           membership.profile_status_snapshot,
           membership.profile_is_blocked_snapshot
      INTO v_membership_status,
           v_membership_profile_status,
           v_membership_profile_is_blocked
      FROM public.organization_memberships AS membership
     WHERE membership.organization_id = v_organization_id
       AND membership.user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND THEN
        INSERT INTO public.organization_memberships (
            organization_id,
            user_id,
            membership_status,
            membership_source,
            invited_by,
            joined_at,
            profile_status_snapshot,
            profile_is_blocked_snapshot
        )
        VALUES (
            v_organization_id,
            v_actor_id,
            'active',
            CASE WHEN v_church_id IS NULL THEN 'organization_invitation' ELSE 'branch_invitation' END,
            v_inviter_id,
            pg_catalog.statement_timestamp(),
            'active',
            false
        );
        v_org_membership_created := true;
    ELSIF v_membership_status IS DISTINCT FROM 'active'
       OR v_membership_profile_status IS DISTINCT FROM 'active'
       OR v_membership_profile_is_blocked IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Your existing organization membership is not active or eligible. Contact an organization administrator for assistance.'
            USING ERRCODE = '55000';
    END IF;

    IF v_church_id IS NOT NULL THEN
        SELECT branch_membership.membership_status,
               branch_membership.is_approved,
               branch_membership.profile_status_snapshot,
               branch_membership.profile_is_blocked_snapshot
          INTO v_branch_membership_status,
               v_branch_is_approved,
               v_branch_profile_status,
               v_branch_profile_is_blocked
          FROM public.branch_memberships AS branch_membership
         WHERE branch_membership.organization_id = v_organization_id
           AND branch_membership.church_id = v_church_id
           AND branch_membership.user_id = v_actor_id
         FOR UPDATE;

        IF NOT FOUND THEN
            INSERT INTO public.branch_memberships (
                organization_id,
                church_id,
                user_id,
                membership_status,
                membership_source,
                is_approved,
                is_billable_member,
                joined_at,
                profile_status_snapshot,
                profile_is_blocked_snapshot
            )
            VALUES (
                v_organization_id,
                v_church_id,
                v_actor_id,
                'active',
                'branch_invitation',
                true,
                (v_profile_role = 'member'),
                pg_catalog.statement_timestamp(),
                'active',
                false
            );
            v_branch_membership_created := true;
        ELSIF v_branch_membership_status IS DISTINCT FROM 'active'
           OR v_branch_is_approved IS DISTINCT FROM true
           OR v_branch_profile_status IS DISTINCT FROM 'active'
           OR v_branch_profile_is_blocked IS DISTINCT FROM false THEN
            RAISE EXCEPTION 'Your existing branch membership is not active, approved and eligible. Contact the branch administrator for assistance.'
                USING ERRCODE = '55000';
        END IF;
    END IF;

    UPDATE private.organization_member_invitations
       SET status = 'accepted',
           accepted_by = v_actor_id,
           accepted_at = pg_catalog.statement_timestamp()
     WHERE id = v_invitation_id
       AND status = 'pending';

    INSERT INTO private.organization_audit_log (
        organization_id,
        branch_church_id,
        actor_user_id,
        target_user_id,
        action,
        details
    )
    VALUES (
        v_organization_id,
        v_church_id,
        v_actor_id,
        v_actor_id,
        CASE WHEN v_church_id IS NULL THEN 'organization_invitation_accepted' ELSE 'branch_invitation_accepted' END,
        jsonb_build_object(
            'invitation_id', v_invitation_id,
            'organization_membership_created', v_org_membership_created,
            'branch_membership_created', v_branch_membership_created
        )
    );

    RETURN jsonb_build_object(
        'status', 'success',
        'scope', CASE WHEN v_church_id IS NULL THEN 'organization' ELSE 'branch' END,
        'organization_membership_created', v_org_membership_created,
        'branch_membership_created', v_branch_membership_created,
        'message', CASE
            WHEN v_church_id IS NULL THEN 'You have joined the organization.'
            ELSE 'You have joined the invited branch.'
        END
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.create_my_organization_member_invitation(uuid, text, uuid, integer)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_my_organization_member_invitation(uuid, text, uuid, integer)
    TO authenticated;

REVOKE ALL ON FUNCTION public.list_my_organization_member_invitations(uuid, integer)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_my_organization_member_invitations(uuid, integer)
    TO authenticated;

REVOKE ALL ON FUNCTION public.revoke_my_organization_member_invitation(uuid, text)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.revoke_my_organization_member_invitation(uuid, text)
    TO authenticated;

REVOKE ALL ON FUNCTION public.accept_my_organization_member_invitation(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_my_organization_member_invitation(uuid)
    TO authenticated;

REVOKE ALL ON FUNCTION public.check_organization_member_invitation_signup(uuid, text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.check_organization_member_invitation_signup(uuid, text)
    TO service_role;

COMMENT ON TABLE private.organization_member_invitations IS
    'Private, one-time invitation tokens for organization/branch membership. Tokens are never exposed by list RPCs; only a successful create RPC returns a token to its authorized inviter.';

COMMENT ON FUNCTION public.create_my_organization_member_invitation(uuid, text, uuid, integer) IS
    'P3.1-F secure invitation creation. Organization-wide invitations are Owner-only. Branch invitations require an Owner or an Administrator with explicit active Branch Admin delegation in the exact branch. No roles are granted by invitation.';
COMMENT ON FUNCTION public.list_my_organization_member_invitations(uuid, integer) IS
    'P3.1-F lists invitation metadata without tokens. Owners see all organization scopes; Administrators see only branches where they hold an active Branch Admin assignment.';
COMMENT ON FUNCTION public.revoke_my_organization_member_invitation(uuid, text) IS
    'P3.1-F revokes pending invitations using the same organization/branch authorization boundary and records a required reason.';
COMMENT ON FUNCTION public.accept_my_organization_member_invitation(uuid) IS
    'P3.1-F accepts a one-time invite only from a verified matching Supabase Auth email. Organization invites create only organization membership; branch invites create only the explicitly invited branch membership; no role is granted.';
COMMENT ON FUNCTION public.check_organization_member_invitation_signup(uuid, text) IS
    'P3.1-F service-role-only preflight for the existing email-OTP signup Edge Function. Does not disclose invitation details to the browser.';

COMMIT;
