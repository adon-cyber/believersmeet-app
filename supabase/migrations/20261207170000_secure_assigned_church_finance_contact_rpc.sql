-- Secure event-related Finance contact resolution and narrowly scoped cross-church
-- Finance messaging. General direct messages remain subject to the existing
-- same-church authorization. No event, payment, ticket or accounting records are changed.

BEGIN;

-- Financial assignments must also grant the Finance inbox and same-church
-- Finance-department messaging. This remains separate from ordinary chat.
CREATE OR REPLACE FUNCTION public.can_access_church_finance_inbox()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT
        auth.uid() IS NOT NULL
        AND EXISTS (
            SELECT 1
              FROM public.profiles AS p
              INNER JOIN public.churches AS ch ON ch.id = p.church_id
             WHERE p.id = auth.uid()
               AND p.status = 'active'
               AND COALESCE(p.is_blocked, false) = false
               AND ch.status = 'approved'
               AND (
                    p.role IN ('finance', 'church_admin')
                    OR EXISTS (
                        SELECT 1
                          FROM public.church_financial_user_roles AS ur
                          INNER JOIN public.church_financial_roles AS r
                            ON r.id = ur.role_id
                         WHERE ur.church_id = p.church_id
                           AND ur.user_id = p.id
                           AND ur.revoked_at IS NULL
                           AND r.is_active IS TRUE
                           AND r.role_code IN (
                               'finance_administrator',
                               'treasurer',
                               'accountant',
                               'financial_approver'
                           )
                    )
               )
        );
$function$;

CREATE OR REPLACE FUNCTION public.can_access_finance_message(
    p_sender_id UUID,
    p_receiver_id UUID,
    p_legacy_recipient_id UUID
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT
        auth.uid() IS NOT NULL
        AND p_sender_id IS NOT NULL
        AND p_receiver_id IS NOT NULL
        AND p_sender_id <> p_receiver_id
        AND auth.uid() IN (p_sender_id, p_receiver_id)
        AND (
            p_legacy_recipient_id IS NULL
            OR p_legacy_recipient_id = p_receiver_id
        )
        AND EXISTS (
            SELECT 1
              FROM public.profiles AS sender
              INNER JOIN public.churches AS sender_church
                ON sender_church.id = sender.church_id
              INNER JOIN public.profiles AS receiver
                ON receiver.id = p_receiver_id
              INNER JOIN public.churches AS receiver_church
                ON receiver_church.id = receiver.church_id
             WHERE sender.id = p_sender_id
               AND sender.status = 'active'
               AND COALESCE(sender.is_blocked, false) = false
               AND sender_church.status = 'approved'
               AND receiver.status = 'active'
               AND COALESCE(receiver.is_blocked, false) = false
               AND receiver_church.status = 'approved'
               AND sender.church_id = receiver.church_id
               AND (
                    sender.role IN ('finance', 'church_admin')
                    OR receiver.role IN ('finance', 'church_admin')
                    OR EXISTS (
                        SELECT 1
                          FROM public.church_financial_user_roles AS ur
                          INNER JOIN public.church_financial_roles AS r
                            ON r.id = ur.role_id
                         WHERE ur.church_id = sender.church_id
                           AND ur.user_id IN (sender.id, receiver.id)
                           AND ur.revoked_at IS NULL
                           AND r.is_active IS TRUE
                           AND r.role_code IN (
                               'finance_administrator',
                               'treasurer',
                               'accountant',
                               'financial_approver'
                           )
                    )
               )
               AND NOT EXISTS (
                    SELECT 1
                      FROM public.blocks AS b
                     WHERE (b.blocker_id = p_sender_id AND b.blocked_id = p_receiver_id)
                        OR (b.blocker_id = p_receiver_id AND b.blocked_id = p_sender_id)
               )
        );
$function$;

-- A member's default Finance contact remains an assigned officer of their own church.
CREATE OR REPLACE FUNCTION public.get_assigned_church_finance_contact()
RETURNS TABLE (id UUID, full_name TEXT)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    WITH actor AS (
        SELECT p.id, p.church_id
          FROM public.profiles AS p
          INNER JOIN public.churches AS c ON c.id = p.church_id
         WHERE p.id = auth.uid()
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) = false
           AND c.status = 'approved'
    ),
    candidates AS (
        SELECT contact.id, contact.full_name,
               CASE r.role_code
                   WHEN 'finance_administrator' THEN 1
                   WHEN 'treasurer' THEN 2
                   WHEN 'accountant' THEN 3
                   WHEN 'financial_approver' THEN 4
                   ELSE 99
               END AS contact_priority,
               ur.granted_at
          FROM actor
          INNER JOIN public.church_financial_user_roles AS ur
            ON ur.church_id = actor.church_id AND ur.revoked_at IS NULL
          INNER JOIN public.church_financial_roles AS r
            ON r.id = ur.role_id AND r.is_active IS TRUE
          INNER JOIN public.profiles AS contact
            ON contact.id = ur.user_id AND contact.church_id = actor.church_id
         WHERE r.role_code IN ('finance_administrator', 'treasurer', 'accountant', 'financial_approver')
           AND contact.status = 'active'
           AND COALESCE(contact.is_blocked, false) = false
           AND public.can_access_finance_message(actor.id, contact.id, contact.id)
    )
    SELECT candidates.id, candidates.full_name
      FROM candidates
     ORDER BY candidates.contact_priority, candidates.granted_at, candidates.id
     LIMIT 1;
