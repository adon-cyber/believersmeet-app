(function () {
    'use strict';

    const ADMIN_EVENT_ROLES = ['admin', 'church_admin', 'super_admin'];
    const PAGE_SIZE = 200;
    const weekdayLabels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const state = {
        events: [],
        search: '',
        status: 'all',
        category: 'all',
        calendarMonth: new Date(new Date().getFullYear(), new Date().getMonth(), 1),
        initialized: false,
        refreshPromise: null
    };

    const byId = id => document.getElementById(id);

    function canUseAdminListing() {
        return typeof currentUserProfile !== 'undefined'
            && ADMIN_EVENT_ROLES.includes(currentUserProfile?.role);
    }

    function escapeAdminEventHtml(value) {
        return String(value ?? '').replace(/[&<>"']/g, character => ({
            '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
        })[character]);
    }

    function getKampalaDateParts(value) {
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return null;
        return Object.fromEntries(new Intl.DateTimeFormat('en-US', {
            timeZone: 'Africa/Kampala',
            year: 'numeric', month: '2-digit', day: '2-digit'
        }).formatToParts(date).map(part => [part.type, Number(part.value)]));
    }

    function getKampalaEventExpiry(value) {
        const parts = getKampalaDateParts(value);
        if (!parts?.year || !parts?.month || !parts?.day) return null;
        const nextDayUtc = Date.UTC(parts.year, parts.month - 1, parts.day + 1);
        return new Date(nextDayUtc - (3 * 60 * 60 * 1000));
    }

    function getEventLocalDateKey(value) {
        const parts = getKampalaDateParts(value);
        if (!parts?.year || !parts?.month || !parts?.day) return '';
        return String(parts.year).padStart(4, '0') + '-'
            + String(parts.month).padStart(2, '0') + '-'
            + String(parts.day).padStart(2, '0');
    }

    function eventHasEnded(eventRecord) {
        const expiry = getKampalaEventExpiry(eventRecord?.event_date);
        return Boolean(expiry && Date.now() >= expiry.getTime());
    }

    function formatAdminClockTime(value) {
        const match = String(value || '').match(/^(\d{2}):(\d{2})/);
        if (!match) return '';
        const hour = Number(match[1]);
        const minute = Number(match[2]);
        if (hour > 23 || minute > 59) return '';
        return new Date(Date.UTC(2000, 0, 1, hour, minute)).toLocaleTimeString(undefined, {
            timeZone: 'UTC', hour: 'numeric', minute: '2-digit'
        });
    }

    function formatAdminEventDate(eventRecord) {
        const date = new Date(eventRecord?.event_date);
        if (Number.isNaN(date.getTime())) return { date: 'Date unavailable', time: '' };
        const start = formatAdminClockTime(eventRecord?.event_start_time);
        const end = formatAdminClockTime(eventRecord?.event_end_time);
        return {
            date: date.toLocaleDateString(undefined, {
                timeZone: 'Africa/Kampala', month: 'short', day: 'numeric', year: 'numeric'
            }),
            time: start && end ? start + ' – ' + end + ' EAT' : 'Time not set'
        };
    }

    function filteredEvents() {
        const query = state.search.trim().toLowerCase();
        return state.events.filter(eventRecord => {
            const searchable = [eventRecord.title, eventRecord.location, eventRecord.category].join(' ').toLowerCase();
            if (query && !searchable.includes(query)) return false;
            if (state.category !== 'all' && String(eventRecord.category || 'Fellowship') !== state.category) return false;
            if (state.status === 'upcoming' && eventHasEnded(eventRecord)) return false;
            if (state.status === 'past' && !eventHasEnded(eventRecord)) return false;
            return true;
        });
    }

    function updateCategoryFilter() {
        const select = byId('admin-events-category-filter');
        if (!select) return;
        const previous = state.category;
        const categories = Array.from(new Set(
            state.events.map(item => String(item.category || 'Fellowship').trim()).filter(Boolean)
        )).sort((a, b) => a.localeCompare(b));
        select.innerHTML = '<option value="all">All categories</option>' + categories.map(category =>
            '<option value="' + escapeAdminEventHtml(category) + '">' + escapeAdminEventHtml(category) + '</option>'
        ).join('');
        state.category = categories.includes(previous) ? previous : 'all';
        select.value = state.category;
    }

    function renderAdminEventsTable() {
        const body = byId('admin-events-table-body');
        const countLabel = byId('admin-events-results-count');
        if (!body) return;
        const rows = filteredEvents();
        if (countLabel) countLabel.textContent = rows.length.toLocaleString() + (rows.length === 1 ? ' event' : ' events');

        if (!rows.length) {
            body.innerHTML = '<tr><td colspan="6" class="bm-admin-events-empty"><strong>No events match these filters</strong>Try a different search term or choose another category or date range.</td></tr>';
            return;
        }

        body.innerHTML = rows.map(eventRecord => {
            const dateParts = formatAdminEventDate(eventRecord);
            const category = eventRecord.category || 'Fellowship';
            const location = eventRecord.location || 'Location not specified';
            const capacity = eventRecord.capacity;
            const occupied = Math.max(0, Number(eventRecord.capacity_occupied_count || 0));
            const registrations = Math.max(0, Number(eventRecord.registration_count || 0));
            const rsvp = capacity == null ? registrations.toLocaleString()
                : occupied.toLocaleString() + ' / ' + Number(capacity).toLocaleString();
            const id = escapeAdminEventHtml(eventRecord.id);
            return '<tr>' +
                '<td><span class="bm-admin-events-name" title="' + escapeAdminEventHtml(eventRecord.title || 'Untitled event') + '">' +
                    escapeAdminEventHtml(eventRecord.title || 'Untitled event') + '</span>' +
                    '<span class="bm-admin-events-location" title="' + escapeAdminEventHtml(location) + '">' + escapeAdminEventHtml(location) + '</span></td>' +
                '<td><span class="bm-admin-events-category">' + escapeAdminEventHtml(category) + '</span></td>' +
                '<td><span class="bm-admin-events-date">' + escapeAdminEventHtml(dateParts.date) + '</span>' +
                    '<span class="bm-admin-events-time">' + escapeAdminEventHtml(dateParts.time) + '</span></td>' +
                '<td><span class="bm-admin-events-status">Published</span></td>' +
                '<td><span class="bm-admin-events-rsvps" title="' + (capacity == null ? 'Member registrations' : 'Reserved places / total capacity') + '">' +
                    escapeAdminEventHtml(rsvp) + '</span></td>' +
                '<td><button type="button" class="bm-admin-events-manage" data-admin-event-manage="' + id +
                    '" aria-label="Open admission tools for ' + escapeAdminEventHtml(eventRecord.title || 'event') +
                    '" title="Open admission tools"><i class="fas fa-arrow-up-right-from-square" aria-hidden="true"></i></button></td></tr>';
        }).join('');

        body.querySelectorAll('[data-admin-event-manage]').forEach(button => {
            button.addEventListener('click', () => openEventAdmissionTools(button.dataset.adminEventManage));
        });
    }

    async function callBatchedRpc(rpcName, ids) {
        const collected = [];
        for (let offset = 0; offset < ids.length; offset += PAGE_SIZE) {
            const batch = ids.slice(offset, offset + PAGE_SIZE);
            const result = await window.sbClient.rpc(rpcName, { p_event_ids: batch });
            if (result.error) throw result.error;
            collected.push(...(Array.isArray(result.data) ? result.data : []));
        }
        return collected;
    }

    async function refreshAdminEventsListing() {
        if (!canUseAdminListing() || !byId('admin-events-listing') || !window.sbClient) return;
        if (state.refreshPromise) return state.refreshPromise;

        state.refreshPromise = (async () => {
            const body = byId('admin-events-table-body');
            const countLabel = byId('admin-events-results-count');
            if (body && state.events.length === 0) body.innerHTML = '<tr><td colspan="6" class="bm-admin-events-empty">Loading managed events...</td></tr>';
            if (countLabel && state.events.length === 0) countLabel.textContent = 'Loading managed events...';

            try {
                const result = await window.sbClient.rpc('get_managed_events', { p_church_id: null });
                if (result.error) throw result.error;
                const sourceEvents = Array.isArray(result.data) ? result.data : [];
                const ids = sourceEvents.map(item => item.id).filter(Boolean);
                let statsRows = [];
                let capacityRows = [];
                if (ids.length) {
                    const results = await Promise.all([
                        callBatchedRpc('get_event_registration_stats', ids),
                        callBatchedRpc('get_event_capacity_status', ids)
                    ]);
                    statsRows = results[0];
                    capacityRows = results[1];
                }

                const statsMap = new Map(statsRows.map(row => [row.event_id, row]));
                const capacityMap = new Map(capacityRows.map(row => [row.event_id, row]));
                state.events = sourceEvents.map(eventRecord => {
                    const stats = statsMap.get(eventRecord.id);
                    const capacity = capacityMap.get(eventRecord.id);
                    return {
                        ...eventRecord,
                        registration_count: Math.max(0, Number(stats?.registration_count || 0)),
                        capacity: capacity?.capacity ?? eventRecord.capacity ?? null,
                        capacity_occupied_count: Math.max(0, Number(capacity?.occupied_count || 0)),
                        capacity_remaining_count: capacity?.remaining_count == null ? null : Number(capacity.remaining_count),
                        is_capacity_full: capacity?.is_full === true
                    };
                }).sort((a, b) => new Date(b.event_date) - new Date(a.event_date));

                updateCategoryFilter();
                renderAdminEventsTable();
                renderAdminEventCalendar();
                syncAdminEventsWorkspaceButtons();
            } catch (error) {
                console.error('[events] administrator event listing failed:', error);
                if (countLabel) countLabel.textContent = 'Events could not be loaded';
                if (body) body.innerHTML = '<tr><td colspan="6" class="bm-admin-events-empty"><strong>Unable to load managed events</strong>' +
                    escapeAdminEventHtml(error?.message || 'Refresh the page and try again.') + '</td></tr>';
            }
        })();

        try {
            await state.refreshPromise;
        } finally {
            state.refreshPromise = null;
        }
    }

    function setCalendarVisibility(open) {
        const modal = byId('admin-event-calendar-modal');
        if (!modal) return;
        modal.classList.toggle('hidden', !open);
        modal.setAttribute('aria-hidden', open ? 'false' : 'true');
        if (open) renderAdminEventCalendar();
    }

    function renderAdminEventCalendar() {
        const grid = byId('admin-event-calendar-grid');
        const title = byId('admin-event-calendar-title');
        if (!grid || !title) return;
        const year = state.calendarMonth.getFullYear();
        const month = state.calendarMonth.getMonth();
        title.textContent = state.calendarMonth.toLocaleDateString(undefined, { month: 'long', year: 'numeric' });

        const eventsByDay = new Map();
        state.events.forEach(item => {
            const key = getEventLocalDateKey(item.event_date);
            if (!key) return;
            if (!eventsByDay.has(key)) eventsByDay.set(key, []);
            eventsByDay.get(key).push(item);
        });

        const leadingCells = (new Date(year, month, 1).getDay() + 6) % 7;
        const daysInMonth = new Date(year, month + 1, 0).getDate();
        const todayKey = getEventLocalDateKey(new Date());
        const cells = weekdayLabels.map(label => '<div class="bm-admin-event-calendar-weekday">' + label + '</div>');
        for (let blank = 0; blank < leadingCells; blank++) cells.push('<div aria-hidden="true"></div>');

        for (let day = 1; day <= daysInMonth; day++) {
            const key = year + '-' + String(month + 1).padStart(2, '0') + '-' + String(day).padStart(2, '0');
            const dayEvents = eventsByDay.get(key) || [];
            const chips = dayEvents.slice(0, 2).map(item =>
                '<button type="button" class="bm-admin-event-calendar-chip" data-calendar-event-id="' +
                escapeAdminEventHtml(item.id) + '" title="' + escapeAdminEventHtml(item.title || 'Event') + '">' +
                escapeAdminEventHtml(item.title || 'Untitled event') + '</button>'
            ).join('');
            const more = dayEvents.length > 2 ? '<span class="bm-admin-event-calendar-more">+' + (dayEvents.length - 2) + ' more</span>' : '';
            cells.push('<div class="bm-admin-event-calendar-day' + (key === todayKey ? ' is-today' : '') + '">' +
                '<div class="bm-admin-event-calendar-day-number">' + day + '</div>' + chips + more + '</div>');
        }
        grid.innerHTML = cells.join('');
        grid.querySelectorAll('[data-calendar-event-id]').forEach(button => {
            button.addEventListener('click', () => {
                setCalendarVisibility(false);
                openEventAdmissionTools(button.dataset.calendarEventId);
            });
        });
    }

    async function openEventAdmissionTools(eventId) {
        if (!canUseAdminListing()) return;
        if (typeof window.loadAdminEventsDropdown === 'function') await window.loadAdminEventsDropdown();
        const select = byId('admin-event-select');
        if (select && eventId) {
            select.value = eventId;
            select.dispatchEvent(new Event('change', { bubbles: true }));
        }
        if (typeof window.switchPageView === 'function') window.switchPageView('admin');
        const section = byId('section-admin');
        if (section) section.scrollIntoView({ behavior: 'smooth', block: 'start' });
    }

    function syncAdminEventsWorkspaceButtons() {
        const button = byId('admin-events-open-payments');
        const option = byId('event-payment-view-option');
        if (!button) return;
        button.hidden = !(option && !option.hidden && !option.classList.contains('hidden'));
    }

    function initAdminEventsListing() {
        if (!canUseAdminListing()) return;
        document.body.classList.add('bm-events-admin-workspace');

        if (!state.initialized) {
            state.initialized = true;
            const filterForm = byId('admin-events-filter-form');
            const searchInput = byId('admin-events-search');
            const statusSelect = byId('admin-events-status-filter');
            const categorySelect = byId('admin-events-category-filter');

            if (filterForm) filterForm.addEventListener('submit', event => {
                event.preventDefault();
                state.search = searchInput?.value?.trim() || '';
                state.status = statusSelect?.value || 'all';
                state.category = categorySelect?.value || 'all';
                renderAdminEventsTable();
            });
            if (searchInput) searchInput.addEventListener('input', () => {
                state.search = searchInput.value.trim();
                renderAdminEventsTable();
            });
            if (statusSelect) statusSelect.addEventListener('change', () => {
                state.status = statusSelect.value || 'all';
                renderAdminEventsTable();
            });
            if (categorySelect) categorySelect.addEventListener('change', () => {
                state.category = categorySelect.value || 'all';
                renderAdminEventsTable();
            });

            byId('admin-events-open-calendar')?.addEventListener('click', () => setCalendarVisibility(true));
            byId('admin-event-calendar-close')?.addEventListener('click', () => setCalendarVisibility(false));
            byId('admin-event-calendar-modal')?.addEventListener('click', event => {
                if (event.target === byId('admin-event-calendar-modal')) setCalendarVisibility(false);
            });
            byId('admin-event-calendar-prev')?.addEventListener('click', () => {
                state.calendarMonth = new Date(state.calendarMonth.getFullYear(), state.calendarMonth.getMonth() - 1, 1);
                renderAdminEventCalendar();
            });
            byId('admin-event-calendar-next')?.addEventListener('click', () => {
                state.calendarMonth = new Date(state.calendarMonth.getFullYear(), state.calendarMonth.getMonth() + 1, 1);
                renderAdminEventCalendar();
            });
            byId('admin-events-create-new')?.addEventListener('click', () => {
                if (typeof window.openEventModal === 'function') window.openEventModal();
            });
            byId('admin-events-open-drafts')?.addEventListener('click', () => {
                if (typeof window.openEventDraftsModal === 'function') window.openEventDraftsModal();
            });
            byId('admin-events-open-admission-tools')?.addEventListener('click', () => openEventAdmissionTools(null));
            byId('admin-events-open-payments')?.addEventListener('click', () => {
                if (typeof window.switchPageView === 'function') window.switchPageView('payments');
            });
        }

        if (typeof window.switchPageView === 'function') window.switchPageView('listing');
        syncAdminEventsWorkspaceButtons();
    }

    window.initAdminEventsListing = initAdminEventsListing;
    window.refreshAdminEventsListing = refreshAdminEventsListing;
    window.syncAdminEventsWorkspaceButtons = syncAdminEventsWorkspaceButtons;
})();
