/* BelieversMeet M2 — consent-based directory-only organisation affiliations. */
(function () {
    'use strict';

    const $ = (id) => document.getElementById(id);
    const state = {
        client: null,
        userId: null,
        organizations: [],
        selectedOrganizationId: null,
        selectedTarget: null,
        searchTimer: null,
        editingApplicationId: null
    };

    function escapeHTML(value) {
        return String(value ?? '').replace(/[&<>"']/g, (character) => ({
            '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
        })[character]);
    }

    function humanize(value) {
        return String(value || '').replace(/_/g, ' ').replace(/\b\w/g, (letter) => letter.toUpperCase());
    }

    function showFeedback(message, kind = 'success') {
        const host = $('aff-feedback');
        host.textContent = message;
        host.className = 'mb-6 rounded-xl border px-4 py-3 text-sm font-semibold';
        if (kind === 'error') {
            host.classList.add('border-red-200', 'bg-red-50', 'text-red-800');
        } else {
            host.classList.add('border-emerald-200', 'bg-emerald-50', 'text-emerald-800');
        }
        host.classList.remove('hidden');
        host.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    }

    function showError(message) {
        $('aff-loading').classList.add('hidden');
        $('aff-workspace').classList.add('hidden');
        $('aff-error-message').textContent = message;
        $('aff-error').classList.remove('hidden');
    }

    function formatDate(value) {
        if (!value) return 'Date unavailable';
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return 'Date unavailable';
        return date.toLocaleString('en-UG', {
            timeZone: 'Africa/Kampala',
            dateStyle: 'medium',
            timeStyle: 'short'
        });
    }

    function statusPresentation(application) {
        const status = String(application.application_status || '').toLowerCase();
        if (status === 'approved' && application.affiliation_status === 'active') {
            return { label: 'Active directory affiliation', tone: 'good' };
        }
        if (status === 'approved' && application.affiliation_status === 'ended') {
            return { label: 'Affiliation ended', tone: 'warn' };
        }
        const labels = {
            pending_target_consent: 'Awaiting network Owner consent',
            pending_platform_review: 'Awaiting Super Admin review',
            changes_requested: 'Changes requested',
            rejected: 'Not approved',
            withdrawn: 'Withdrawn'
        };
        return {
            label: labels[status] || humanize(status || 'pending'),
            tone: status === 'rejected' || status === 'withdrawn' ? 'warn' : ''
        };
    }

    function setSelectedTarget(target) {
        state.selectedTarget = target;
        const host = $('aff-target-selected');
        if (!target) {
            host.classList.add('hidden');
            host.textContent = '';
            $('aff-submit').disabled = true;
            return;
        }
        host.innerHTML =
            '<div class="flex flex-wrap items-center justify-between gap-2">' +
                '<span><strong>Selected network:</strong> ' + escapeHTML(target.target_organization_name || target.organization_name || '') +
                (target.primary_church_name ? ' · ' + escapeHTML(target.primary_church_name) : '') + '</span>' +
                '<button id="aff-target-clear" type="button" class="text-xs font-extrabold text-blue-700 underline">Change</button>' +
            '</div>';
        host.classList.remove('hidden');
        $('aff-submit').disabled = false;
        $('aff-target-search').value = target.target_organization_name || target.organization_name || '';
        $('aff-target-results').classList.add('hidden');
        $('aff-target-clear')?.addEventListener('click', () => {
            setSelectedTarget(null);
            $('aff-target-search').value = '';
            $('aff-target-search').focus();
        });
    }

    async function searchTargets() {
        const query = $('aff-target-search').value.trim();
        setSelectedTarget(null);
        const host = $('aff-target-results');
        if (query.length < 2 || !state.selectedOrganizationId) {
            host.classList.add('hidden');
            host.innerHTML = '';
            return;
        }

        host.classList.remove('hidden');
        host.innerHTML = '<p class="rounded-lg border border-slate-200 bg-slate-50 px-3 py-3 text-xs text-slate-500">Searching active organisations…</p>';

        try {
            const { data, error } = await state.client.rpc('search_my_organization_affiliation_targets', {
                p_source_organization_id: state.selectedOrganizationId,
                p_search: query
            });
            if (error) throw error;
            const targets = Array.isArray(data) ? data : [];
            if (!targets.length) {
                host.innerHTML = '<p class="rounded-lg border border-slate-200 bg-slate-50 px-3 py-3 text-xs text-slate-500">No eligible active organisation matched that search. Check the name or contact the network Owner.</p>';
                return;
            }
            host.innerHTML = targets.map((target) =>
                '<button type="button" class="bm-aff-result" data-aff-target="' + escapeHTML(target.target_organization_id) + '">' +
                    '<span class="block text-sm font-extrabold text-slate-900">' + escapeHTML(target.target_organization_name) + '</span>' +
                    '<span class="mt-1 block text-xs text-slate-500">' + escapeHTML(target.primary_church_name || 'Primary church unavailable') +
                    (target.country_code ? ' · ' + escapeHTML(target.country_code) : '') +
                    ' · ' + Number(target.approved_branch_count || 0) + ' approved branch(es)</span>' +
                '</button>'
            ).join('');
            host.querySelectorAll('[data-aff-target]').forEach((button) => {
                button.addEventListener('click', () => {
                    const target = targets.find((item) => item.target_organization_id === button.dataset.affTarget);
                    if (target) setSelectedTarget(target);
                });
            });
        } catch (error) {
            console.error('[organization-affiliations] target search failed:', error);
            host.innerHTML = '<p class="rounded-lg border border-amber-200 bg-amber-50 px-3 py-3 text-xs text-amber-800">The organisation search is unavailable. Refresh the page and try again.</p>';
        }
    }

    function applicationActions(application) {
        const status = String(application.application_status || '').toLowerCase();
        const sourceSide = application.viewer_side === 'source';
        const buttons = [];

        if (status === 'pending_target_consent' && !sourceSide) {
            buttons.push('<button type="button" class="bm-aff-action primary" data-aff-action="accept" data-aff-id="' + escapeHTML(application.application_id) + '">Accept affiliation</button>');
            buttons.push('<button type="button" class="bm-aff-action danger" data-aff-action="decline" data-aff-id="' + escapeHTML(application.application_id) + '">Decline</button>');
        }
        if (sourceSide && ['pending_target_consent', 'pending_platform_review', 'changes_requested'].includes(status)) {
            if (status === 'changes_requested') {
                buttons.push('<button type="button" class="bm-aff-action primary" data-aff-action="resubmit" data-aff-id="' + escapeHTML(application.application_id) + '">Revise and resubmit</button>');
            }
            buttons.push('<button type="button" class="bm-aff-action danger" data-aff-action="withdraw" data-aff-id="' + escapeHTML(application.application_id) + '">Withdraw request</button>');
        }
        if (status === 'approved' && application.affiliation_status === 'active') {
            buttons.push('<button type="button" class="bm-aff-action danger" data-aff-action="end" data-aff-id="' + escapeHTML(application.affiliation_id) + '">End affiliation</button>');
        }
        return buttons.length ? '<div class="mt-3 flex flex-wrap gap-2">' + buttons.join('') + '</div>' : '';
    }

    function renderApplications(applications) {
        const host = $('aff-application-list');
        if (!applications.length) {
            host.innerHTML = '<div class="rounded-xl border border-slate-200 bg-slate-50 px-4 py-5 text-sm text-slate-500">No affiliation requests or relationships are recorded for this organisation.</div>';
            return;
        }

        host.innerHTML = applications.map((application) => {
            const status = statusPresentation(application);
            const otherName = application.viewer_side === 'source'
                ? application.target_organization_name
                : application.source_organization_name;
            const sideLabel = application.viewer_side === 'source' ? 'Your church is requesting to join' : 'This church has requested to affiliate with';
            return '<article class="rounded-xl border border-slate-200 bg-white p-4">' +
                '<div class="flex flex-wrap items-start justify-between gap-3">' +
                    '<div class="min-w-0">' +
                        '<p class="text-[11px] font-extrabold uppercase tracking-[.14em] text-slate-500">' + (application.viewer_side === 'source' ? 'Source organisation' : 'Proposed network') + '</p>' +
                        '<h3 class="mt-1 text-base font-extrabold text-slate-950">' + escapeHTML(otherName || 'Organisation') + '</h3>' +
                        '<p class="mt-1 text-xs text-slate-500">' + escapeHTML(sideLabel) + ' · ' + escapeHTML(humanize(application.affiliation_type)) + '</p>' +
                    '</div>' +
                    '<span class="bm-aff-status ' + status.tone + '">' + escapeHTML(status.label) + '</span>' +
                '</div>' +
                '<div class="mt-3 grid gap-2 text-xs leading-5 text-slate-600 sm:grid-cols-2">' +
                    '<p><strong class="text-slate-800">Submitted:</strong> ' + escapeHTML(formatDate(application.submitted_at)) + '</p>' +
                    '<p><strong class="text-slate-800">Source Owner consent:</strong> ' + escapeHTML(formatDate(application.source_owner_consent_at)) + '</p>' +
                    '<p><strong class="text-slate-800">Network Owner consent:</strong> ' + escapeHTML(application.target_owner_consent_at ? formatDate(application.target_owner_consent_at) : 'Not yet recorded') + '</p>' +
                    '<p><strong class="text-slate-800">Access scope:</strong> Directory only</p>' +
                '</div>' +
                (application.reason ? '<p class="mt-3 rounded-lg bg-slate-50 px-3 py-2 text-xs leading-5 text-slate-700"><strong>Request reason:</strong> ' + escapeHTML(application.reason) + '</p>' : '') +
                (application.target_response_note ? '<p class="mt-2 rounded-lg bg-blue-50 px-3 py-2 text-xs leading-5 text-blue-900"><strong>Network Owner response:</strong> ' + escapeHTML(application.target_response_note) + '</p>' : '') +
                (application.review_feedback ? '<p class="mt-2 rounded-lg bg-amber-50 px-3 py-2 text-xs leading-5 text-amber-900"><strong>Super Admin feedback:</strong> ' + escapeHTML(application.review_feedback) + '</p>' : '') +
                (application.affiliation_status === 'active' ? '<p class="mt-3 rounded-lg border border-emerald-100 bg-emerald-50 px-3 py-2 text-xs leading-5 text-emerald-900">The directory affiliation is active. The source church and all of its members, operational roles, subscriptions, billing and financial history remain in the source organisation.</p>' : '') +
                (application.affiliation_status === 'ended' ? '<p class="mt-3 rounded-lg border border-slate-200 bg-slate-50 px-3 py-2 text-xs text-slate-600">This directory affiliation has ended. The original organisation and its records were not changed.</p>' : '') +
                applicationActions(application) +
            '</article>';
        }).join('');

        host.querySelectorAll('[data-aff-action]').forEach((button) => {
            button.addEventListener('click', () => {
                const application = applications.find((item) => item.application_id === button.dataset.affId);
                if (application) void handleApplicationAction(button.dataset.affAction, application);
            });
        });
    }

    async function loadApplications() {
        const host = $('aff-application-list');
        if (!state.selectedOrganizationId) {
            host.innerHTML = '<p class="text-sm text-slate-500">Choose an organisation to load its affiliation history.</p>';
            return;
        }
        host.innerHTML = '<p class="text-sm text-slate-500">Loading affiliation requests…</p>';
        try {
            const { data, error } = await state.client.rpc('list_my_organization_affiliation_applications', {
                p_organization_id: state.selectedOrganizationId
            });
            if (error) throw error;
            renderApplications(Array.isArray(data) ? data : []);
        } catch (error) {
            console.error('[organization-affiliations] application list failed:', error);
            host.innerHTML = '<p class="rounded-lg border border-amber-200 bg-amber-50 px-3 py-3 text-xs text-amber-800">Affiliation requests could not be loaded. Refresh the page or confirm your Owner access.</p>';
        }
    }

    async function handleApplicationAction(action, application) {
        if (action === 'accept' || action === 'decline') {
            let note;
            if (action === 'decline') {
                note = window.prompt('Enter the reason for declining this directory-only affiliation (10–1000 characters):');
                if (note === null) return;
            } else {
                note = window.prompt('Optional note for the source church (you may leave this blank):');
                if (note === null) return;
                note = note || '';
            }
            if (action === 'decline' && (note.trim().length < 10 || note.trim().length > 1000)) {
                showFeedback('The decline reason must contain 10 to 1000 characters.', 'error');
                return;
            }
            if (action === 'accept' && !window.confirm('Accept a directory-only affiliation? This does not transfer members, roles, church ownership, billing or financial history. Super Admin review is still required.')) return;
            try {
                const { error } = await state.client.rpc('respond_my_organization_affiliation_application', {
                    p_application_id: application.application_id,
                    p_decision: action === 'accept' ? 'approve' : 'reject',
                    p_response_note: note.trim() || null
                });
                if (error) throw error;
                showFeedback(action === 'accept'
                    ? 'Network Owner consent recorded. Super Admin review is now required.'
                    : 'The affiliation request was declined and the decision was audited.');
                await loadApplications();
            } catch (error) {
                console.error('[organization-affiliations] target response failed:', error);
                showFeedback(error?.message || 'The response could not be recorded.', 'error');
            }
            return;
        }

        if (action === 'withdraw') {
            const reason = window.prompt('Enter a withdrawal reason (10–1000 characters):');
            if (reason === null) return;
            if (reason.trim().length < 10 || reason.trim().length > 1000) {
                showFeedback('The withdrawal reason must contain 10 to 1000 characters.', 'error');
                return;
            }
            try {
                const { error } = await state.client.rpc('withdraw_my_organization_affiliation_application', {
                    p_application_id: application.application_id,
                    p_reason: reason.trim()
                });
                if (error) throw error;
                showFeedback('The affiliation request was withdrawn. No church or financial records were moved.');
                await loadApplications();
            } catch (error) {
                console.error('[organization-affiliations] withdrawal failed:', error);
                showFeedback(error?.message || 'The request could not be withdrawn.', 'error');
            }
            return;
        }

        if (action === 'resubmit') {
            state.editingApplicationId = application.application_id;
            state.selectedTarget = {
                target_organization_id: application.target_organization_id,
                target_organization_name: application.target_organization_name,
                primary_church_name: ''
            };
            $('aff-target-search').value = application.target_organization_name || '';
            $('aff-type').value = application.affiliation_type;
            $('aff-reason').value = application.reason || '';
            $('aff-directory-consent').checked = true;
            setSelectedTarget(state.selectedTarget);
            $('aff-submit').textContent = 'Resubmit after changes';
            $('aff-submit').disabled = false;
            $('aff-request-form').scrollIntoView({ behavior: 'smooth', block: 'center' });
            return;
        }

        if (action === 'end') {
            const reason = window.prompt('Enter the reason for ending this directory affiliation (10–1000 characters):');
            if (reason === null) return;
            if (reason.trim().length < 10 || reason.trim().length > 1000) {
                showFeedback('The reason must contain 10 to 1000 characters.', 'error');
                return;
            }
            if (!window.confirm('End this directory-only affiliation? The original church organisation, members and financial records will remain unchanged.')) return;
            try {
                const { error } = await state.client.rpc('end_my_organization_affiliation', {
                    p_affiliation_id: application.affiliation_id,
                    p_reason: reason.trim()
                });
                if (error) throw error;
                showFeedback('The affiliation has ended. Neither organisation’s underlying church, membership or financial records were moved.');
                await loadApplications();
            } catch (error) {
                console.error('[organization-affiliations] affiliation termination failed:', error);
                showFeedback(error?.message || 'The affiliation could not be ended.', 'error');
            }
        }
    }

    async function submitAffiliationRequest(event) {
        event.preventDefault();
        const target = state.selectedTarget;
        const reason = $('aff-reason').value.trim();
        const type = $('aff-type').value;
        if (!state.selectedOrganizationId || !target || reason.length < 10 || reason.length > 1500 || !$('aff-directory-consent').checked) {
            showFeedback('Choose a network, provide a reason between 10 and 1500 characters, and confirm directory-only consent.', 'error');
            return;
        }
        const button = $('aff-submit');
        button.disabled = true;
        button.textContent = state.editingApplicationId ? 'Resubmitting…' : 'Submitting…';

        try {
            if (state.editingApplicationId) {
                const { error } = await state.client.rpc('resubmit_my_organization_affiliation_application', {
                    p_application_id: state.editingApplicationId,
                    p_affiliation_type: type,
                    p_reason: reason,
                    p_directory_sharing_consent: true
                });
                if (error) throw error;
                showFeedback('The revised request has been resubmitted. The proposed network Owner must consent again before Super Admin review.');
            } else {
                const { data, error } = await state.client.rpc('create_my_organization_affiliation_application', {
                    p_source_organization_id: state.selectedOrganizationId,
                    p_target_organization_id: target.target_organization_id,
                    p_affiliation_type: type,
                    p_reason: reason,
                    p_directory_sharing_consent: true
                });
                if (error) throw error;
                const result = Array.isArray(data) ? data[0] : data;
                if (!result?.application_id) throw new Error('The server did not confirm the affiliation application.');
                showFeedback('Source Owner consent has been recorded. The proposed network Owner must accept before BelieversMeet Super Admin review.');
            }

            state.editingApplicationId = null;
            state.selectedTarget = null;
            $('aff-request-form').reset();
            $('aff-target-search').value = '';
            $('aff-target-results').classList.add('hidden');
            $('aff-target-selected').classList.add('hidden');
            button.textContent = 'Submit for network consent';
            await loadApplications();
        } catch (error) {
            console.error('[organization-affiliations] request submission failed:', error);
            showFeedback(error?.message || 'The affiliation request could not be submitted.', 'error');
        } finally {
            button.disabled = !state.selectedTarget;
            if (state.editingApplicationId) button.textContent = 'Resubmit after changes';
            else button.textContent = 'Submit for network consent';
        }
    }

    async function selectOrganization(organizationId) {
        state.selectedOrganizationId = organizationId;
        state.selectedTarget = null;
        state.editingApplicationId = null;
        $('aff-request-form').reset();
        $('aff-target-search').value = '';
        $('aff-target-results').classList.add('hidden');
        $('aff-target-selected').classList.add('hidden');
        $('aff-submit').disabled = true;
        $('aff-submit').textContent = 'Submit for network consent';
        await loadApplications();
    }

    async function initialize() {
        let attempts = 0;
        while (!(window.sbClient || window.supabaseClient) && attempts < 30) {
            await new Promise((resolve) => setTimeout(resolve, 100));
            attempts++;
        }
        state.client = window.sbClient || window.supabaseClient;
        if (!state.client?.auth) {
            showError('The secure connection could not be initialized. Refresh the page and sign in again.');
            return;
        }

        try {
            const { data: authData, error: authError } = await state.client.auth.getUser();
            if (authError || !authData?.user) {
                window.location.replace('login.html');
                return;
            }
            state.userId = authData.user.id;

            const { data, error } = await state.client.rpc('list_my_organization_affiliation_options');
            if (error) throw error;
            state.organizations = Array.isArray(data) ? data : [];
            if (!state.organizations.length) {
                showError('This workflow is reserved for active, unblocked Organisation Owners. Your account does not currently have an eligible Owner assignment.');
                return;
            }

            const select = $('aff-source-organization');
            select.innerHTML = state.organizations.map((organization) =>
                '<option value="' + escapeHTML(organization.organization_id) + '">' +
                escapeHTML(organization.organization_name) + '</option>'
            ).join('');
            select.addEventListener('change', () => void selectOrganization(select.value));
            $('aff-refresh').addEventListener('click', () => void loadApplications());
            $('aff-request-form').addEventListener('submit', submitAffiliationRequest);
            $('aff-target-search').addEventListener('input', () => {
                clearTimeout(state.searchTimer);
                state.searchTimer = setTimeout(() => void searchTargets(), 300);
            });

            $('aff-loading').classList.add('hidden');
            $('aff-workspace').classList.remove('hidden');
            select.value = state.organizations[0].organization_id;
            await selectOrganization(select.value);
        } catch (error) {
            console.error('[organization-affiliations] initialization failed:', error);
            showError('Network affiliations could not be loaded. This page requires the M2 affiliation review services and an active Organisation Owner assignment.');
        }
    }

    void initialize();
})();
