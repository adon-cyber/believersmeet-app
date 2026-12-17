/* P2.1 Pastoral Care member + assigned Pastor workspace.
 * All case access is through narrow server-side RPCs; no direct case-table
 * reads or writes are performed by the browser.
 */
(function () {
    'use strict';

    const state = { client: null, user: null, profile: null, consentVersion: null };
    const $ = id => document.getElementById(id);
    const categories = {
        home_visit: 'Home visit',
        bereavement_support: 'Bereavement support',
        practical_support: 'Practical or community support',
        pastoral_follow_up: 'Pastoral follow-up'
    };
    const statusLabels = {
        submitted: 'Submitted',
        assigned: 'Assigned',
        contacted: 'Contacted',
        closed: 'Closed',
        withdrawn: 'Withdrawn'
    };

    const escapeHtml = value => String(value ?? '').replace(/[&<>"']/g, ch => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    })[ch]);

    function notice(message, kind = 'info') {
        const element = $('pastoral-care-notice');
        element.className = 'mb-5 rounded-xl border px-4 py-3 text-sm';
        const styles = kind === 'error'
            ? ['border-rose-200', 'bg-rose-50', 'text-rose-800']
            : kind === 'success'
                ? ['border-emerald-200', 'bg-emerald-50', 'text-emerald-800']
                : ['border-blue-200', 'bg-blue-50', 'text-blue-800'];
        element.classList.add(...styles);
        element.textContent = message;
        element.classList.remove('hidden');
    }

    function isUnavailableRpc(error) {
        const code = String(error?.code || '');
        const message = String(error?.message || '').toLowerCase();
        return code === 'PGRST202' || code === '42883' ||
            message.includes('could not find the function') ||
            message.includes('function') && message.includes('does not exist');
    }

    function formatDate(value) {
        if (!value) return 'Date unavailable';
        const parsed = new Date(value);
        return Number.isNaN(parsed.getTime()) ? 'Date unavailable' : parsed.toLocaleString();
    }

    function statusClass(status) {
        if (status === 'closed' || status === 'withdrawn') {
            return 'bg-slate-100 text-slate-700';
        }
        if (status === 'contacted') return 'bg-emerald-50 text-emerald-800';
        return 'bg-blue-50 text-blue-800';
    }

    async function waitForClient() {
        for (let attempt = 0; attempt < 40; attempt += 1) {
            const client = window.sbClient || window.supabaseClient;
            if (client) return client;
            await new Promise(resolve => setTimeout(resolve, 100));
        }
        throw new Error('BelieversMeet could not connect to the database. Refresh and try again.');
    }

    async function loadProfile() {
        const { data: authData, error: authError } = await state.client.auth.getUser();
        if (authError) throw authError;
        if (!authData?.user) {
            window.location.replace('login.html?redirect=pastoral-care.html');
            return false;
        }
        state.user = authData.user;

        const { data: profile, error } = await state.client
            .from('profiles')
            .select('id, church_id, role, status, is_blocked')
            .eq('id', state.user.id)
            .maybeSingle();

        if (error) throw error;
        if (!profile || profile.status !== 'active' || profile.is_blocked === true || !profile.church_id) {
            throw new Error('An active, unblocked profile linked to a church is required.');
        }
        state.profile = profile;
        return true;
    }

    function showRoleView(viewId) {
        $('pastoral-care-loading').classList.add('hidden');
        $(viewId).classList.remove('hidden');
    }

    function showUnavailable() {
        $('pastoral-care-loading').classList.add('hidden');
        $('member-care-view').classList.add('hidden');
        $('pastor-care-view').classList.add('hidden');
        $('pastoral-care-role-unavailable').classList.add('hidden');
        notice('The Pastoral Care service is not installed in this environment yet. No request was submitted. Please use your existing church support channel.', 'info');
    }

    async function initializeMemberView() {
        showRoleView('member-care-view');

        const [policyResult, requestResult] = await Promise.all([
            state.client.rpc('get_pastoral_care_intake_policy'),
            state.client.rpc('get_my_pastoral_care_requests')
        ]);

        if (policyResult.error) {
            if (isUnavailableRpc(policyResult.error)) {
                showUnavailable();
                return;
            }
            throw policyResult.error;
        }
        if (requestResult.error) {
            if (isUnavailableRpc(requestResult.error)) {
                showUnavailable();
                return;
            }
            throw requestResult.error;
        }

        const policy = Array.isArray(policyResult.data) ? policyResult.data[0] : policyResult.data;
        const formCard = $('care-request-form-card');
        const unavailable = $('care-service-unavailable');

        if (!policy?.is_enabled) {
            unavailable.classList.remove('hidden');
            formCard.classList.add('hidden');
        } else {
            state.consentVersion = policy.consent_version;
            // Treat church-authored consent text as text, never as HTML.
            $('care-consent-notice').textContent = policy.consent_text || '';
            formCard.classList.remove('hidden');
            unavailable.classList.add('hidden');
        }

        renderMemberRequests(requestResult.data || []);
    }

    function renderMemberRequests(rows) {
        const host = $('my-pastoral-care-requests');
        if (!Array.isArray(rows) || rows.length === 0) {
            host.innerHTML = '<div class="rounded-xl border border-dashed border-slate-200 px-4 py-8 text-center text-sm text-slate-500">You have not submitted a pastoral-care request.</div>';
            return;
        }

        host.innerHTML = rows.map(row => {
            const status = statusLabels[row.request_status] || 'Status unavailable';
            const category = categories[row.category] || 'Pastoral-care request';
            const withdraw = row.can_withdraw === true
                ? '<button type="button" data-care-withdraw="' + escapeHtml(row.request_id) + '" class="rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs font-semibold text-slate-700 hover:border-rose-200 hover:text-rose-700">Withdraw request</button>'
                : '';
            return '<article class="flex flex-col gap-3 rounded-xl border border-slate-200 p-4 sm:flex-row sm:items-center sm:justify-between">' +
                '<div class="min-w-0"><p class="font-semibold text-slate-900">' + escapeHtml(category) + '</p>' +
                '<p class="mt-1 text-xs text-slate-500">Submitted ' + escapeHtml(formatDate(row.submitted_at)) + '</p></div>' +
                '<div class="flex flex-wrap items-center gap-2"><span class="rounded-full px-3 py-1 text-xs font-bold ' + statusClass(row.request_status) + '">' + escapeHtml(status) + '</span>' +
                withdraw + '</div></article>';
        }).join('');
    }

    async function loadPastorQueue() {
        const host = $('pastor-pastoral-care-queue');
        host.innerHTML = '<p class="py-5 text-center text-sm text-slate-500"><i class="fas fa-circle-notch fa-spin mr-2"></i> Loading assigned requests…</p>';
        const { data, error } = await state.client.rpc('get_my_pastoral_care_inbox');
        if (error) {
            if (isUnavailableRpc(error)) {
                showUnavailable();
                return;
            }
            throw error;
        }
        renderPastorQueue(data || []);
    }

    function renderPastorQueue(rows) {
        const host = $('pastor-pastoral-care-queue');
        if (!Array.isArray(rows) || rows.length === 0) {
            host.innerHTML = '<div class="rounded-xl border border-dashed border-slate-200 px-4 py-8 text-center"><p class="font-semibold text-slate-700">No open pastoral-care assignments</p><p class="mt-1 text-sm text-slate-500">New requests assigned to you will appear here.</p></div>';
            return;
        }

        host.innerHTML = rows.map(row => {
            const category = categories[row.category] || 'Pastoral-care request';
            const status = statusLabels[row.request_status] || 'Open';
            const markContacted = row.assignment_status === 'assigned'
                ? '<button type="button" data-care-assignment="' + escapeHtml(row.assignment_id) + '" data-care-status="contacted" class="rounded-lg border border-blue-200 bg-blue-50 px-3 py-2 text-xs font-bold text-blue-800 hover:bg-blue-100">Mark contacted</button>'
                : '';
            const close = '<button type="button" data-care-assignment="' + escapeHtml(row.assignment_id) + '" data-care-status="closed" class="rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs font-bold text-slate-700 hover:border-slate-400">Close request</button>';
            return '<article class="rounded-xl border border-slate-200 p-4">' +
                '<div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">' +
                '<div class="min-w-0"><p class="font-semibold text-slate-900">' + escapeHtml(category) + '</p>' +
                '<p class="mt-1 text-sm text-slate-600">Requester: ' + escapeHtml(row.requester_name || 'Member') + '</p>' +
                '<p class="mt-1 text-xs text-slate-500">' + escapeHtml(row.church_name || 'Your church') + ' · Submitted ' + escapeHtml(formatDate(row.submitted_at)) + '</p>' +
                '<p class="mt-1 text-xs text-slate-500">Assigned ' + escapeHtml(formatDate(row.assigned_at)) + '</p></div>' +
                '<span class="inline-flex w-fit rounded-full px-3 py-1 text-xs font-bold ' + statusClass(row.request_status) + '">' + escapeHtml(status) + '</span></div>' +
                '<div class="mt-4 flex flex-wrap gap-2">' + markContacted + close + '</div></article>';
        }).join('');
    }

    async function submitRequest(event) {
        event.preventDefault();
        const category = $('care-category').value;
        if (!categories[category] || !$('care-consent-checkbox').checked || !state.consentVersion) {
            notice('Choose a request category and accept the current church privacy notice before submitting.', 'error');
            return;
        }

        const button = $('care-submit-button');
        button.disabled = true;
        button.innerHTML = '<i class="fas fa-circle-notch fa-spin"></i> Submitting…';
        try {
            const { error } = await state.client.rpc('submit_pastoral_care_request', {
                p_category: category,
                p_consent_version: state.consentVersion
            });
            if (error) throw error;
            $('pastoral-care-request-form').reset();
            notice('Your private request was submitted to the Pastors appointed by your church.', 'success');
            await initializeMemberView();
        } catch (error) {
            notice(error?.message || 'Your request could not be submitted. Please try again.', 'error');
        } finally {
            button.disabled = false;
            button.innerHTML = '<i class="fas fa-paper-plane"></i> Submit private request';
        }
    }

    async function withdrawRequest(requestId) {
        if (!requestId || !window.confirm('Withdraw this pastoral-care request? The request will remain subject to your church retention policy.')) return;
        try {
            const { error } = await state.client.rpc('withdraw_my_pastoral_care_request', {
                p_request_id: requestId
            });
            if (error) throw error;
            notice('Your request was withdrawn.', 'success');
            await initializeMemberView();
        } catch (error) {
            notice(error?.message || 'This request could not be withdrawn.', 'error');
        }
    }

    async function updateAssignment(assignmentId, nextStatus) {
        if (!assignmentId || !['contacted', 'closed'].includes(nextStatus)) return;
        const confirmText = nextStatus === 'closed'
            ? 'Close this pastoral-care request? The configured retention period will begin.'
            : 'Mark this request as contacted?';
        if (!window.confirm(confirmText)) return;

        try {
            const { error } = await state.client.rpc('update_my_pastoral_care_assignment_status', {
                p_assignment_id: assignmentId,
                p_new_status: nextStatus
            });
            if (error) throw error;
            notice(nextStatus === 'closed' ? 'The request was closed.' : 'The request was marked contacted.', 'success');
            await loadPastorQueue();
        } catch (error) {
            notice(error?.message || 'The assigned request could not be updated.', 'error');
        }
    }

    function bindEvents() {
        $('pastoral-care-request-form').addEventListener('submit', submitRequest);
        $('care-refresh-requests').addEventListener('click', () => initializeMemberView().catch(error => notice(error.message, 'error')));
        $('pastor-care-refresh').addEventListener('click', () => loadPastorQueue().catch(error => notice(error.message, 'error')));
        $('my-pastoral-care-requests').addEventListener('click', event => {
            const button = event.target.closest('[data-care-withdraw]');
            if (button) withdrawRequest(button.dataset.careWithdraw);
        });
        $('pastor-pastoral-care-queue').addEventListener('click', event => {
            const button = event.target.closest('[data-care-assignment]');
            if (button) updateAssignment(button.dataset.careAssignment, button.dataset.careStatus);
        });
    }

    async function initialize() {
        try {
            state.client = await waitForClient();
            if (!await loadProfile()) return;
            bindEvents();

            if (state.profile.role === 'church_admin') {
                window.location.replace('pastoral-care-admin.html');
                return;
            } else if (state.profile.role === 'pastor') {
                showRoleView('pastor-care-view');
                await loadPastorQueue();
            } else if (state.profile.role === 'member') {
                await initializeMemberView();
            } else {
                showRoleView('pastoral-care-role-unavailable');
            }
        } catch (error) {
            $('pastoral-care-loading').classList.add('hidden');
            notice(error?.message || 'Pastoral Care could not be loaded. Please try again.', 'error');
        }
    }

    document.addEventListener('DOMContentLoaded', initialize);
})();
