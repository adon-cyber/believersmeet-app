
let adminEventsChurchScopeId = null;
let adminEventsIsSuperAdmin = false;

// Per-event state for the searchable individual invitation picker.
// The database RPC remains the authorization boundary; this state is UI-only.
const adminEventMemberSearchState = new Map();
const ADMIN_EVENT_MEMBER_SEARCH_MIN_LENGTH = 3;
const ADMIN_EVENT_MEMBER_SEARCH_LIMIT = 20;

function getAdminEventMemberSearchState(eventId) {
    if (!adminEventMemberSearchState.has(eventId)) {
        adminEventMemberSearchState.set(eventId, {
            query: '',
            selectedMemberId: null,
            selectedMemberName: '',
            selectedChurchName: '',
            results: [],
            requestVersion: 0,
            debounceTimer: null,
            status: 'idle'
        });
    }

    return adminEventMemberSearchState.get(eventId);
}

function buildAdminEventMemberResultsHtml(eventId, state) {
    if (state.status === 'searching') {
        return '<p class="text-sm text-gray-500 px-3 py-2" role="status">Searching members...</p>';
    }

    if (state.status === 'error') {
        return '<p class="text-sm text-red-600 px-3 py-2" role="alert">Member search failed. Please try again.</p>';
    }

    if (state.status === 'empty') {
        return '<p class="text-sm text-gray-500 px-3 py-2">No eligible members matched your search.</p>';
    }

    if (state.status === 'selected') {
        return '<p class="text-sm text-gray-500 px-3 py-2">Member selected. Search again to choose someone else.</p>';
    }

    if (state.query.trim().length < ADMIN_EVENT_MEMBER_SEARCH_MIN_LENGTH) {
        return '<p class="text-sm text-gray-500 px-3 py-2">Enter at least 3 characters to search across churches.</p>';
    }

    if (!Array.isArray(state.results) || state.results.length === 0) {
        return '<p class="text-sm text-gray-500 px-3 py-2">No search results yet.</p>';
    }

    return state.results.map(member => `
        <button
            type="button"
            data-event-id="${escapeHTML(eventId)}"
            data-member-id="${escapeHTML(member.id)}"
            data-member-name="${escapeHTML(member.full_name || 'Member')}"
            data-church-name="${escapeHTML(member.church_name || 'Church not listed')}"
            onclick="selectAdminEventInvitableMember(this)"
            class="w-full text-left px-3 py-2.5 hover:bg-blue-50 focus:bg-blue-50 focus:outline-none border-b last:border-b-0 border-gray-100">
            <span class="block text-sm font-semibold text-gray-800">${escapeHTML(member.full_name || 'Member')}</span>
            <span class="block text-xs text-gray-500 mt-0.5">${escapeHTML(member.church_name || 'Church not listed')}</span>
        </button>
    `).join('');
}

function buildAdminEventSelectedMemberHtml(state) {
    if (!state.selectedMemberId) {
        return '<p class="text-xs text-gray-500">No member selected.</p>';
    }

    return `
        <div class="flex items-start justify-between gap-3 rounded-lg border border-blue-200 bg-blue-50 px-3 py-2">
            <div class="min-w-0">
                <p class="text-xs font-semibold text-blue-800">Selected member</p>
                <p class="text-sm font-semibold text-gray-900 break-words">${escapeHTML(state.selectedMemberName || 'Member')}</p>
                <p class="text-xs text-gray-600 break-words">${escapeHTML(state.selectedChurchName || 'Church not listed')}</p>
            </div>
            <button type="button" data-event-id="${escapeHTML(state.eventId || '')}" onclick="clearAdminEventInvitableMember(this)" class="shrink-0 text-xs font-semibold text-blue-700 hover:text-blue-900">Change</button>
        </div>
    `;
}

function renderAdminEventMemberSearch(eventId) {
    const state = getAdminEventMemberSearchState(eventId);
    const resultsContainer = document.getElementById(`invite-member-results-${eventId}`);
    const selectedContainer = document.getElementById(`invite-member-selected-${eventId}`);

    if (resultsContainer) {
        resultsContainer.innerHTML = buildAdminEventMemberResultsHtml(eventId, state);
    }

    if (selectedContainer) {
        selectedContainer.innerHTML = buildAdminEventSelectedMemberHtml({
            ...state,
            eventId
        });
    }
}

