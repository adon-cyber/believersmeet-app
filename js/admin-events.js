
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

async function inviteChurchToEvent(eventId, targetChurchId) {
    if (!eventId || !targetChurchId) {
        alert('Please select an event and a target church.');
        return false;
    }

    const { data, error } = await window.sbClient.rpc(
        'invite_church_to_event',
        {
            p_event_id: eventId,
            p_target_church_id: targetChurchId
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

    alert('The church has been invited to this event.');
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

    alert('The member has been invited to this event.');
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

    alert('The attendee has been removed from this event.');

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

let adminManagedInvitationEvents = [];
let adminInvitationSearch = '';
let adminInvitationStatus = 'all';
let adminInvitationExpandedEventId = null;
let adminInvitationLoadPromise = null;

function adminEventDateLabel(value) {
    if (!value) return 'Date to be announced';
    const date = new Date(value);
    return Number.isFinite(date.getTime())
        ? date.toLocaleString()
        : 'Date to be announced';
}

function adminInvitationEventStatus(eventRecord) {
    const date = new Date(eventRecord?.event_date || '');
    return Number.isFinite(date.getTime()) && date.getTime() < Date.now()
        ? 'past'
        : 'upcoming';
}

function renderAdminInvitationListing() {
    const container = document.getElementById('admin-events-list');
    if (!container) return;
    const searchWasFocused = document.activeElement?.id === 'admin-invite-event-search';
    const searchSelectionStart = searchWasFocused ? document.getElementById('admin-invite-event-search')?.selectionStart : null;
    const searchSelectionEnd = searchWasFocused ? document.getElementById('admin-invite-event-search')?.selectionEnd : null;
    const query = adminInvitationSearch.trim().toLowerCase();
    const filtered = adminManagedInvitationEvents.filter(record => {
        const haystack = [
            record.title,
            record.location,
            record.category,
            record.hostName
        ].join(' ').toLowerCase();
        if (query && !haystack.includes(query)) return false;
        if (adminInvitationStatus !== 'all' &&
            adminInvitationEventStatus(record) !== adminInvitationStatus) return false;
        return true;
    });

    const toolbar = '<div class="bm-admin-invite-toolbar">' +
        '<label class="bm-admin-invite-search"><i class="fas fa-search" aria-hidden="true"></i>' +
        '<input id="admin-invite-event-search" type="search" maxlength="100" autocomplete="off" placeholder="Search events or host churches..." aria-label="Search invited events"></label>' +
        '<label class="bm-admin-invite-filter"><span class="sr-only">Filter invite events</span>' +
        '<select id="admin-invite-event-status" aria-label="Filter invite events">' +
        '<option value="all">All events</option><option value="upcoming">Upcoming</option><option value="past">Past</option></select></label>' +
        '<span id="admin-invite-event-count" class="bm-admin-invite-count" role="status">' +
        filtered.length.toLocaleString() + (filtered.length === 1 ? ' event' : ' events') + '</span></div>';

    const body = filtered.length ? filtered.map(record => {
        const status = adminInvitationEventStatus(record);
        const expanded = adminInvitationExpandedEventId === record.id;
        const invitedIds = Array.isArray(record.invited_church_ids) ? record.invited_church_ids : [];
        const invitedHtml = invitedIds.length
            ? invitedIds.map(id => {
                const church = record.churchMap[id];
                return '<div class="bm-admin-invite-chip"><span>' +
                    escapeHTML(church?.name || 'Unavailable church') +
                    '</span><span class="bm-admin-invite-chip-status">Invited</span></div>';
            }).join('')
            : '<p class="bm-admin-invite-empty">No churches have been invited to this event yet.</p>';

        const churchOptions = record.churches.map(church =>
            '<option value="' + escapeHTML(church.id) + '">' + escapeHTML(church.name) + '</option>'
        ).join('');
        const memberState = getAdminEventMemberSearchState(record.id);
        const detail = '<tr class="bm-admin-invite-detail-row' + (expanded ? '' : ' is-collapsed') +
            '" data-invite-detail="' + escapeHTML(record.id) + '"><td colspan="6">' +
            '<div class="bm-admin-invite-detail-grid">' +
            '<section class="bm-admin-invite-detail-panel"><h4>Invited churches <span>' +
            invitedIds.length + '</span></h4><div class="bm-admin-invite-chip-list">' + invitedHtml + '</div></section>' +
            '<section class="bm-admin-invite-detail-panel"><h4>Invite a church</h4>' +
            '<form onsubmit="handleChurchInviteSubmit(event, \'' + record.id + '\')">' +
            '<select id="invite-church-select-' + escapeHTML(record.id) + '" required aria-label="Choose a church to invite">' +
            '<option value="">Choose an eligible church...</option>' + churchOptions + '</select>' +
            '<button type="submit" class="bm-admin-invite-submit is-green">Invite church</button></form></section>' +
            '<section class="bm-admin-invite-detail-panel"><h4>Invite an individual member</h4>' +
            '<form onsubmit="handleInviteSubmit(event, \'' + record.id + '\')">' +
            '<label class="bm-admin-invite-member-label" for="invite-member-search-' + escapeHTML(record.id) + '">Search by member name or username</label>' +
            '<input type="search" id="invite-member-search-' + escapeHTML(record.id) +
                '" data-event-id="' + escapeHTML(record.id) + '" value="' + escapeHTML(memberState.query) +
                '" oninput="searchAdminEventInvitableMembers(this)" autocomplete="off" maxlength="80" ' +
                'placeholder="Enter at least 3 characters..." aria-describedby="invite-member-help-' + escapeHTML(record.id) + '">' +
            '<p id="invite-member-help-' + escapeHTML(record.id) + '" class="bm-admin-invite-help">Search includes eligible members from other churches. Only the selected individual is invited.</p>' +
            '<div id="invite-member-results-' + escapeHTML(record.id) + '" class="bm-admin-invite-member-results" aria-label="Matching members" aria-live="polite">' +
                buildAdminEventMemberResultsHtml(record.id, memberState) + '</div>' +
            '<div id="invite-member-selected-' + escapeHTML(record.id) + '" class="mt-2" aria-live="polite">' +
                buildAdminEventSelectedMemberHtml({ ...memberState, eventId: record.id }) + '</div>' +
            '<button type="submit" class="bm-admin-invite-submit">Invite selected member</button></form></section>' +
            '</div><p class="bm-admin-invite-detail-note">Individual member searches and invitations are checked by BelieversMeet’s authorised server functions.</p>' +
            '</td></tr>';

        return '<tr class="bm-admin-invite-row' + (expanded ? ' is-expanded' : '') + '">' +
            '<td><span class="bm-admin-invite-event-title">' + escapeHTML(record.title || 'Untitled event') + '</span>' +
            '<span class="bm-admin-invite-event-subtitle">' + escapeHTML(record.location || record.category || 'Location not specified') + '</span></td>' +
            '<td><span class="bm-admin-invite-cell-main">' + escapeHTML(record.eventDateLabel) + '</span></td>' +
            '<td><span class="bm-admin-invite-cell-main">' + escapeHTML(record.hostName) + '</span></td>' +
            '<td><span class="bm-admin-invite-total">' + invitedIds.length.toLocaleString() + '</span>' +
                '<span class="bm-admin-invite-cell-subtitle">churches invited</span></td>' +
            '<td><span class="bm-admin-invite-status ' + status + '">' + (status === 'past' ? 'Past' : 'Upcoming') + '</span></td>' +
            '<td class="text-right"><div class="bm-admin-invite-actions">' +
                '<button type="button" data-admin-invite-attendees="' + escapeHTML(record.id) + '" class="bm-admin-invite-secondary">Attendees (' +
                    Number(record.attendeeCount || 0).toLocaleString() + ')</button>' +
                '<button type="button" data-admin-invite-toggle="' + escapeHTML(record.id) + '" aria-expanded="' +
                    (expanded ? 'true' : 'false') + '" class="bm-admin-invite-manage">' +
                    (expanded ? 'Close access' : 'Manage access') + '</button></div></td></tr>' + detail;
    }).join('') : '<tr><td colspan="6" class="bm-admin-invite-table-state">' +
        (adminManagedInvitationEvents.length ? 'No events match this search or date filter.' : 'No managed events are available for invite-only access.') +
        '</td></tr>';

    container.innerHTML = toolbar +
        '<div class="bm-admin-invite-table-wrap"><table class="bm-admin-invite-table">' +
        '<thead><tr><th scope="col">Event</th><th scope="col">Date &amp; time</th><th scope="col">Host church</th>' +
        '<th scope="col">Church invites</th><th scope="col">Status</th><th scope="col" class="text-right">Actions</th></tr></thead>' +
        '<tbody id="admin-invite-events-tbody">' + body + '</tbody></table></div>';

    const searchInput = document.getElementById('admin-invite-event-search');
    const statusSelect = document.getElementById('admin-invite-event-status');
    if (searchInput) {
        searchInput.value = adminInvitationSearch;
        searchInput.addEventListener('input', () => {
            adminInvitationSearch = searchInput.value || '';
            renderAdminInvitationListing();
        });
    }
    if (statusSelect) {
        statusSelect.value = adminInvitationStatus;
        statusSelect.addEventListener('change', () => {
            adminInvitationStatus = statusSelect.value || 'all';
            renderAdminInvitationListing();
        });
    }
    if (searchWasFocused && searchInput) {
        searchInput.focus();
        if (typeof searchSelectionStart === 'number' && typeof searchSelectionEnd === 'number') {
            searchInput.setSelectionRange(searchSelectionStart, searchSelectionEnd);
        }
    }

    const tbody = document.getElementById('admin-invite-events-tbody');
    if (tbody) {
        tbody.addEventListener('click', event => {
            const manageButton = event.target.closest('[data-admin-invite-toggle]');
            if (manageButton) {
                const eventId = manageButton.dataset.adminInviteToggle;
                adminInvitationExpandedEventId = adminInvitationExpandedEventId === eventId ? null : eventId;
                renderAdminInvitationListing();
                return;
            }
            const attendeeButton = event.target.closest('[data-admin-invite-attendees]');
            if (attendeeButton) openAttendeesModal(attendeeButton.dataset.adminInviteAttendees);
        });
    }
}

async function loadAdminEvents(churchId = adminEventsChurchScopeId, isSuperAdmin = adminEventsIsSuperAdmin) {
    const container = document.getElementById('admin-events-list') ||
        document.getElementById('admin-events-container');
    if (!container) return;
    if (adminInvitationLoadPromise) return adminInvitationLoadPromise;

    adminInvitationLoadPromise = (async () => {
        container.innerHTML = '<div class="bm-admin-invite-loading"><i class="fas fa-circle-notch fa-spin" aria-hidden="true"></i> Loading invite-only event access...</div>';

        const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
        adminEventsChurchScopeId = typeof churchId === 'string' && uuidPattern.test(churchId.trim())
            ? churchId.trim()
            : null;
        adminEventsIsSuperAdmin = isSuperAdmin === true;
        const eventChurchScope = adminEventsIsSuperAdmin ? adminEventsChurchScopeId : null;

        try {
            if (!window.sbClient) throw new Error('Database client is unavailable.');
            const { data: events, error: eventsError } = await window.sbClient.rpc('get_managed_events', {
                p_church_id: eventChurchScope
            });
            if (eventsError) throw eventsError;

            const eventRecords = Array.isArray(events) ? events : [];
            if (!eventRecords.length) {
                adminManagedInvitationEvents = [];
                adminInvitationExpandedEventId = null;
                renderAdminInvitationListing();
                return;
            }

            const stats = [];
            const eventIds = eventRecords.map(record => record.id).filter(Boolean);
            for (let offset = 0; offset < eventIds.length; offset += 200) {
                const { data, error } = await window.sbClient.rpc('get_event_registration_stats', {
                    p_event_ids: eventIds.slice(offset, offset + 200)
                });
                if (error) throw error;
                stats.push(...(data || []));
            }
            const statsMap = new Map(stats.map(item => [item.event_id, item]));

            // Load eligible invite targets in small parallel batches rather than
            // serially issuing two RPCs per event.
            const churchRows = [];
            for (let offset = 0; offset < eventRecords.length; offset += 8) {
                const batch = eventRecords.slice(offset, offset + 8);
                const results = await Promise.all(batch.map(record =>
                    window.sbClient.rpc('get_event_invitable_churches', { p_event_id: record.id })
                ));
                results.forEach((result, index) => {
                    if (result.error) {
                        throw new Error('Could not load eligible churches for ' +
                            (batch[index].title || 'an event') + ': ' + result.error.message);
                    }
                    churchRows.push([batch[index].id, result.data || []]);
                });
            }
            const churchesByEvent = new Map(churchRows);

            adminManagedInvitationEvents = eventRecords.map(record => {
                const churches = churchesByEvent.get(record.id) || [];
                const churchMap = Object.fromEntries(churches.map(church => [church.id, church]));
                const hostId = record.church_id || record.host_church_id;
                const eventDate = record.event_date ? new Date(record.event_date) : null;
                return {
                    ...record,
                    id: record.id,
                    title: record.title || 'Untitled event',
                    eventDateLabel: adminEventDateLabel(record.event_date),
                    hostName: churchMap[hostId]?.name || 'Primary Church',
                    churches,
                    churchMap,
                    attendeeCount: Number(statsMap.get(record.id)?.registration_count || 0)
                };
            }).sort((a, b) => {
                const aDate = new Date(a.event_date || 0).getTime();
                const bDate = new Date(b.event_date || 0).getTime();
                return bDate - aDate;
            });

            if (!adminManagedInvitationEvents.some(record => record.id === adminInvitationExpandedEventId)) {
                adminInvitationExpandedEventId = null;
            }
            renderAdminInvitationListing();
        } catch (err) {
            console.error('Admin event invitation listing failed:', err);
            container.innerHTML = '<div class="bm-admin-invite-error">Could not load invite-only event access: ' +
                escapeHTML(err?.message || 'Please try again.') + '</div>';
        }
    })();

    try {
        await adminInvitationLoadPromise;
    } finally {
        adminInvitationLoadPromise = null;
    }
}

async function handleChurchInviteSubmit(event, eventId) {
    event.preventDefault();
    const select = document.getElementById(`invite-church-select-${eventId}`);
    if (!select) return;
    const targetChurchId = select.value;
    await inviteChurchToEvent(eventId, targetChurchId);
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
