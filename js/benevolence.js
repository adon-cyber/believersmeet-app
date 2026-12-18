(() => {
    'use strict';

    const state = { client: null, access: null, currentAssessorCase: null, assessorAssignments: [], assessorRoster: [] };
    const byId = id => document.getElementById(id);

    function element(tag, className = '', text = '') {
        const node = document.createElement(tag);
        if (className) node.className = className;
        if (text !== undefined && text !== null) node.textContent = String(text);
        return node;
    }

    function show(node, visible = true) { if (node) node.hidden = !visible; }

    function setStatus(id, message, kind = 'neutral') {
        const target = byId(id);
        if (!target) return;
        target.replaceChildren();
        target.textContent = message || '';
        target.className = kind === 'error' ? 'mt-2 text-sm text-rose-700'
            : kind === 'success' ? 'mt-2 text-sm text-emerald-700' : 'mt-2 text-sm text-slate-500';
    }

    function setWorkspaceStatus(message, kind = 'neutral') {
        const target = byId('benevolence-status');
        if (!target) return;
        target.textContent = message;
        target.className = kind === 'error'
            ? 'mb-6 rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800'
            : kind === 'success'
                ? 'mb-6 rounded-xl border border-emerald-200 bg-emerald-50 p-4 text-sm text-emerald-800'
                : 'mb-6 rounded-xl border border-slate-200 bg-white p-4 text-sm text-slate-700';
    }

    function errorMessage(error, fallback) {
        const code = String(error?.code || '');
        const status = Number(error?.status || 0);
        if (code === '42883' || code === 'PGRST202' || status === 404) {
            return 'The Benevolence server workflow is not included in this release yet. No private information was loaded.';
        }
        if (code === '42501') {
            return 'Your current church access does not permit this action. Ask your Church Admin to review your access.';
        }
        return fallback;
    }

    async function rpc(name, args = {}) {
        if (!state.client) throw new Error('Secure connection is not ready.');
        const { data, error } = await state.client.rpc(name, args);
        if (error) throw error;
        return data;
    }

    function firstRow(data) { return Array.isArray(data) ? (data[0] || null) : (data || null); }

    function formatDate(value) {
        if (!value) return 'Not available';
        const date = new Date(value);
        return Number.isNaN(date.getTime()) ? 'Not available' : date.toLocaleString(undefined, {
            year: 'numeric', month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit'
        });
    }

    function categoryLabel(code) {
        const labels = {
            food_household: 'Food and basic household needs',
            emergency_practical: 'Emergency practical support',
            education_costs: 'Education-related costs',
            medical_costs: 'Medical-cost assistance',
            transport: 'Transport assistance',
            bereavement_funeral: 'Bereavement and funeral practical costs'
        };
        return labels[code] || 'Practical assistance request';
    }

    function statusLabel(code) {
        const labels = {
            submitted: 'Submitted', triage: 'Awaiting routing', assessment: 'Under assessment',
            more_information: 'Your response is requested', awaiting_decision: 'Awaiting independent review',
            closed: 'Closed', withdrawn: 'Withdrawn'
        };
        return labels[code] || 'In progress';
    }

    function makeButton(text, className = 'bm-secondary', type = 'button') {
        const button = element('button', className, text);
        button.type = type;
        return button;
    }

    function makeSelect(options, className = 'bm-field') {
        const select = element('select', className);
        options.forEach(item => {
            const option = element('option', '', item.label);
            option.value = item.value;
            select.append(option);
        });
        return select;
    }

    function renderNotice() {
        byId('notice-version').textContent = 'Notice version: ' + state.access.notice_version;
        byId('notice-text').textContent = state.access.notice_text_snapshot || '';
    }

    function showUnavailable(message) {
        show(byId('benevolence-workspace'), false);
        show(byId('benevolence-unavailable'), true);
        byId('benevolence-unavailable-message').textContent = message;
        setWorkspaceStatus(message, 'error');
    }

    async function loadMyRequests() {
        const list = byId('my-requests-list');
        list.replaceChildren();
        const rows = await rpc('benevolence_get_my_requests');
        if (!Array.isArray(rows) || rows.length === 0) {
            list.append(element('p', 'text-sm text-slate-500', 'You have not submitted a Benevolence request.'));
            return;
        }

        rows.forEach(item => {
            const card = element('article', 'bm-case space-y-3');
            const heading = element('div', 'flex flex-wrap items-start justify-between gap-2');
            heading.append(
                element('h3', 'text-sm font-semibold text-slate-900', categoryLabel(item.category_code)),
                element('span', 'rounded-full bg-blue-50 px-3 py-1 text-xs font-semibold text-blue-800', statusLabel(item.case_status))
            );
            card.append(heading);
            card.append(element('p', 'text-xs text-slate-500', 'Submitted ' + formatDate(item.submitted_at)));

            if (item.open_information_request_id && item.open_information_request_code) {
                const promptLabels = {
                    clarify_assistance_need: 'Please clarify the practical assistance needed.',
                    confirm_request_category: 'Please confirm the assistance category.',
                    confirm_timing: 'Please confirm the timing of your request.',
                    confirm_contact_preference: 'Please confirm a suitable contact preference.',
                    clarify_existing_support: 'Please clarify whether other support is available.'
                };
                card.append(element(
                    'p', 'rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-900',
                    promptLabels[item.open_information_request_code] || 'Your church has requested a little more information.'
                ));
                const form = element('form', 'space-y-2');
                const reply = element('textarea', 'bm-field');
                reply.rows = 3;
                reply.maxLength = 1200;
                reply.required = true;
                reply.placeholder = 'Write a brief response to this request.';
                const help = element('p', 'text-xs text-slate-500', 'Do not include medical records, children’s details, passwords, PINs, OTPs or financial credentials.');
                const submit = makeButton('Send response', 'bm-primary', 'submit');
                form.append(reply, help, submit);
                form.addEventListener('submit', async event => {
                    event.preventDefault();
                    if (!reply.value.trim()) return;
                    submit.disabled = true;
                    try {
                        await rpc('benevolence_member_respond_information', {
                            p_information_request_id: item.open_information_request_id,
                            p_response_summary: reply.value.trim()
                        });
                        setWorkspaceStatus('Your response was sent to the currently assigned assessor.', 'success');
                        await loadMyRequests();
                        if (state.access.can_assess) await loadAssessorAssignments();
                    } catch (error) {
                        setWorkspaceStatus(errorMessage(error, 'We could not send your response. Please try again.'), 'error');
                        submit.disabled = false;
                    }
                });
                card.append(form);
            }
            list.append(card);
        });
    }

    async function loadAppointments() {
        const [members, appointments] = await Promise.all([
            rpc('benevolence_admin_list_eligible_members'),
            rpc('benevolence_admin_list_appointments')
        ]);
        const memberSelect = byId('appointment-member');
        memberSelect.replaceChildren();
        memberSelect.append(element('option', '', 'Choose a church member'));
        (Array.isArray(members) ? members : []).forEach(member => {
            const option = element('option', '', member.display_name || 'Church member');
            option.value = member.profile_id;
            memberSelect.append(option);
        });

        const list = byId('appointments-list');
        list.replaceChildren();
        if (!Array.isArray(appointments) || appointments.length === 0) {
            list.append(element('p', 'text-sm text-slate-500', 'No Benevolence appointments have been recorded.'));
            return;
        }

        appointments.forEach(appointment => {
            const row = element('div', 'flex flex-wrap items-center justify-between gap-3 rounded-lg border border-slate-200 p-3');
            const detail = element('div', 'min-w-0');
            const capability = appointment.capability_code === 'coordinator' ? 'Coordinator' : 'Assessor';
            detail.append(
                element('p', 'text-sm font-semibold text-slate-800', appointment.display_name || 'Former member'),
                element('p', 'text-xs text-slate-500', capability + ' · ' + appointment.appointment_status + ' · ' + formatDate(appointment.granted_at))
            );
            row.append(detail);
            if (appointment.appointment_status === 'active') {
                const revoke = makeButton('Revoke', 'bm-secondary');
                revoke.addEventListener('click', async () => {
                    if (!window.confirm('Revoke this Benevolence appointment?')) return;
                    revoke.disabled = true;
                    try {
                        await rpc('benevolence_admin_revoke_appointment', {
                            p_appointment_id: appointment.appointment_id,
                            p_reason_code: 'appointment_ended'
                        });
                        setStatus('appointment-form-status', 'The appointment was revoked.', 'success');
                        await loadAppointments();
                    } catch (error) {
                        setStatus('appointment-form-status', errorMessage(error, 'The appointment could not be revoked.'), 'error');
                        revoke.disabled = false;
                    }
                });
                row.append(revoke);
            }
            list.append(row);
        });
    }

    async function loadCoordinatorQueue() {
        const queue = byId('coordinator-queue');
        queue.replaceChildren();
        const [cases, assessors] = await Promise.all([
            rpc('benevolence_coordinator_list_queue', { p_limit: 100 }),
            rpc('benevolence_coordinator_list_assessors')
        ]);
        state.assessorRoster = Array.isArray(assessors) ? assessors : [];
        if (!Array.isArray(cases) || cases.length === 0) {
            queue.append(element('p', 'text-sm text-slate-500', 'There are no cases waiting for routing.'));
            return;
        }

        cases.forEach(item => {
            const card = element('article', 'bm-case space-y-3');
            const heading = element('div', 'flex flex-wrap items-start justify-between gap-2');
            heading.append(
                element('h3', 'text-sm font-semibold text-slate-900', categoryLabel(item.category_code)),
                element('span', 'rounded-full bg-slate-100 px-3 py-1 text-xs font-semibold text-slate-700', statusLabel(item.case_status))
            );
            card.append(heading);
            card.append(element(
                'p', 'text-xs text-slate-500',
                'Submitted ' + formatDate(item.submitted_at) + ' · ' +
                (item.has_active_assessor ? 'Assessor assigned' : 'Not yet assigned') +
                ' · Reference ' + String(item.case_id).slice(0, 8)
            ));

            if (state.assessorRoster.length === 0) {
                card.append(element('p', 'text-sm text-amber-800', 'No active Assessor appointments are available. Ask your Church Admin to appoint an assessor.'));
            } else {
                const form = element('form', 'grid gap-2 sm:grid-cols-[1fr_auto]');
                const select = makeSelect(state.assessorRoster.map(person => ({
                    value: person.profile_id, label: person.display_name || 'Appointed Assessor'
                })));
                const assign = makeButton(item.has_active_assessor ? 'Reassign case' : 'Assign case', 'bm-primary', 'submit');
                form.append(select, assign);
                form.addEventListener('submit', async event => {
                    event.preventDefault();
                    assign.disabled = true;
                    try {
                        await rpc('benevolence_coordinator_assign_assessor', {
                            p_case_id: item.case_id,
                            p_assessor_profile_id: select.value,
                            p_reason_code: item.has_active_assessor ? 'workload_rebalance' : 'initial_assignment'
                        });
                        setWorkspaceStatus('The case assignment was updated. Previous assessor access is revoked.', 'success');
                        await loadCoordinatorQueue();
                    } catch (error) {
                        setWorkspaceStatus(errorMessage(error, 'The case could not be assigned.'), 'error');
                        assign.disabled = false;
                    }
                });
                card.append(form);
            }
            queue.append(card);
        });
    }

    function clearAssessorCase() {
        state.currentAssessorCase = null;
        show(byId('assessor-case-workspace'), false);
        byId('assessor-case-heading').replaceChildren();
        byId('assessor-case-summary').textContent = '';
        byId('assessor-responses').replaceChildren();
    }

    async function loadAssessorAssignments() {
        const list = byId('assessor-assignments');
        list.replaceChildren();
        let rows;
        try {
            rows = await rpc('benevolence_assessor_list_my_assignments');
        } catch (error) {
            clearAssessorCase();
            throw error;
        }
        state.assessorAssignments = Array.isArray(rows) ? rows : [];
        if (state.currentAssessorCase &&
            !state.assessorAssignments.some(item => item.case_id === state.currentAssessorCase.case_id)) {
            clearAssessorCase();
        }
        if (state.assessorAssignments.length === 0) {
            list.append(element('p', 'text-sm text-slate-500', 'You have no active assigned cases.'));
            clearAssessorCase();
            return;
        }

        state.assessorAssignments.forEach(item => {
            const card = element('article', 'bm-case flex flex-wrap items-center justify-between gap-3');
            const detail = element('div', 'min-w-0');
            detail.append(
                element('p', 'text-sm font-semibold text-slate-900', categoryLabel(item.category_code)),
                element('p', 'text-xs text-slate-500',
                    statusLabel(item.case_status) + ' · ' + formatDate(item.submitted_at) +
                    ' · Reference ' + String(item.case_id).slice(0, 8))
            );
            if (item.has_open_information_request) detail.append(element('p', 'mt-1 text-xs text-amber-800', 'Waiting for the member response.'));
            if (item.assessment_submitted) detail.append(element('p', 'mt-1 text-xs text-emerald-700', 'Assessment submitted.'));
            const open = makeButton('Open assigned case', 'bm-secondary');
            open.addEventListener('click', () => loadAssessorCase(item.case_id).catch(error =>
                setWorkspaceStatus(errorMessage(error, 'The assigned case could not be opened.'), 'error')
            ));
            card.append(detail, open);
            list.append(card);
        });
    }

    async function loadAssessorCase(caseId) {
        const detail = firstRow(await rpc('benevolence_assessor_get_assigned_case', { p_case_id: caseId }));
        if (!detail) throw new Error('The assigned case is no longer available to you.');
        state.currentAssessorCase = detail;
        const meta = state.assessorAssignments.find(item => item.case_id === caseId) || {};
        const heading = byId('assessor-case-heading');
        heading.replaceChildren(
            element('h3', 'text-lg font-bold text-slate-900', categoryLabel(detail.category_code)),
            element('p', 'mt-1 text-xs text-slate-500', 'Reference ' + String(caseId).slice(0, 8) + ' · ' + statusLabel(detail.case_status))
        );
        byId('assessor-case-summary').textContent = detail.request_summary || 'The member did not provide an explanation.';

        const responses = await rpc('benevolence_assessor_list_information_responses', { p_case_id: caseId });
        const responseList = byId('assessor-responses');
        responseList.replaceChildren();
        if (!Array.isArray(responses) || responses.length === 0) {
            responseList.append(element('p', 'text-sm text-slate-500', 'No member follow-up responses are recorded.'));
        } else {
            responses.forEach(response => {
                const card = element('div', 'rounded-lg border border-slate-200 bg-white p-3');
                card.append(
                    element('p', 'text-xs font-semibold uppercase tracking-wide text-slate-500', String(response.request_code || '').replaceAll('_', ' ')),
                    element('p', 'mt-1 whitespace-pre-line text-sm text-slate-800', response.response_summary),
                    element('p', 'mt-2 text-xs text-slate-500', 'Responded ' + formatDate(response.responded_at))
                );
                responseList.append(card);
            });
        }

        const openRequest = Boolean(meta.has_open_information_request);
        const assessmentSubmitted = Boolean(meta.assessment_submitted);
        show(byId('information-request-form'), !openRequest && !assessmentSubmitted);
        show(byId('assessment-form'), !openRequest && !assessmentSubmitted);
        show(byId('assessor-case-workspace'), true);
        byId('assessor-action-status').textContent = '';
    }

    function bindForms() {
        byId('request-form').addEventListener('submit', async event => {
            event.preventDefault();
            const category = byId('request-category').value;
            const summary = byId('request-summary').value.trim();
            const consent = byId('request-consent').checked;
            const submit = byId('submit-request');
            if (!category || !consent || !state.access?.notice_version) return;
            submit.disabled = true;
            setStatus('request-form-status', 'Submitting your private request…');
            try {
                await rpc('benevolence_submit_request', {
                    p_category_code: category,
                    p_request_summary: summary || null,
                    p_notice_version: state.access.notice_version,
                    p_consent_accepted: true
                });
                byId('request-form').reset();
                setStatus('request-form-status', 'Your request was submitted.', 'success');
                setWorkspaceStatus('Your private request was submitted to your church.', 'success');
                await loadMyRequests();
            } catch (error) {
                setStatus('request-form-status', errorMessage(error, 'Your request could not be submitted. Please try again.'), 'error');
                submit.disabled = false;
                return;
            }
            submit.disabled = false;
        });

        byId('appointment-form').addEventListener('submit', async event => {
            event.preventDefault();
            const profileId = byId('appointment-member').value;
            const capability = byId('appointment-capability').value;
            const submit = byId('grant-appointment');
            if (!profileId || !['coordinator', 'assessor'].includes(capability)) return;
            submit.disabled = true;
            try {
                await rpc('benevolence_admin_grant_appointment', {
                    p_profile_id: profileId,
                    p_capability_code: capability,
                    p_reason_code: 'initial_appointment'
                });
                setStatus('appointment-form-status', 'The appointment was recorded.', 'success');
                await loadAppointments();
            } catch (error) {
                setStatus('appointment-form-status', errorMessage(error, 'The appointment could not be recorded.'), 'error');
            }
            submit.disabled = false;
        });

        byId('information-request-form').addEventListener('submit', async event => {
            event.preventDefault();
            const current = state.currentAssessorCase;
            if (!current) return;
            const submit = byId('send-information-request');
            submit.disabled = true;
            try {
                await rpc('benevolence_assessor_request_information', {
                    p_case_id: current.case_id,
                    p_request_code: byId('information-request-code').value
                });
                setStatus('assessor-action-status', 'The member has been asked for the selected information.', 'success');
                await loadAssessorAssignments();
                await loadMyRequests();
                await loadAssessorCase(current.case_id);
            } catch (error) {
                setStatus('assessor-action-status', errorMessage(error, 'The follow-up request could not be sent.'), 'error');
            }
            submit.disabled = false;
        });

        byId('assessment-form').addEventListener('submit', async event => {
            event.preventDefault();
            const current = state.currentAssessorCase;
            if (!current) return;
            const submit = byId('submit-assessment');
            submit.disabled = true;
            try {
                await rpc('benevolence_assessor_submit_assessment', {
                    p_case_id: current.case_id,
                    p_identity_check_code: byId('identity-check').value,
                    p_need_check_code: byId('need-check').value,
                    p_urgency_code: byId('urgency-code').value,
                    p_assessment_outcome_code: byId('assessment-outcome').value,
                    p_existing_support_code: byId('existing-support').value
                });
                setStatus('assessor-action-status', 'Your non-binding assessment was submitted for later independent review.', 'success');
                await loadAssessorAssignments();
                await loadAssessorCase(current.case_id);
            } catch (error) {
                setStatus('assessor-action-status', errorMessage(error, 'The assessment could not be submitted.'), 'error');
            }
            submit.disabled = false;
        });

        byId('refresh-my-requests').addEventListener('click', () => loadMyRequests().catch(error =>
            setWorkspaceStatus(errorMessage(error, 'Your request status could not be refreshed.'), 'error')
        ));
        byId('refresh-coordinator').addEventListener('click', () => loadCoordinatorQueue().catch(error =>
            setWorkspaceStatus(errorMessage(error, 'The Coordinator queue could not be refreshed.'), 'error')
        ));
        byId('refresh-assessor').addEventListener('click', () => loadAssessorAssignments().catch(error =>
            setWorkspaceStatus(errorMessage(error, 'Your assignments could not be refreshed.'), 'error')
        ));
    }

    async function refreshAccessOnFocus() {
        try {
            const latest = firstRow(await rpc('benevolence_get_my_access'));
            if (!latest || latest.member_eligible !== true) {
                clearAssessorCase();
                showUnavailable('Your current church access no longer permits this Benevolence workspace.');
                return;
            }

            state.access = latest;
            show(byId('member-section'), true);
            show(byId('my-requests-section'), true);
            show(byId('admin-appointments-section'), latest.can_manage_appointments === true);
            show(byId('coordinator-section'), latest.can_coordinate === true);
            show(byId('assessor-section'), latest.can_assess === true);

            if (latest.intake_enabled === true && latest.notice_version && latest.notice_text_snapshot) {
                renderNotice();
                show(byId('request-form'), true);
                show(byId('intake-paused'), false);
            } else {
                show(byId('request-form'), false);
                show(byId('intake-paused'), true);
            }

            if (latest.can_assess === true) await loadAssessorAssignments();
            else clearAssessorCase();

            const tasks = [loadMyRequests()];
            if (latest.can_manage_appointments === true) tasks.push(loadAppointments());
            if (latest.can_coordinate === true) tasks.push(loadCoordinatorQueue());
            const results = await Promise.allSettled(tasks);
            if (results.some(result => result.status === 'rejected')) {
                setWorkspaceStatus('Some panels could not be refreshed. The server continues to enforce current access.', 'error');
            }
        } catch (error) {
            clearAssessorCase();
            setWorkspaceStatus(errorMessage(error, 'Your Benevolence access could not be refreshed.'), 'error');
        }
    }

    async function initialize() {
        let attempts = 0;
        while (!window.sbClient && attempts < 20) {
            await new Promise(resolve => setTimeout(resolve, 150));
            attempts++;
        }
        state.client = window.sbClient || window.supabaseClient || null;
        if (!state.client) {
            showUnavailable('Secure connection setup is unavailable. No Benevolence request can be viewed or submitted.');
            return;
        }

        const { data, error } = await state.client.auth.getUser();
        if (error || !data?.user) {
            window.location.replace('login.html');
            return;
        }

        let access;
        try {
            access = firstRow(await rpc('benevolence_get_my_access'));
        } catch (error) {
            showUnavailable(errorMessage(error, 'The Benevolence server workflow is not available in this release. No private information was loaded.'));
            return;
        }
        if (!access) {
            showUnavailable('Your church access could not be verified. Please contact your Church Admin.');
            return;
        }
        state.access = access;
        if (access.member_eligible !== true) {
            showUnavailable('Only active, unblocked members of an approved church can use this private Benevolence workspace.');
            return;
        }

        show(byId('benevolence-workspace'), true);
        show(byId('member-section'), true);
        show(byId('my-requests-section'), true);
        show(byId('admin-appointments-section'), access.can_manage_appointments === true);
        show(byId('coordinator-section'), access.can_coordinate === true);
        show(byId('assessor-section'), access.can_assess === true);

        if (access.intake_enabled === true && access.notice_version && access.notice_text_snapshot) {
            renderNotice();
            show(byId('request-form'), true);
            show(byId('intake-paused'), false);
        } else {
            show(byId('request-form'), false);
            show(byId('intake-paused'), true);
        }

        bindForms();
        const tasks = [loadMyRequests()];
        if (access.can_manage_appointments === true) tasks.push(loadAppointments());
        if (access.can_coordinate === true) tasks.push(loadCoordinatorQueue());
        if (access.can_assess === true) tasks.push(loadAssessorAssignments());
        const results = await Promise.allSettled(tasks);
        if (results.some(result => result.status === 'rejected')) {
            setWorkspaceStatus('Some Benevolence panels could not be loaded. Your access remains controlled by the server; refresh to try again.', 'error');
        } else {
            setWorkspaceStatus('Your Benevolence access was verified by the server. Only the sections permitted by your current church appointments are displayed.', 'success');
        }
    }

    document.addEventListener('visibilitychange', () => {
        if (document.visibilityState === 'visible' && state.client && state.access) {
            void refreshAccessOnFocus();
        }
    });

    void initialize();
})();