async function searchAdminEventInvitableMembers(input) {
    if (!input || !window.sbClient) return;

    const eventId = input.dataset.eventId;
    if (!eventId) return;

    const state = getAdminEventMemberSearchState(eventId);
    const query = input.value.trim();

    state.query = query;
    state.selectedMemberId = null;
    state.selectedMemberName = '';
    state.selectedChurchName = '';
    state.results = [];

    if (state.debounceTimer) {
        window.clearTimeout(state.debounceTimer);
        state.debounceTimer = null;
    }

    const requestVersion = ++state.requestVersion;

    if (query.length < ADMIN_EVENT_MEMBER_SEARCH_MIN_LENGTH) {
        state.status = 'idle';
        renderAdminEventMemberSearch(eventId);
        return;
    }

    state.status = 'searching';
    renderAdminEventMemberSearch(eventId);

    state.debounceTimer = window.setTimeout(async () => {
        try {
            const { data, error } = await window.sbClient.rpc(
                'search_event_invitable_members',
                {
                    p_event_id: eventId,
                    p_search: query,
                    p_limit: ADMIN_EVENT_MEMBER_SEARCH_LIMIT
                }
            );

            // Ignore responses belonging to an older query or cleared picker.
            if (state.requestVersion !== requestVersion) return;

            if (error) throw error;

            state.results = Array.isArray(data) ? data : [];
            state.status = state.results.length > 0 ? 'results' : 'empty';
            renderAdminEventMemberSearch(eventId);
        } catch (error) {
            if (state.requestVersion !== requestVersion) return;
            console.error('Invitable member search failed:', error);
            state.results = [];
            state.status = 'error';
            renderAdminEventMemberSearch(eventId);
        } finally {
            if (state.requestVersion === requestVersion) {
                state.debounceTimer = null;
            }
        }
    }, 250);
}

function selectAdminEventInvitableMember(button) {
    if (!button || !button.dataset) return;

    const eventId = button.dataset.eventId;
    const memberId = button.dataset.memberId;
    if (!eventId || !memberId) return;

    const state = getAdminEventMemberSearchState(eventId);

    if (state.debounceTimer) {
        window.clearTimeout(state.debounceTimer);
        state.debounceTimer = null;
    }

    // Invalidate any in-flight search before committing the selection.
    state.requestVersion += 1;
    state.selectedMemberId = memberId;
    state.selectedMemberName = button.dataset.memberName || 'Member';
    state.selectedChurchName = button.dataset.churchName || 'Church not listed';
    state.results = [];
    state.status = 'selected';
    renderAdminEventMemberSearch(eventId);
}

function clearAdminEventInvitableMember(button) {
    const eventId = button?.dataset?.eventId;
    if (!eventId) return;

    const state = getAdminEventMemberSearchState(eventId);
    state.requestVersion += 1;
    state.selectedMemberId = null;
    state.selectedMemberName = '';
    state.selectedChurchName = '';
    state.results = [];
    state.status = 'idle';

    const input = document.getElementById(`invite-member-search-${eventId}`);
    if (input) {
        input.focus();
        if (input.value.trim().length >= ADMIN_EVENT_MEMBER_SEARCH_MIN_LENGTH) {
            searchAdminEventInvitableMembers(input);
            return;
        }
    }

    renderAdminEventMemberSearch(eventId);
}

function resetAdminEventMemberPicker(eventId) {
    const state = getAdminEventMemberSearchState(eventId);
    if (state.debounceTimer) {
        window.clearTimeout(state.debounceTimer);
        state.debounceTimer = null;
    }

    state.requestVersion += 1;
    state.query = '';
    state.selectedMemberId = null;
    state.selectedMemberName = '';
    state.selectedChurchName = '';
    state.results = [];
    state.status = 'idle';
}

