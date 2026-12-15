(function () {
    'use strict';

    function escapeInvitationText(value) {
        return String(value ?? '').replace(/[&<>"']/g, (character) => ({
            '&': '&amp;',
            '<': '&lt;',
            '>': '&gt;',
            '"': '&quot;',
            "'": '&#39;'
        })[character]);
    }

    function formatEventDate(value) {
        if (!value) return 'Date to be confirmed';
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return 'Date to be confirmed';
        return new Intl.DateTimeFormat(undefined, {
            dateStyle: 'medium',
            timeStyle: 'short'
        }).format(date);
    }

    function statusMarkup(status) {
        const styles = {
            pending: 'border-amber-200 bg-amber-50 text-amber-800',
            accepted: 'border-emerald-200 bg-emerald-50 text-emerald-800',
            declined: 'border-rose-200 bg-rose-50 text-rose-800',
            withdrawn: 'border-slate-200 bg-slate-100 text-slate-600'
        };
        const labels = {
            pending: 'Awaiting your response',
            accepted: 'Accepted',
            declined: 'Declined',
            withdrawn: 'Withdrawn'
        };
        const safeStatus = styles[status] ? status : 'withdrawn';
        return '<span class="inline-flex items-center rounded-full border px-3 py-1 text-xs font-semibold ' +
            styles[safeStatus] + '">' + labels[safeStatus] + '</span>';
    }

    function buildInvitationCard(invitation, candidates, canRespond) {
        const status = invitation.status || 'pending';
        const isPending = status === 'pending';
        const coordinatorOptions = [
            '<option value="">Select event coordinator...</option>',
            ...candidates.map((candidate) =>
                '<option value="' + escapeInvitationText(candidate.profile_id) + '"' +
                (candidate.profile_id === invitation.coordinator_user_id ? ' selected' : '') + '>' +
                escapeInvitationText(candidate.full_name || 'Church member') +
                (candidate.role ? ' · ' + escapeInvitationText(candidate.role.replaceAll('_', ' ')) : '') +
                '</option>'
            )
        ].join('');

        const participation = [];
        if (invitation.expected_headcount !== null && invitation.expected_headcount !== undefined) {
            participation.push(escapeInvitationText(invitation.expected_headcount) + ' expected participants');
        }
        if (invitation.coordinator_name) {
            participation.push('Coordinator: ' + escapeInvitationText(invitation.coordinator_name));
        }

        let decisionControls = '';
        if (isPending && canRespond) {
            decisionControls = '<div class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-2">' +
                '<label class="block text-xs font-semibold text-slate-600">Event coordinator' +
                '<select data-coordinator class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900" required>' +
                coordinatorOptions + '</select></label>' +
                '<label class="block text-xs font-semibold text-slate-600">Expected participants' +
                '<input data-headcount type="number" min="1" max="50000" step="1" required placeholder="e.g. 25" class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900"></label>' +
                '</div>' +
                '<label class="mt-3 block text-xs font-semibold text-slate-600">Response note (optional)' +
                '<textarea data-response-note maxlength="2000" rows="2" placeholder="Add a note for the host church..." class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900"></textarea></label>' +
                '<div class="mt-3 flex flex-wrap gap-2">' +
                '<button type="button" data-accept-button onclick="respondToChurchEventInvitation(\'' + escapeInvitationText(invitation.invitation_id) + '\', \'accepted\')" ' +
                (candidates.length ? '' : 'disabled title="There are no active church members to assign as coordinator." ') +
                'class="rounded-lg bg-emerald-600 px-4 py-2 text-sm font-semibold text-white hover:bg-emerald-700 disabled:cursor-not-allowed disabled:opacity-50">Accept invitation</button>' +
                '<button type="button" data-decline-button onclick="respondToChurchEventInvitation(\'' + escapeInvitationText(invitation.invitation_id) + '\', \'declined\')" class="rounded-lg border border-rose-200 bg-white px-4 py-2 text-sm font-semibold text-rose-700 hover:bg-rose-50">Decline</button>' +
                '</div>';
        } else if (isPending) {
            decisionControls = '<p class="mt-4 rounded-lg border border-slate-200 bg-slate-50 px-3 py-2 text-xs text-slate-600">Read-only oversight: only an active Church Admin of the invited church can accept or decline this invitation.</p>';
        } else {
            decisionControls = '<div class="mt-3 text-xs text-slate-600">' +
                (participation.length ? participation.join(' · ') : (invitation.legacy_access ? 'Existing event access retained.' : 'No participation details recorded.')) +
                (invitation.response_note ? '<p class="mt-2 rounded-lg bg-slate-50 p-3">Your response: ' + escapeInvitationText(invitation.response_note) + '</p>' : '') +
                '</div>';
        }

        return '<article data-invitation-card="' + escapeInvitationText(invitation.invitation_id) + '" class="rounded-2xl border border-slate-200 bg-white p-4 sm:p-5 shadow-sm">' +
            '<div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">' +
            '<div class="min-w-0"><p class="text-xs font-semibold uppercase tracking-wide text-blue-700">' +
            escapeInvitationText(invitation.host_church_name || 'Partner church') + '</p>' +
            '<h4 class="mt-1 text-lg font-bold text-slate-900">' + escapeInvitationText(invitation.event_title || 'Church event') + '</h4>' +
            '<p class="mt-1 text-sm text-slate-600">' + escapeInvitationText(formatEventDate(invitation.event_date)) +
            (invitation.event_location ? ' · ' + escapeInvitationText(invitation.event_location) : '') + '</p></div>' +
            statusMarkup(status) + '</div>' +
            (invitation.invitation_note ? '<p class="mt-3 rounded-lg bg-blue-50 px-3 py-2 text-sm leading-6 text-blue-950">' + escapeInvitationText(invitation.invitation_note) + '</p>' : '') +
            decisionControls +
            '</article>';
    }

    window.loadChurchEventInvitationInbox = async function (churchId, canRespond = true) {
        const container = document.getElementById('church-event-invitation-inbox');
        if (!container) return;

        const normalizedChurchId = String(churchId || '').trim();
        if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(normalizedChurchId)) {
            container.innerHTML = '<p class="rounded-lg border border-slate-200 bg-slate-50 p-4 text-sm text-slate-600">Select an approved church to review its partner event invitations.</p>';
            return;
        }

        container.dataset.churchId = normalizedChurchId;
        container.innerHTML = '<p class="py-4 text-sm text-slate-500">Loading church invitations...</p>';
        try {
            const { data: invitations, error } = await window.sbClient.rpc(
                'get_my_church_event_invitations',
                { p_church_id: normalizedChurchId }
            );
            if (error) throw error;

            const rows = invitations || [];
            if (!rows.length) {
                container.innerHTML = '<div class="rounded-xl border border-slate-200 bg-slate-50 p-5 text-sm text-slate-600">No church event invitations have been received yet.</div>';
                return;
            }

            let candidates = [];
            if (canRespond && rows.some((invitation) => invitation.status === 'pending')) {
                const result = await window.sbClient.rpc(
                    'get_church_event_coordinator_candidates',
                    { p_church_id: normalizedChurchId }
                );
                if (result.error) throw result.error;
                candidates = result.data || [];
            }

            container.innerHTML = '<div class="space-y-4">' +
                rows.map((invitation) => buildInvitationCard(invitation, candidates, canRespond)).join('') +
                '</div>';
        } catch (error) {
            console.error('[church-event-invitations] Inbox load failed:', error);
            container.innerHTML = '<div class="rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">' +
                escapeInvitationText(error?.message || 'The invitation inbox could not be loaded.') +
                '</div>';
        }
    };

    window.respondToChurchEventInvitation = async function (invitationId, decision) {
        const container = document.getElementById('church-event-invitation-inbox');
        if (!container || !invitationId || !['accepted', 'declined'].includes(decision)) return;

        const card = Array.from(container.querySelectorAll('[data-invitation-card]'))
            .find((element) => element.dataset.invitationCard === invitationId);
        if (!card) return;

        const coordinatorId = decision === 'accepted'
            ? card.querySelector('[data-coordinator]')?.value || null
            : null;
        const rawHeadcount = decision === 'accepted'
            ? card.querySelector('[data-headcount]')?.value || ''
            : '';
        const expectedHeadcount = decision === 'accepted' ? Number(rawHeadcount) : null;
        const responseNote = card.querySelector('[data-response-note]')?.value?.trim() || null;

        if (decision === 'accepted' && !coordinatorId) {
            alert('Select an active church member as the event coordinator.');
            return;
        }
        if (decision === 'accepted' && (!Number.isInteger(expectedHeadcount) || expectedHeadcount < 1 || expectedHeadcount > 50000)) {
            alert('Enter the expected number of participants (1 to 50,000).');
            return;
        }

        const button = card.querySelector(decision === 'accepted' ? '[data-accept-button]' : '[data-decline-button]');
        const originalText = button?.textContent || '';
        if (button) {
            button.disabled = true;
            button.textContent = decision === 'accepted' ? 'Accepting...' : 'Declining...';
        }

        try {
            const { error } = await window.sbClient.rpc('respond_to_event_church_invitation', {
                p_invitation_id: invitationId,
                p_decision: decision,
                p_response_note: responseNote,
                p_coordinator_user_id: coordinatorId,
                p_expected_headcount: expectedHeadcount
            });
            if (error) throw error;

            await window.loadChurchEventInvitationInbox(container.dataset.churchId || '');
        } catch (error) {
            console.error('[church-event-invitations] Response failed:', error);
            alert('Could not save your response: ' + (error?.message || 'Unexpected error.'));
            if (button) {
                button.disabled = false;
                button.textContent = originalText;
            }
        }
    };
})();