$function$;

-- This permission is used only by Finance-department message policies.
-- It allows a buyer to contact the assigned Finance Officer for a paid event
-- they can view (including a cross-church invitation), or for which they already
-- have a ticket order. It does not grant general cross-church direct messaging.
CREATE OR REPLACE FUNCTION public.can_access_event_finance_message(
    p_sender_id UUID,
    p_receiver_id UUID,
    p_legacy_recipient_id UUID
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT
        auth.uid() IS NOT NULL
        AND p_sender_id IS NOT NULL
        AND p_receiver_id IS NOT NULL
        AND p_sender_id <> p_receiver_id
        AND auth.uid() IN (p_sender_id, p_receiver_id)
        AND (p_legacy_recipient_id IS NULL OR p_legacy_recipient_id = p_receiver_id)
        AND EXISTS (
            SELECT 1
              FROM public.profiles AS sender
              INNER JOIN public.profiles AS receiver ON receiver.id = p_receiver_id
             WHERE sender.id = p_sender_id
               AND sender.status = 'active'
               AND COALESCE(sender.is_blocked, false) = false
               AND receiver.status = 'active'
               AND COALESCE(receiver.is_blocked, false) = false
               AND NOT EXISTS (
                    SELECT 1
                      FROM public.blocks AS b
                     WHERE (b.blocker_id = p_sender_id AND b.blocked_id = p_receiver_id)
                        OR (b.blocker_id = p_receiver_id AND b.blocked_id = p_sender_id)
               )
               AND (
                    -- Buyer is the sender; the receiver is an assigned officer
                    -- of the paid event's revenue-recipient church.
                    EXISTS (
                        SELECT 1
                          FROM public.events AS e
                          INNER JOIN public.churches AS finance_church
                            ON finance_church.id = e.church_id
                           AND finance_church.status = 'approved'
                         WHERE e.church_id = receiver.church_id
                           AND e.pricing_type = 'paid'
                           AND e.ticket_price IS NOT NULL
                           AND e.ticket_price > 0
                           AND EXISTS (
                                SELECT 1
                                  FROM public.church_financial_user_roles AS ur
                                  INNER JOIN public.church_financial_roles AS r
                                    ON r.id = ur.role_id AND r.is_active IS TRUE
                                 WHERE ur.church_id = e.church_id
                                   AND ur.user_id = receiver.id
                                   AND ur.revoked_at IS NULL
                                   AND r.role_code IN ('finance_administrator', 'treasurer', 'accountant', 'financial_approver')
                           )
                           AND (
                                (
                                    sender.church_id IS NOT NULL
                                    AND EXISTS (
                                        SELECT 1 FROM public.churches AS buyer_church
                                         WHERE buyer_church.id = sender.church_id
                                           AND buyer_church.status = 'approved'
                                    )
                                    AND (
                                        e.church_id = sender.church_id
                                        OR e.host_church_id = sender.church_id
                                        OR e.invited_church_ids @> ARRAY[sender.church_id]
                                    )
                                )
                                OR EXISTS (
                                    SELECT 1
                                      FROM public.event_invitations AS ei
                                     WHERE ei.event_id = e.id
                                       AND ei.member_id = sender.id
                                       AND ei.status = 'invited'
                                )
                                OR EXISTS (
                                    SELECT 1
                                      FROM public.event_ticket_orders AS o
                                     WHERE o.event_id = e.id
                                       AND o.buyer_user_id = sender.id
                                       AND o.payment_status IN ('PENDING', 'COMPLETED', 'FAILED', 'REVERSED')
                                )
                           )
                    )
                    OR
                    -- Finance Officer is the sender; the receiver is the buyer.
                    EXISTS (
                        SELECT 1
                          FROM public.events AS e
                          INNER JOIN public.churches AS finance_church
                            ON finance_church.id = e.church_id
                           AND finance_church.status = 'approved'
                         WHERE e.church_id = sender.church_id
                           AND e.pricing_type = 'paid'
                           AND e.ticket_price IS NOT NULL
                           AND e.ticket_price > 0
                           AND EXISTS (
                                SELECT 1
                                  FROM public.church_financial_user_roles AS ur
                                  INNER JOIN public.church_financial_roles AS r
                                    ON r.id = ur.role_id AND r.is_active IS TRUE
                                 WHERE ur.church_id = e.church_id
                                   AND ur.user_id = sender.id
                                   AND ur.revoked_at IS NULL
                                   AND r.role_code IN ('finance_administrator', 'treasurer', 'accountant', 'financial_approver')
                           )
                           AND (
                                (
                                    receiver.church_id IS NOT NULL
                                    AND EXISTS (
                                        SELECT 1 FROM public.churches AS buyer_church
                                         WHERE buyer_church.id = receiver.church_id
                                           AND buyer_church.status = 'approved'
                                    )
                                    AND (
                                        e.church_id = receiver.church_id
                                        OR e.host_church_id = receiver.church_id
                                        OR e.invited_church_ids @> ARRAY[receiver.church_id]
                                    )
                                )
                                OR EXISTS (
                                    SELECT 1
                                      FROM public.event_invitations AS ei
                                     WHERE ei.event_id = e.id
                                       AND ei.member_id = receiver.id
                                       AND ei.status = 'invited'
                                )
                                OR EXISTS (
                                    SELECT 1
                                      FROM public.event_ticket_orders AS o
                                     WHERE o.event_id = e.id
                                       AND o.buyer_user_id = receiver.id
                                       AND o.payment_status IN ('PENDING', 'COMPLETED', 'FAILED', 'REVERSED')
                                )
                           )
                    )
               )
        );
$function$;

-- Resolve the Finance contact for a paid event the signed-in member may view.
CREATE OR REPLACE FUNCTION public.get_event_finance_contact(p_event_id UUID)
RETURNS TABLE (id UUID, full_name TEXT)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    WITH actor AS (
        SELECT p.id
          FROM public.profiles AS p
         WHERE p.id = auth.uid()
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) = false
    ),
    target_event AS (
        SELECT e.id, e.church_id
          FROM public.events AS e
          CROSS JOIN actor
         WHERE e.id = p_event_id
           AND e.pricing_type = 'paid'
           AND e.ticket_price IS NOT NULL
           AND e.ticket_price > 0
           AND e.church_id IS NOT NULL
           AND public.can_view_event(e.id)
    ),
    candidates AS (
        SELECT contact.id, contact.full_name,
               CASE r.role_code
                   WHEN 'finance_administrator' THEN 1
                   WHEN 'treasurer' THEN 2
                   WHEN 'accountant' THEN 3
                   WHEN 'financial_approver' THEN 4
                   ELSE 99
               END AS contact_priority,
               ur.granted_at
          FROM actor
          CROSS JOIN target_event AS e
          INNER JOIN public.churches AS c
            ON c.id = e.church_id AND c.status = 'approved'
          INNER JOIN public.church_financial_user_roles AS ur
            ON ur.church_id = e.church_id AND ur.revoked_at IS NULL
          INNER JOIN public.church_financial_roles AS r
            ON r.id = ur.role_id AND r.is_active IS TRUE
          INNER JOIN public.profiles AS contact
            ON contact.id = ur.user_id AND contact.church_id = e.church_id
         WHERE r.role_code IN ('finance_administrator', 'treasurer', 'accountant', 'financial_approver')
           AND contact.status = 'active'
           AND COALESCE(contact.is_blocked, false) = false
           AND public.can_access_event_finance_message(actor.id, contact.id, contact.id)
    )
    SELECT candidates.id, candidates.full_name
      FROM candidates
     ORDER BY candidates.contact_priority, candidates.granted_at, candidates.id
     LIMIT 1;