async function inviteChurchToEvent(eventId, targetChurchId, invitationNote = '') {
    if (!eventId || !targetChurchId) {
        alert('Please select an event and a target church.');
        return false;
    }

    const { data, error } = await window.sbClient.rpc(
        'invite_church_to_event',
        {
            p_event_id: eventId,
            p_target_church_id: targetChurchId,
            p_invitation_note: invitationNote
        }
    );

    if (error) {
        console.error('Church invitation failed:', error);
        alert('Failed to invite church: ' + error.message);
        return false;
    }

    if (data === false) {
        alert('This church is already invited.');
        return false;
    }

    alert('Invitation sent. The invited Church Admin must accept before members of that church can access the event.');
    await loadAdminEvents();
    return true;
}

async function inviteMember(memberId, eventId) {
    if (!memberId || !eventId) {
        alert('Please select a member and an event.');
        return false;
    }

    const { data, error } = await window.sbClient.rpc(
        'invite_member_to_event',
        {
            p_event_id: eventId,
            p_member_id: memberId
        }
    );

    if (error) {
        console.error('Member invitation failed:', error);
        alert('Failed to invite member: ' + error.message);
        return false;
    }

    alert('Member successfully invited!');
    resetAdminEventMemberPicker(eventId);
    await loadAdminEvents();
    return true;
}

async function fetchEventRegistrationsDetailed(eventId) {
    if (!eventId || !window.sbClient) return [];

    const { data, error } = await window.sbClient.rpc(
        'get_event_roster',
        { p_event_id: eventId }
    );

    if (error) {
        console.error('Authorised roster lookup failed:', error);
        throw error;
    }

    return data || [];
}

async function removeAttendeeRegistration(registrationId, eventId) {
    if (!confirm('Are you sure you want to remove this member from the event?')) {
        return;
    }

    const { error } = await window.sbClient.rpc(
        'remove_event_registration',
        { p_registration_id: registrationId }
    );

    if (error) {
        console.error('Registration removal failed:', error);
        alert('Failed to remove attendee: ' + error.message);
        return;
    }

    alert('Attendee successfully removed from event.');

    await openAttendeesModal(eventId);
    await loadAdminEvents();
}

async function openAttendeesModal(eventId) {
    let modal = document.getElementById('admin-attendees-modal');
    if (!modal) {
        modal = document.createElement('div');
        modal.id = 'admin-attendees-modal';
        modal.className = 'fixed inset-0 z-50 flex items-center justify-center bg-black bg-opacity-50 p-4';
        document.body.appendChild(modal);
    }

    modal.innerHTML = `
        <div class="bg-white rounded-2xl max-w-2xl w-full p-6 shadow-2xl relative max-h-[90vh] flex flex-col">
            <div class="flex justify-between items-center mb-4 border-b pb-3">
                <h3 class="text-xl font-bold text-gray-900 flex items-center gap-2">
                    <i class="fas fa-users text-blue-600"></i> Event Attendees Management
                </h3>
                <button onclick="document.getElementById('admin-attendees-modal').remove()" class="text-gray-400 hover:text-gray-600 text-2xl font-bold">&times;</button>
            </div>
            <div id="admin-attendees-modal-content" class="overflow-y-auto flex-grow space-y-3 pr-1">
                <div class="text-center py-8 text-gray-400 italic">Loading attendee list...</div>
            </div>
        </div>
    `;

    const attendeesListContainer = document.getElementById('admin-attendees-modal-content');
    const attendees = await fetchEventRegistrationsDetailed(eventId);

    if (attendees.length === 0) {
        attendeesListContainer.innerHTML = '<div class="text-center py-8 text-gray-500 italic">No attendees registered for this event yet.</div>';
        return;
    }

    attendeesListContainer.innerHTML = `
        <div class="overflow-x-auto">
            <table class="min-w-full divide-y divide-gray-200">
                <thead class="bg-gray-50">
                    <tr>
                        <th class="px-4 py-3 text-left text-xs font-semibold text-gray-500 uppercase tracking-wider">Attendee</th>
                        <th class="px-4 py-3 text-left text-xs font-semibold text-gray-500 uppercase tracking-wider">Email</th>
                        <th class="px-4 py-3 text-left text-xs font-semibold text-gray-500 uppercase tracking-wider">Coupon</th>
                        <th class="px-4 py-3 text-right text-xs font-semibold text-gray-500 uppercase tracking-wider">Action</th>
                    </tr>
                </thead>
                <tbody class="bg-white divide-y divide-gray-200">
                    ${attendees.map(att => `
                        <tr>
                            <td class="px-4 py-3 whitespace-nowrap text-sm font-medium text-gray-900 flex items-center gap-3">
                                <img src="${escapeHTML(att.avatar_url || 'https://images.unsplash.com/photo-1534528741775-53994a69daeb?auto=format&fit=crop&w=100&q=80')}" alt="Avatar" class="w-8 h-8 rounded-full object-cover border">
                                <span>${escapeHTML(att.full_name)}</span>
                            </td>
                            <td class="px-4 py-3 whitespace-nowrap text-sm text-gray-500">${escapeHTML(att.email)}</td>
                            <td class="px-4 py-3 whitespace-nowrap text-sm font-mono text-blue-600 font-bold">${escapeHTML(att.coupon_number)}</td>
                            <td class="px-4 py-3 whitespace-nowrap text-right text-sm font-medium">
                                <button onclick="removeAttendeeRegistration('${att.registration_id}', '${eventId}')" class="bg-red-50 hover:bg-red-100 text-red-600 px-3 py-1.5 rounded-lg text-xs font-semibold transition border border-red-200 flex items-center gap-1 ml-auto">
                                    <i class="fas fa-trash-alt"></i> Remove
                                </button>
                            </td>
                        </tr>
                    `).join('')}
                </tbody>
            </table>
        </div>
    `;
}

