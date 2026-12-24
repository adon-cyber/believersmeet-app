/* BelieversMeet recurring service and small-group attendance workspace.
 * All records and attendance decisions are enforced by private server RPCs.
 */
(() => {
    'use strict';

    let client = null;
    let currentProfile = null;
    let currentChurchId = null;
    let manageableGroups = [];
    let currentSessions = [];
    let selectedSession = null;
    let latestCheckinUrl = '';
    // Keep the two session dropdowns compact and preserve the manager's choices on refresh.
    let sessionDropdownState = { upcoming: false, recent: false };

    const byId = id => document.getElementById(id);
    const escapeHTML = value => String(value ?? '').replace(/[&<>"']/g, char => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    }[char]));

    function showPageFeedback(message, type = 'info') {
        const box = byId('attendance-page-feedback');
        if (!box) return;
        const styles = {
            info: 'border-blue-200 bg-blue-50 text-blue-800',
            success: 'border-emerald-200 bg-emerald-50 text-emerald-800',
            error: 'border-rose-200 bg-rose-50 text-rose-800'
        };
        box.className = 'mb-5 rounded-xl border px-4 py-3 text-sm ' + (styles[type] || styles.info);
        box.textContent = message;
        box.classList.remove('hidden');
    }

    function showSelfResult(message, type = 'info') {
        const box = byId('attendance-self-checkin-result');
        if (!box) return;
        const styles = {
            info: 'border-blue-200 bg-blue-50 text-blue-800',
            success: 'border-emerald-200 bg-emerald-50 text-emerald-800',
            error: 'border-rose-200 bg-rose-50 text-rose-800'
        };
        box.className = 'mt-3 rounded-lg border px-3 py-2 text-sm ' + (styles[type] || styles.info);
        box.textContent = message;
        box.classList.remove('hidden');
    }

    function formatDate(value, includeTime = true) {
        if (!value) return 'Not set';
        const date = new Date(value);
        if (!Number.isFinite(date.getTime())) return 'Invalid date';
        return new Intl.DateTimeFormat(undefined, includeTime
            ? { dateStyle: 'medium', timeStyle: 'short' }
            : { dateStyle: 'medium' }).format(date);
    }

    function localDateString(date = new Date()) {
        const local = new Date(date.getTime() - date.getTimezoneOffset() * 60000);
        return local.toISOString().slice(0, 10);
    }

    async function waitForClient() {
        let attempts = 0;
        while (!window.sbClient && attempts < 30) {
            await new Promise(resolve => setTimeout(resolve, 150));
            attempts += 1;
        }
        return window.sbClient || window.supabaseClient || null;
    }

    async function callRpc(name, args = {}) {
        if (!client) throw new Error('The database connection is not ready.');
        const { data, error } = await client.rpc(name, args);
        if (error) throw error;
        return data;
    }

    async function initialize() {
        client = await waitForClient();
        if (!client) {
            showPageFeedback('Attendance could not connect to the database. Refresh the page and try again.', 'error');
            return;
        }

        const { data: { user }, error: userError } = await client.auth.getUser();
        if (userError || !user) {
            window.location.replace('login.html?redirect=' + encodeURIComponent('attendance.html'));
            return;
        }

        const { data: profile, error: profileError } = await client
            .from('profiles')
            .select('id,church_id,role,status,is_blocked,full_name,display_name')
            .eq('id', user.id)
            .maybeSingle();

        if (profileError || !profile || profile.status !== 'active' || profile.is_blocked === true) {
            showPageFeedback('An active member account is required to use attendance check-in.', 'error');
            return;
        }

        currentProfile = profile;
        currentChurchId = profile.church_id || null;
        byId('attendance-access-badge').textContent =
            profile.role === 'church_admin' ? 'Church Admin' :
            profile.role === 'pastor' ? 'Pastoral access' :
            profile.role === 'deacon' ? 'Group leadership access' : 'Member check-in';

        const timezoneInput = byId('attendance-time-zone');
        if (timezoneInput) {
            timezoneInput.value = Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
        }
        const dateInput = byId('attendance-start-date');
        if (dateInput) dateInput.value = localDateString();

        wireEvents();

        const params = new URLSearchParams(window.location.search);
        const sessionFromLink = params.get('session');
        const codeFromLink = params.get('code');
        if (sessionFromLink && codeFromLink) {
            window.history.replaceState({}, document.title, window.location.pathname);
            byId('attendance-self-session').value = sessionFromLink;
            byId('attendance-self-code').value = codeFromLink;
            await submitSelfCheckin(sessionFromLink, codeFromLink);
        }

        await loadMyHistory();
        await initializeManagerWorkspace();
    }

    function wireEvents() {
        byId('attendance-self-checkin-form')?.addEventListener('submit', async event => {
            event.preventDefault();
            await submitSelfCheckin(
                byId('attendance-self-session').value.trim(),
                byId('attendance-self-code').value.trim().toLowerCase()
            );
        });

        byId('attendance-session-type')?.addEventListener('change', updateGroupFieldVisibility);
        byId('attendance-schedule-form')?.addEventListener('submit', createSchedule);
        byId('attendance-refresh-button')?.addEventListener('click', refreshAttendance);
        byId('attendance-sessions-list')?.addEventListener('click', handleSessionListClick);
        byId('attendance-roster-body')?.addEventListener('click', handleRosterClick);
        byId('attendance-visitor-form')?.addEventListener('submit', saveVisitorCount);
        byId('attendance-open-button')?.addEventListener('click', () => setSelectedSessionStatus('open'));
        byId('attendance-close-button')?.addEventListener('click', () => setSelectedSessionStatus('closed'));
        byId('attendance-issue-code-button')?.addEventListener('click', issueCheckinCode);
        byId('attendance-qr-copy-button')?.addEventListener('click', copyCheckinLink);
        byId('attendance-history-refresh')?.addEventListener('click', loadMyHistory);
        byId('attendance-offline-enable-button')?.addEventListener('click', enableOfflineAttendanceMode);
    }

    function enableOfflineAttendanceMode() {
        try {
            const url = new URL(window.location.href);
            url.searchParams.set('bm-offline-attendance-queue', '1');
            window.location.assign(url.toString());
        } catch (_) {
            showPageFeedback('Offline mode could not be enabled on this page. Check the browser address and try again.', 'error');
        }
    }

    async function initializeManagerWorkspace() {
        if (!currentChurchId) return;

        try {
            manageableGroups = await callRpc('attendance_list_manageable_groups', {
                p_church_id: currentChurchId
            }) || [];
        } catch (error) {
            // A member without a group-leader assignment is not expected to manage rosters.
            manageableGroups = [];
            if (['church_admin', 'pastor'].includes(currentProfile.role)) {
                showPageFeedback(error?.message || 'Attendance management is not available for this church account.', 'error');
            }
        }

        const canCreateChurchService = ['church_admin', 'pastor'].includes(currentProfile.role);
        const canManageGroups = manageableGroups.length > 0;
        if (!canCreateChurchService && !canManageGroups) return;

        byId('attendance-manager-workspace')?.classList.remove('hidden');
        const offlineQueueEnabled = window.BMOfflineAttendanceQueue?.isEnabled?.() === true;
        byId('attendance-offline-opt-in')?.classList.toggle('hidden', offlineQueueEnabled);
        if (window.BMOfflineAttendanceQueue) {
            await window.BMOfflineAttendanceQueue.initialize({
                client,
                ownerUserId: currentProfile.id,
                expectedChurchId: currentChurchId,
                showFeedback: showPageFeedback,
                onSynced: async () => {
                    await loadSessions();
                    if (selectedSession) await loadSessionRoster(selectedSession.session_id);
                },
                onDiscard: operation => {
                    const button = byId('attendance-roster-body')?.querySelector(
                        '[data-save-roster-status="' + CSS.escape(operation.targetProfileId) + '"]'
                    );
                    if (button) {
                        button.disabled = false;
                        button.textContent = 'Save';
                    }
                }
            });
        }
        populateManagedGroups();
        updateGroupFieldVisibility();

        if (currentProfile.role === 'pastor') {
            byId('attendance-session-type').value = 'church_service';
            byId('attendance-session-type').querySelector('option[value="small_group"]').disabled = !canManageGroups;
        } else if (!canManageGroups && currentProfile.role !== 'church_admin') {
            byId('attendance-session-type').value = 'church_service';
        }

        await loadSessions();
    }

    function populateManagedGroups() {
        const select = byId('attendance-group-select');
        if (!select) return;
        select.innerHTML = '<option value="">Choose a group</option>' + manageableGroups.map(group =>
            '<option value="' + escapeHTML(group.group_id) + '">' + escapeHTML(group.group_name) + '</option>'
        ).join('');
    }

    function updateGroupFieldVisibility() {
        const smallGroup = byId('attendance-session-type')?.value === 'small_group';
        byId('attendance-group-field')?.classList.toggle('hidden', !smallGroup);
    }

    async function createSchedule(event) {
        event.preventDefault();
        const button = byId('attendance-create-schedule-button');
        const type = byId('attendance-session-type').value;
        const groupId = type === 'small_group' ? byId('attendance-group-select').value || null : null;
        if (type === 'small_group' && !groupId) {
            showPageFeedback('Choose a group for this recurring meeting.', 'error');
            return;
        }

        const startsOn = byId('attendance-start-date').value;
        const endsOn = byId('attendance-end-date').value || null;
        const churchTimeZone = byId('attendance-time-zone').value.trim();
        if (!byId('attendance-time-zone-confirmed').checked) {
            showPageFeedback('Confirm that the selected time zone, weekday, date and start time are the church’s local schedule before creating sessions.', 'error');
            return;
        }
        try {
            new Intl.DateTimeFormat('en-US', { timeZone: churchTimeZone }).format(new Date());
        } catch (_) {
            showPageFeedback('Enter a valid IANA time zone such as Africa/Kampala, Europe/London or America/New_York.', 'error');
            return;
        }
        if (endsOn && startsOn && endsOn < startsOn) {
            showPageFeedback('The schedule end date cannot be earlier than the start date.', 'error');
            return;
        }

        button.disabled = true;
        const original = button.innerHTML;
        button.innerHTML = '<i class="fas fa-spinner fa-spin" aria-hidden="true"></i> Creating…';
        try {
            const scheduleId = await callRpc('attendance_create_schedule', {
                p_church_id: currentChurchId,
                p_group_id: groupId,
                p_session_type: type,
                p_title: byId('attendance-session-title').value.trim(),
                p_location: byId('attendance-session-location').value.trim() || null,
                p_time_zone: churchTimeZone,
                p_day_of_week: Number(byId('attendance-weekday').value),
                p_local_start_time: byId('attendance-start-time').value,
                p_duration_minutes: Number(byId('attendance-duration').value),
                p_recurrence_interval_weeks: Number(byId('attendance-repeat').value),
                p_starts_on: startsOn,
                p_ends_on: endsOn
            });
            showPageFeedback('Recurring schedule created. Its upcoming sessions have been generated.', 'success');
            byId('attendance-schedule-form').reset();
            byId('attendance-start-date').value = localDateString();
            byId('attendance-time-zone').value = Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
            byId('attendance-time-zone-confirmed').checked = false;
            byId('attendance-session-type').value = 'church_service';
            updateGroupFieldVisibility();
            if (scheduleId) {
                await callRpc('attendance_expand_schedule', {
                    p_schedule_id: scheduleId,
                    p_days_forward: 90
                });
            }
            await loadSessions();
        } catch (error) {
            showPageFeedback(error?.message || 'Could not create the recurring schedule.', 'error');
        } finally {
            button.disabled = false;
            button.innerHTML = original;
        }
    }

    async function refreshAttendance() {
        await loadSessions();
        await loadMyHistory();
        if (selectedSession) await loadSessionRoster(selectedSession.session_id);
    }

    async function loadSessions() {
        if (!currentChurchId) return;
        const container = byId('attendance-sessions-list');
        captureSessionDropdownState();
        container.innerHTML = '<div class="bm-attendance-empty"><i class="fas fa-circle-notch fa-spin mr-2" aria-hidden="true"></i>Loading sessions…</div>';
        try {
            const from = new Date(Date.now() - 30 * 86400000).toISOString();
            const to = new Date(Date.now() + 90 * 86400000).toISOString();
            const data = await callRpc('attendance_list_sessions', {
                p_church_id: currentChurchId,
                p_from: from,
                p_to: to
            });
            currentSessions = Array.isArray(data) ? data : [];
            renderSessions();
        } catch (error) {
            container.innerHTML = '<div class="bm-attendance-empty text-rose-700">Could not load sessions: ' + escapeHTML(error?.message || 'Please try again.') + '</div>';
        }
    }

    function statusPill(status) {
        const value = String(status || 'scheduled').toLowerCase();
        return '<span class="bm-attendance-pill bm-attendance-status-' + escapeHTML(value) + '">' + escapeHTML(value.replace('_',' ')) + '</span>';
    }

    function captureSessionDropdownState() {
        const upcoming = byId('attendance-upcoming-sessions-dropdown');
        const recent = byId('attendance-recent-sessions-dropdown');
        if (upcoming) sessionDropdownState.upcoming = upcoming.open;
        if (recent) sessionDropdownState.recent = recent.open;
    }

    function renderSessionCards(sessions) {
        if (!sessions.length) {
            return '<div class="bm-attendance-empty">No sessions in this section.</div>';
        }

        return sessions.map(session => {
            const active = selectedSession?.session_id === session.session_id;
            const kind = session.session_type === 'small_group' ? (session.group_name || 'Small group') : 'Church service';
            const statusAction = session.status === 'open'
                ? '<button type="button" data-set-session-status="closed" data-session-id="' + escapeHTML(session.session_id) + '" class="bm-attendance-secondary text-[10px]">Close</button>'
                : session.status === 'scheduled' || session.status === 'closed'
                    ? '<button type="button" data-set-session-status="open" data-session-id="' + escapeHTML(session.session_id) + '" class="bm-attendance-secondary text-[10px]">Open</button>'
                    : '';
            return '<article class="grid gap-2 rounded-xl border border-slate-200 p-3 ' + (active ? 'bg-blue-50' : 'bg-white') + '">' +
                '<button type="button" data-select-session="' + escapeHTML(session.session_id) + '" aria-pressed="' + (active ? 'true' : 'false') + '" class="bm-attendance-session">' +
                    '<span class="min-w-0"><strong class="block text-sm font-extrabold text-slate-900">' + escapeHTML(session.title) + '</strong>' +
                    '<span class="mt-1 block text-[11px] text-slate-500">' + escapeHTML(kind) + ' · ' + escapeHTML(formatDate(session.starts_at)) + '</span>' +
                    '<span class="mt-1 block text-[10px] text-slate-400">' + escapeHTML(session.location || 'Location not set') + '</span></span>' +
                    '<span class="shrink-0">' + statusPill(session.status) + '</span>' +
                '</button>' +
                '<div class="flex flex-wrap items-center justify-between gap-2">' +
                    '<span class="text-[10px] text-slate-500">' + Number(session.present_count || 0) + ' present · ' + Number(session.visitor_count || 0) + ' visitors</span>' +
                    '<span class="flex gap-2">' + statusAction + '</span>' +
                '</div></article>';
        }).join('');
    }

    function renderSessions() {
        const container = byId('attendance-sessions-list');
        captureSessionDropdownState();

        const now = Date.now();
        const upcoming = [];
        const recent = [];
        currentSessions.forEach(session => {
            const startsAt = new Date(session.starts_at).getTime();
            if (Number.isFinite(startsAt) && startsAt >= now) upcoming.push(session);
            else recent.push(session);
        });

        // Upcoming sessions are chronological; recent sessions are newest first.
        upcoming.sort((a, b) => new Date(a.starts_at).getTime() - new Date(b.starts_at).getTime());
        recent.sort((a, b) => new Date(b.starts_at).getTime() - new Date(a.starts_at).getTime());

        const dropdown = (kind, label, sessions, description) => {
            const open = sessionDropdownState[kind] ? ' open' : '';
            const count = sessions.length;
            const countLabel = count + (count === 1 ? ' session' : ' sessions');
            return '<details id="attendance-' + kind + '-sessions-dropdown" class="bm-attendance-session-dropdown"' + open + '>' +
                '<summary aria-label="' + label + ', ' + countLabel + '">' +
                    '<span class="flex min-w-0 items-center gap-3">' +
                        '<span class="min-w-0"><span class="block">' + label + '</span>' +
                        '<span class="mt-0.5 block text-[10px] font-medium text-slate-500">' + description + '</span></span>' +
                        '<span class="shrink-0 rounded-full bg-blue-50 px-2.5 py-1 text-[10px] font-extrabold text-blue-800">' + count + '</span>' +
                    '</span>' +
                    '<i class="bm-attendance-session-chevron fas fa-chevron-down shrink-0" aria-hidden="true"></i>' +
                '</summary>' +
                '<div id="attendance-' + kind + '-sessions-list" class="bm-attendance-session-dropdown__items">' +
                    renderSessionCards(sessions) +
                '</div>' +
            '</details>';
        };

        container.innerHTML = '<div class="grid gap-3">' +
            dropdown('upcoming', 'Upcoming Sessions', upcoming, 'Next scheduled services and group meetings') +
            dropdown('recent', 'Recent Sessions', recent, 'Previous sessions and their recorded totals') +
            '</div>';

        const upcomingDetails = byId('attendance-upcoming-sessions-dropdown');
        const recentDetails = byId('attendance-recent-sessions-dropdown');
        upcomingDetails?.addEventListener('toggle', () => {
            sessionDropdownState.upcoming = upcomingDetails.open;
        });
        recentDetails?.addEventListener('toggle', () => {
            sessionDropdownState.recent = recentDetails.open;
        });
    }

    async function handleSessionListClick(event) {
        const statusButton = event.target.closest('[data-set-session-status]');
        if (statusButton) {
            await changeSessionStatus(statusButton.dataset.sessionId, statusButton.dataset.setSessionStatus);
            return;
        }
        const selectButton = event.target.closest('[data-select-session]');
        if (selectButton) await loadSessionRoster(selectButton.dataset.selectSession);
    }

    async function changeSessionStatus(sessionId, status) {
        try {
            await callRpc('attendance_set_session_status', {
                p_session_id: sessionId,
                p_new_status: status,
                p_reason: null
            });
            showPageFeedback(status === 'open' ? 'Session check-in opened.' : 'Session closed.', 'success');
            await loadSessions();
            if (selectedSession?.session_id === sessionId) await loadSessionRoster(sessionId);
        } catch (error) {
            showPageFeedback(error?.message || 'Could not update the session status.', 'error');
        }
    }

    async function loadSessionRoster(sessionId) {
        const session = currentSessions.find(item => item.session_id === sessionId);
        if (!session) return;
        selectedSession = session;
        const startsAt = new Date(session.starts_at).getTime();
        sessionDropdownState[Number.isFinite(startsAt) && startsAt >= Date.now() ? 'upcoming' : 'recent'] = true;
        renderSessions();
        byId('attendance-session-detail').classList.remove('hidden');
        byId('attendance-detail-title').textContent = session.title;
        byId('attendance-detail-meta').textContent =
            (session.group_name ? session.group_name + ' · ' : 'Church service · ') +
            formatDate(session.starts_at) + ' – ' + formatDate(session.ends_at) + ' · ' + (session.location || 'No location set');
        byId('attendance-expected-count').textContent = Number(session.expected_count || 0);
        byId('attendance-present-count').textContent = Number(session.present_count || 0);
        byId('attendance-other-count').textContent =
            Number(session.late_count || 0) + ' / ' +
            Number(session.excused_count || 0) + ' / ' +
            Number(session.absent_count || 0);
        byId('attendance-visitor-count').textContent = Number(session.visitor_count || 0);
        byId('attendance-visitor-total').value = Number(session.visitor_count || 0);
        byId('attendance-open-button').classList.toggle('hidden', session.status === 'open' || session.status === 'cancelled');
        byId('attendance-close-button').classList.toggle('hidden', session.status !== 'open');
        byId('attendance-issue-code-button').classList.toggle('hidden', session.status !== 'open');
        byId('attendance-qr-panel').classList.add('hidden');

        const tbody = byId('attendance-roster-body');
        tbody.innerHTML = '<tr><td colspan="4" class="text-center text-slate-400">Loading roster…</td></tr>';
        try {
            const data = await callRpc('attendance_get_session_roster', { p_session_id: sessionId });
            renderRoster(Array.isArray(data) ? data : []);
        } catch (error) {
            tbody.innerHTML = '<tr><td colspan="4" class="text-center text-rose-600">Could not load the roster: ' + escapeHTML(error?.message || 'Please try again.') + '</td></tr>';
        }
    }

    function renderRoster(rows) {
        const tbody = byId('attendance-roster-body');
        if (!rows.length) {
            tbody.innerHTML = '<tr><td colspan="4" class="text-center text-slate-400">No active members are on this session roster.</td></tr>';
            return;
        }
        const statuses = [
            ['present','Present'],['late','Late'],['excused','Excused'],['absent','Absent']
        ];
        tbody.innerHTML = rows.map(row => {
            const current = row.attendance_status || 'not_marked';
            const selectedValue = current === 'not_marked' ? '' : current;
            return '<tr><td><strong class="text-slate-900">' + escapeHTML(row.display_name || 'Member') + '</strong></td>' +
                '<td>' + escapeHTML(row.role || 'member') + '</td><td>' +
                '<select data-roster-status="' + escapeHTML(row.profile_id) + '" data-current-status="' + escapeHTML(current) + '" class="bm-attendance-input min-w-[120px] py-1">' +
                '<option value="" disabled' + (selectedValue === '' ? ' selected' : '') + '>Choose status</option>' +
                statuses.map(([value,label]) => '<option value="' + value + '"' + (value === selectedValue ? ' selected' : '') + '>' + label + '</option>').join('') +
                '</select></td><td><button type="button" data-save-roster-status="' + escapeHTML(row.profile_id) + '" class="bm-attendance-secondary">Save</button></td></tr>';
        }).join('');
    }

    async function handleRosterClick(event) {
        const button = event.target.closest('[data-save-roster-status]');
        if (!button || !selectedSession) return;
        const profileId = button.dataset.saveRosterStatus;
        const select = byId('attendance-roster-body').querySelector('[data-roster-status="' + CSS.escape(profileId) + '"]');
        if (!select) return;
        const next = select.value;
        const previous = select.dataset.currentStatus || 'not_marked';
        if (!['present','late','excused','absent'].includes(next)) {
            showPageFeedback('Choose an attendance status before saving.', 'error');
            return;
        }
        if (navigator.onLine === false) {
            if (previous !== 'not_marked') {
                showPageFeedback('Corrections to existing attendance cannot be queued offline. Reconnect and save the correction online.', 'error');
                return;
            }
            if (selectedSession.status === 'cancelled') {
                showPageFeedback('Cancelled sessions cannot accept offline attendance marks.', 'error');
                return;
            }
            if (!window.BMOfflineAttendanceQueue?.isEnabled()) {
                showPageFeedback('You are offline. This attendance mark was not saved. Reconnect before recording attendance.', 'error');
                return;
            }
            button.disabled = true;
            try {
                await window.BMOfflineAttendanceQueue.enqueue({
                    expectedChurchId: currentChurchId,
                    sessionId: selectedSession.session_id,
                    targetProfileId: profileId,
                    attendanceStatus: next
                });
                button.textContent = 'Saved locally';
                showPageFeedback('Saved on this device — not synced. This mark is not yet part of church attendance records.', 'success');
                await window.BMOfflineAttendanceQueue.refresh();
            } catch (error) {
                showPageFeedback(error?.message || 'This device could not safely save the offline attendance mark.', 'error');
                button.disabled = false;
            }
            return;
        }
        let reason = null;
        if (previous !== 'not_marked' && previous !== next) {
            reason = window.prompt('Explain this attendance correction (8–500 characters):');
            if (reason === null) return;
            reason = reason.trim();
            if (reason.length < 8 || reason.length > 500) {
                showPageFeedback('Please provide a correction reason between 8 and 500 characters.', 'error');
                return;
            }
        }
        button.disabled = true;
        try {
            await callRpc('attendance_mark_member', {
                p_session_id: selectedSession.session_id,
                p_profile_id: profileId,
                p_status: next,
                p_reason: reason
            });
            showPageFeedback('Attendance saved.', 'success');
            await loadSessions();
            await loadSessionRoster(selectedSession.session_id);
        } catch (error) {
            showPageFeedback(error?.message || 'Could not save attendance.', 'error');
            button.disabled = false;
        }
    }

    async function saveVisitorCount(event) {
        event.preventDefault();
        if (!selectedSession) return;
        const count = Number(byId('attendance-visitor-total').value);
        const reason = byId('attendance-visitor-reason').value.trim();
        if (reason.length < 8 || reason.length > 500) {
            showPageFeedback('Please provide a visitor-count note between 8 and 500 characters.', 'error');
            return;
        }
        try {
            await callRpc('attendance_set_visitor_count', {
                p_session_id: selectedSession.session_id,
                p_visitor_count: count,
                p_reason: reason
            });
            byId('attendance-visitor-reason').value = '';
            showPageFeedback('Anonymous visitor count saved.', 'success');
            await loadSessions();
            await loadSessionRoster(selectedSession.session_id);
        } catch (error) {
            showPageFeedback(error?.message || 'Could not save visitor count.', 'error');
        }
    }

    async function setSelectedSessionStatus(status) {
        if (!selectedSession) return;
        await changeSessionStatus(selectedSession.session_id, status);
    }

    async function issueCheckinCode() {
        if (!selectedSession) return;
        try {
            const result = await callRpc('attendance_issue_checkin_code', {
                p_session_id: selectedSession.session_id
            });
            const row = Array.isArray(result) ? result[0] : result;
            if (!row?.checkin_code || !row?.checkin_url_path) {
                throw new Error('The session did not return a check-in link.');
            }
            latestCheckinUrl = new URL(row.checkin_url_path, window.location.origin).toString();
            const panel = byId('attendance-qr-panel');
            const qrOutput = byId('attendance-qr-output');
            qrOutput.innerHTML = '';
            if (window.QRCode) {
                new window.QRCode(qrOutput, {
                    text: latestCheckinUrl,
                    width: 196,
                    height: 196,
                    correctLevel: window.QRCode.CorrectLevel?.M || 0
                });
            } else {
                qrOutput.textContent = 'QR display is unavailable in this browser. Use the secure link below.';
            }
            byId('attendance-qr-expiry').textContent = 'Expires ' + formatDate(row.expires_at);
            byId('attendance-qr-fallback').textContent = 'Check-in code: ' + row.checkin_code;
            panel.classList.remove('hidden');
            showPageFeedback('A new check-in code has been issued. Older codes for this session are no longer valid.', 'success');
        } catch (error) {
            showPageFeedback(error?.message || 'Could not issue a check-in code.', 'error');
        }
    }

    async function copyCheckinLink() {
        if (!latestCheckinUrl) return;
        try {
            await navigator.clipboard.writeText(latestCheckinUrl);
            showPageFeedback('Check-in link copied.', 'success');
        } catch (_) {
            showPageFeedback('Copy is unavailable here. Share the displayed QR code or copy the address from the browser.', 'error');
        }
    }

    async function submitSelfCheckin(sessionId, code) {
        const button = byId('attendance-self-checkin-form')?.querySelector('button[type="submit"]');
        if (!sessionId || !code) {
            showSelfResult('Enter both the session ID and check-in code.', 'error');
            return;
        }
        if (button) button.disabled = true;
        try {
            const result = await callRpc('attendance_self_checkin', {
                p_session_id: sessionId,
                p_checkin_code: code.toLowerCase()
            });
            if (result?.status === 'already_checked_in') {
                showSelfResult('You are already checked in for ' + (result.title || 'this session') + '.', 'info');
            } else if (result?.status === 'checked_in') {
                showSelfResult('Check-in complete for ' + (result.title || 'this session') + '.', 'success');
            } else {
                throw new Error('The attendance service returned an unexpected result.');
            }
            byId('attendance-self-code').value = '';
            await loadMyHistory();
        } catch (error) {
            showSelfResult(error?.message || 'Unable to complete check-in. Confirm the code and session time.', 'error');
        } finally {
            if (button) button.disabled = false;
        }
    }

    async function loadMyHistory() {
        const container = byId('attendance-my-history');
        if (!container) return;
        container.innerHTML = '<div class="bm-attendance-empty">Loading your history…</div>';
        try {
            const data = await callRpc('attendance_my_history', { p_limit: 50 });
            const rows = Array.isArray(data) ? data : [];
            if (!rows.length) {
                container.innerHTML = '<div class="bm-attendance-empty">No attendance records have been recorded for your account yet.</div>';
                return;
            }
            container.innerHTML = rows.map(row => '<article class="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-slate-200 p-3">' +
                '<div><strong class="block text-sm text-slate-900">' + escapeHTML(row.title || 'Church session') + '</strong>' +
                '<span class="mt-1 block text-xs text-slate-500">' + escapeHTML(row.church_name || '') +
                (row.group_name ? ' · ' + escapeHTML(row.group_name) : '') + ' · ' + escapeHTML(formatDate(row.starts_at)) + '</span></div>' +
                '<div class="text-right"><span class="bm-attendance-pill ' + (row.attendance_status === 'present' ? 'bg-emerald-50 text-emerald-800' : 'bg-slate-100 text-slate-700') + '">' +
                escapeHTML(row.attendance_status || '') + '</span><span class="mt-1 block text-[10px] text-slate-400">' +
                escapeHTML(row.checkin_method || 'manual') + '</span></div></article>').join('');
        } catch (error) {
            container.innerHTML = '<div class="bm-attendance-empty text-rose-700">Could not load attendance history: ' + escapeHTML(error?.message || 'Please try again.') + '</div>';
        }
    }

    document.addEventListener('DOMContentLoaded', initialize);
})();