$function$;

-- Resolve the receiving church's Finance contact from the buyer's own ticket order.
-- This works even when the member belongs to an invited/host church different from
-- the church receiving the ticket revenue.
CREATE OR REPLACE FUNCTION public.get_event_ticket_finance_contact(p_merchant_reference TEXT)
RETURNS TABLE (id UUID, full_name TEXT)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    WITH actor AS (
        SELECT p.id, o.church_id AS order_church_id
          FROM public.profiles AS p
          INNER JOIN public.event_ticket_orders AS o ON o.buyer_user_id = p.id
         WHERE p.id = auth.uid()
           AND o.merchant_reference = NULLIF(pg_catalog.btrim(p_merchant_reference), '')
           AND o.merchant_reference ~* '^BM-TICKET-[0-9a-f-]{36}$'
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) = false
    ),
    candidates AS (
        SELECT contact.id, contact.full_name,
               CASE r.role_code
                   WHEN 'finance_administrator' THEN 1
                   WHEN 'treasurer' THEN 2
                   WHEN 'accountant' THEN 3
                   WHEN 'financial_approver' THEN 4
                   ELSE 99
               END AS contact_priority,
               ur.granted_at
          FROM actor
          INNER JOIN public.churches AS c
            ON c.id = actor.order_church_id AND c.status = 'approved'
          INNER JOIN public.church_financial_user_roles AS ur
            ON ur.church_id = actor.order_church_id AND ur.revoked_at IS NULL
          INNER JOIN public.church_financial_roles AS r
            ON r.id = ur.role_id AND r.is_active IS TRUE
          INNER JOIN public.profiles AS contact
            ON contact.id = ur.user_id AND contact.church_id = actor.order_church_id
         WHERE r.role_code IN ('finance_administrator', 'treasurer', 'accountant', 'financial_approver')
           AND contact.status = 'active'
           AND COALESCE(contact.is_blocked, false) = false
           AND public.can_access_event_finance_message(actor.id, contact.id, contact.id)
    )
    SELECT candidates.id, candidates.full_name
      FROM candidates
     ORDER BY candidates.contact_priority, candidates.granted_at, candidates.id
     LIMIT 1;