async function loadAdminEvents(churchId = adminEventsChurchScopeId, isSuperAdmin = adminEventsIsSuperAdmin) {
    const container =
        document.getElementById('admin-events-list') ||
        document.getElementById('admin-events-container');

    if (!container) return;

    container.innerHTML =
        '<div class="text-center py-6 text-gray-500">Loading events...</div>';

    const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    adminEventsChurchScopeId = typeof churchId === 'string' && uuidPattern.test(churchId.trim())
        ? churchId.trim()
        : null;
    adminEventsIsSuperAdmin = isSuperAdmin === true;
    const eventChurchScope = adminEventsIsSuperAdmin ? adminEventsChurchScopeId : null;

    try {
        const { data: events, error: eventsError } =
            await window.sbClient.rpc('get_managed_events', {
                p_church_id: eventChurchScope
            });

        if (eventsError) throw eventsError;

        if (!events || events.length === 0) {
            container.innerHTML =
                '<div class="bg-white p-8 rounded-xl text-center text-gray-500">No events found.</div>';
            return;
        }

        const htmlParts = [];

        for (const evt of events) {
            const [
                statsResult,
                churchesResult,
                invitationsResult
            ] = await Promise.all([
                window.sbClient.rpc('get_event_registration_stats', {
                    p_event_ids: [evt.id]
                }),
                window.sbClient.rpc('get_event_invitable_churches', {
                    p_event_id: evt.id
                }),
                window.sbClient.rpc('get_event_church_invitations', {
                    p_event_id: evt.id
                })
            ]);

            if (statsResult.error) throw statsResult.error;
            if (churchesResult.error) throw churchesResult.error;
            if (invitationsResult.error) throw invitationsResult.error;

            const attendeeCount =
                Number(statsResult.data?.[0]?.registration_count || 0);

            const churches = churchesResult.data || [];
            const memberSearchState = getAdminEventMemberSearchState(evt.id);
            const churchInvitations = invitationsResult.data || [];

            const churchMap = {};
            churches.forEach(c => {
                churchMap[c.id] = c;
            });

            const invitationStatusStyles = {
                pending: 'bg-amber-50 text-amber-800 border-amber-200',
                accepted: 'bg-emerald-50 text-emerald-800 border-emerald-200',
                declined: 'bg-rose-50 text-rose-800 border-rose-200',
                withdrawn: 'bg-slate-100 text-slate-600 border-slate-200'
            };
            const invitationStatusLabels = {
                pending: 'Awaiting response',
                accepted: 'Accepted',
                declined: 'Declined',
                withdrawn: 'Withdrawn'
            };
            const invitedHtml = churchInvitations.length === 0
                ? '<p class="text-sm text-gray-400 italic">No church invitations have been sent for this event.</p>'
                : churchInvitations.map(invitation => {
                    const status = invitation.status || 'pending';
                    const statusStyle = invitationStatusStyles[status] || invitationStatusStyles.withdrawn;
                    const details = [];
                    if (invitation.expected_headcount !== null && invitation.expected_headcount !== undefined) {
                        details.push(escapeHTML(String(invitation.expected_headcount)) + ' expected');
                    }
                    if (invitation.coordinator_name) details.push('Coordinator: ' + escapeHTML(invitation.coordinator_name));
                    if (invitation.legacy_access) details.push('Existing access retained');
                    return `
                        <div class="bg-white p-3 rounded-lg border border-gray-200 text-sm space-y-1">
                            <div class="flex items-center justify-between gap-2">
                                <span class="font-semibold text-gray-800">${escapeHTML(invitation.invited_church_name || 'Unavailable church')}</span>
                                <span class="text-[11px] font-semibold border px-2 py-1 rounded-full ${statusStyle}">
                                    ${escapeHTML(invitationStatusLabels[status] || status)}
                                </span>
                            </div>
                            ${details.length ? '<p class="text-xs text-gray-500">' + details.join(' · ') + '</p>' : ''}
                            ${invitation.invitation_note ? '<p class="text-xs text-gray-600">' + escapeHTML(invitation.invitation_note) + '</p>' : ''}
                            ${invitation.response_note ? '<p class="text-xs text-slate-600">Response: ' + escapeHTML(invitation.response_note) + '</p>' : ''}
                        </div>`;
                }).join('');

            const churchOptions = churches.map(c =>
                `<option value="${escapeHTML(c.id)}">${escapeHTML(c.name)}</option>`
            ).join('');

            const eventDate = evt.event_date
                ? new Date(evt.event_date).toLocaleString()
                : 'TBD';

            const host =
                churchMap[evt.church_id || evt.host_church_id]?.name ||
                'Primary Church';

            htmlParts.push(`
                <div class="bm-admin-invite-event-card bg-white rounded-2xl border border-gray-200 p-6 shadow-sm mb-6">
                    <div class="flex flex-col md:flex-row justify-between items-start gap-4 mb-4 border-b pb-4">
                        <div>
                            <h3 class="text-xl font-bold text-gray-900">
                                ${escapeHTML(evt.title)}
                            </h3>
                            <p class="text-sm text-gray-500">
                                ${escapeHTML(eventDate)}
                            </p>
                            ${evt.description ? `
                                <p class="text-sm text-gray-600 mt-1">
                                    ${escapeHTML(evt.description)}
                                </p>` : ''}
                        </div>

                        <div class="flex items-center gap-3">
                            <button
                                onclick="openAttendeesModal('${evt.id}')"
                                class="bg-blue-50 hover:bg-blue-100 text-blue-700 font-semibold py-2 px-4 rounded-xl border border-blue-200 text-xs">
                                View Attendees (${attendeeCount})
                            </button>
                            <div class="bg-gray-50 text-gray-700 text-xs px-3 py-2 rounded-xl border">
                                Host: ${escapeHTML(host)}
                            </div>
                        </div>
                    </div>

                    <div class="grid grid-cols-1 md:grid-cols-3 gap-6">
                        <div>
                            <h4 class="font-semibold text-gray-800 mb-3">
                                Invited Churches (${churchInvitations.length})
                            </h4>
                            <div class="bg-gray-50 rounded-xl p-4 border max-h-48 overflow-y-auto space-y-2">
                                ${invitedHtml}
                            </div>
                        </div>

                        <div>
                            <h4 class="font-semibold text-gray-800 mb-3">
                                Invite Church
                            </h4>
                            <form onsubmit="handleChurchInviteSubmit(event, '${evt.id}')">
                                <select id="invite-church-select-${evt.id}"
                                    required class="w-full px-3 py-2 border rounded-lg text-sm bg-white">
                                    <option value="">Choose church...</option>
                                    ${churchOptions}
                                </select>
                                <label for="invite-church-note-${evt.id}" class="block mt-3 mb-1 text-xs font-medium text-gray-600">Invitation message (optional)</label>
                                <textarea id="invite-church-note-${evt.id}" maxlength="2000" rows="2" placeholder="Share why you are inviting this church or any participation details..." class="w-full px-3 py-2 border rounded-lg text-sm bg-white"></textarea>
                                <button type="submit"
                                    class="w-full mt-3 bg-emerald-600 text-white py-2 px-4 rounded-lg text-sm">
                                    Invite Church
                                </button>
                            </form>
                        </div>

                        <div>
                            <h4 class="font-semibold text-gray-800 mb-3">
                                Invite Individual Member
                            </h4>
                            <form onsubmit="handleInviteSubmit(event, '${evt.id}')">
                                <label for="invite-member-search-${evt.id}" class="block text-xs font-medium text-gray-600 mb-1">
                                    Search by member name or username
                                </label>
                                <input
                                    type="search"
                                    id="invite-member-search-${evt.id}"
                                    data-event-id="${escapeHTML(evt.id)}"
                                    value="${escapeHTML(memberSearchState.query)}"
                                    oninput="searchAdminEventInvitableMembers(this)"
                                    autocomplete="off"
                                    maxlength="80"
                                    placeholder="Enter at least 3 characters..."
                                    class="w-full px-3 py-2 border rounded-lg text-sm bg-white"
                                    aria-describedby="invite-member-help-${evt.id}"
                                >
                                <p id="invite-member-help-${evt.id}" class="text-xs text-gray-500 mt-1">
                                    Search includes eligible members from other churches. Only the selected individual is invited.
                                </p>
                                <div
                                    id="invite-member-results-${evt.id}"
                                    class="mt-2 max-h-48 overflow-y-auto rounded-lg border border-gray-200 bg-white"
                                    aria-label="Matching members"
                                    aria-live="polite">
                                    ${buildAdminEventMemberResultsHtml(evt.id, memberSearchState)}
                                </div>
                                <div id="invite-member-selected-${evt.id}" class="mt-2" aria-live="polite">
                                    ${buildAdminEventSelectedMemberHtml({ ...memberSearchState, eventId: evt.id })}
                                </div>
                                <button type="submit"
                                    class="w-full mt-3 bg-blue-600 hover:bg-blue-700 disabled:opacity-60 text-white py-2 px-4 rounded-lg text-sm">
                                    Invite Selected Member
                                </button>
                            </form>
                        </div>
                    </div>
                </div>
            `);
        }

        container.innerHTML = htmlParts.join('');

    } catch (err) {
        console.error('Admin event loading failed:', err);
        container.innerHTML = `
            <div class="bg-red-50 p-6 rounded-xl text-red-600">
                Could not load authorised events: ${escapeHTML(err.message)}
            </div>`;
    }
}

async function handleChurchInviteSubmit(event, eventId) {
    event.preventDefault();
    const select = document.getElementById(`invite-church-select-${eventId}`);
    if (!select) return;
    const targetChurchId = select.value;
    const invitationNote = document.getElementById(`invite-church-note-${eventId}`)?.value?.trim() || '';
    await inviteChurchToEvent(eventId, targetChurchId, invitationNote);
}

async function handleInviteSubmit(event, eventId) {
    event.preventDefault();

    const state = getAdminEventMemberSearchState(eventId);
    if (!state.selectedMemberId) {
        alert('Search for a member and select one before sending the invitation.');
        return;
    }

    const submitButton = event.currentTarget?.querySelector('button[type="submit"]');
    if (submitButton) {
        submitButton.disabled = true;
        submitButton.dataset.originalText = submitButton.textContent;
        submitButton.textContent = 'Sending invitation...';
    }

    try {
        await inviteMember(state.selectedMemberId, eventId);
    } finally {
        // A successful invite refreshes the list and replaces this form.
        if (submitButton && submitButton.isConnected) {
            submitButton.disabled = false;
            submitButton.textContent = submitButton.dataset.originalText || 'Invite Selected Member';
        }
    }
}