$function$;

-- Resolve an event Finance contact in chat even for a personally invited buyer
-- who has no church-directory entry. The event-specific authorization helper
-- still validates the paid event, assigned officer, invitation/order and blocks.
CREATE OR REPLACE FUNCTION public.get_chat_contact(p_user_id UUID)
RETURNS TABLE (
    id UUID,
    full_name TEXT,
    church_id UUID,
    is_verified BOOLEAN,
    avatar_url TEXT,
    connection_id UUID,
    connection_status TEXT,
    connection_requester_id UUID
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT d.*
      FROM public.get_chat_directory(true) AS d
     WHERE d.id = p_user_id

    UNION ALL

    SELECT d.*
      FROM public.get_chat_directory(false) AS d
     WHERE d.id = p_user_id

    UNION ALL

    SELECT
        contact.id,
        contact.full_name,
        contact.church_id,
        contact.is_verified,
        contact.avatar_url,
        NULL::UUID AS connection_id,
        NULL::TEXT AS connection_status,
        NULL::UUID AS connection_requester_id
      FROM public.profiles AS contact
     WHERE contact.id = p_user_id
       AND public.can_access_event_finance_message(auth.uid(), contact.id, contact.id)

    LIMIT 1;
$function$;

-- Narrowly extend only Finance-department message authorization for paid-event
-- buyers and the receiving church's currently assigned financial officers.
DROP POLICY IF EXISTS direct_messages_insert_participants ON public.messages;
CREATE POLICY direct_messages_insert_participants
ON public.messages
FOR INSERT
TO authenticated
WITH CHECK (
    group_id IS NULL
    AND sender_id = (SELECT auth.uid())
    AND receiver_id IS NOT NULL
    AND sender_id <> receiver_id
    AND (recipient_id IS NULL OR recipient_id = receiver_id)
    AND NULLIF(btrim(content), '') IS NOT NULL
    AND department = ANY (ARRAY['general', 'finance']::text[])
    AND (
        (
            department = 'general'
            AND public.can_access_direct_message(sender_id, receiver_id)
        )
        OR
        (
            department = 'finance'
            AND (
                (
                    public.can_access_direct_message(sender_id, receiver_id)
                    AND public.can_access_finance_message(sender_id, receiver_id, recipient_id)
                )
                OR public.can_access_event_finance_message(sender_id, receiver_id, recipient_id)
            )
        )
    )
);

DROP POLICY IF EXISTS direct_messages_select_participants ON public.messages;
CREATE POLICY direct_messages_select_participants
ON public.messages
FOR SELECT
TO authenticated
USING (
    group_id IS NULL
    AND (
        (
            COALESCE(department, 'general') <> 'finance'
            AND public.can_access_direct_message(sender_id, receiver_id)
        )
        OR
        (
            department = 'finance'
            AND (
                (
                    public.can_access_direct_message(sender_id, receiver_id)
                    AND public.can_access_finance_message(sender_id, receiver_id, recipient_id)
                )
                OR public.can_access_event_finance_message(sender_id, receiver_id, recipient_id)
            )
        )
    )
);

DROP POLICY IF EXISTS direct_messages_update_read_status ON public.messages;
CREATE POLICY direct_messages_update_read_status
ON public.messages
FOR UPDATE
TO authenticated
USING (
    group_id IS NULL
    AND sender_id <> (SELECT auth.uid())
    AND (
        receiver_id = (SELECT auth.uid())
        OR recipient_id = (SELECT auth.uid())
    )
    AND (
        (
            COALESCE(department, 'general') <> 'finance'
            AND public.can_access_direct_message(sender_id, receiver_id)
        )
        OR
        (
            department = 'finance'
            AND (
                (
                    public.can_access_direct_message(sender_id, receiver_id)
                    AND public.can_access_finance_message(sender_id, receiver_id, recipient_id)
                )
                OR public.can_access_event_finance_message(sender_id, receiver_id, recipient_id)
            )
        )
    )
)
WITH CHECK (
    group_id IS NULL
    AND sender_id <> (SELECT auth.uid())
    AND is_read = true
    AND (
        receiver_id = (SELECT auth.uid())
        OR recipient_id = (SELECT auth.uid())
    )
    AND (
        (
            COALESCE(department, 'general') <> 'finance'
            AND public.can_access_direct_message(sender_id, receiver_id)
        )
        OR
        (
            department = 'finance'
            AND (
                (
                    public.can_access_direct_message(sender_id, receiver_id)
                    AND public.can_access_finance_message(sender_id, receiver_id, recipient_id)
                )
                OR public.can_access_event_finance_message(sender_id, receiver_id, recipient_id)
            )
        )
    )
);

-- Preserve existing Finance inbox behaviour and include validated cross-church
-- event-ticket conversations for the assigned receiving Finance Officers.
CREATE OR REPLACE FUNCTION public.get_finance_inquiries()
RETURNS TABLE (
    contact_id UUID,
    contact_full_name TEXT,
    contact_church_id UUID,
    last_message TEXT,
    last_created_at TIMESTAMPTZ
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    WITH actor AS (
        SELECT p.id, p.church_id
          FROM public.profiles AS p
          INNER JOIN public.churches AS ch ON ch.id = p.church_id
         WHERE p.id = auth.uid()
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) = false
           AND ch.status = 'approved'
           AND public.can_access_church_finance_inbox()
    ),
    candidate_messages AS (
        SELECT
            CASE
                WHEN m.sender_id = a.id
                    THEN COALESCE(m.receiver_id, m.recipient_id)
                ELSE m.sender_id
            END AS contact_id,
            m.content,
            m.created_at,
            a.church_id,
            public.can_access_event_finance_message(
                m.sender_id,
                COALESCE(m.receiver_id, m.recipient_id),
                m.recipient_id
            ) AS is_event_support
        FROM actor AS a
        INNER JOIN public.messages AS m
            ON m.sender_id = a.id
            OR m.receiver_id = a.id
            OR m.recipient_id = a.id
        WHERE m.group_id IS NULL
          AND m.department = 'finance'
          AND (
              public.can_access_finance_message(
                  m.sender_id,
                  COALESCE(m.receiver_id, m.recipient_id),
                  m.recipient_id
              )
              OR public.can_access_event_finance_message(
                  m.sender_id,
                  COALESCE(m.receiver_id, m.recipient_id),
                  m.recipient_id
              )
          )
    ),
    latest_threads AS (
        SELECT DISTINCT ON (cm.contact_id)
            cm.contact_id,
            cm.content,
            cm.created_at,
            cm.church_id,
            cm.is_event_support
        FROM candidate_messages AS cm
        WHERE cm.contact_id IS NOT NULL
        ORDER BY cm.contact_id, cm.created_at DESC NULLS LAST
    )
    SELECT
        contact.id,
        contact.full_name,
        contact.church_id,
        lt.content,
        lt.created_at
    FROM latest_threads AS lt
    INNER JOIN public.profiles AS contact ON contact.id = lt.contact_id
    WHERE contact.status = 'active'
      AND COALESCE(contact.is_blocked, false) = false
      AND (contact.church_id = lt.church_id OR lt.is_event_support)
    ORDER BY lt.created_at DESC NULLS LAST;
$function$;

REVOKE ALL ON FUNCTION public.can_access_church_finance_inbox() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_access_church_finance_inbox() TO authenticated;
REVOKE ALL ON FUNCTION public.can_access_finance_message(UUID, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_access_finance_message(UUID, UUID, UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.get_assigned_church_finance_contact() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_assigned_church_finance_contact() TO authenticated;
REVOKE ALL ON FUNCTION public.can_access_event_finance_message(UUID, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_access_event_finance_message(UUID, UUID, UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.get_event_finance_contact(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_event_finance_contact(UUID) TO authenticated;
REVOKE ALL ON FUNCTION public.get_event_ticket_finance_contact(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_finance_contact(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_finance_inquiries() TO authenticated;

COMMIT;
