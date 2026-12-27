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
    const appointmentStatusLabels = {
        proposed: 'Awaiting your response',
        confirmed: 'Confirmed',
        declined: 'Declined',
        completed: 'Completed',
        cancelled: 'Cancelled',
        no_show: 'No show'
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

    function getDeviceTimeZone() {
        try {
            return Intl.DateTimeFormat().resolvedOptions().timeZone || 'Africa/Kampala';
        } catch (_) {
            return 'Africa/Kampala';
        }
    }

    function toDateTimeLocalValue(value) {
        const date = value instanceof Date ? value : new Date(value);
        if (Number.isNaN(date.getTime())) return '';
        const localDate = new Date(date.getTime() - date.getTimezoneOffset() * 60000);
        return localDate.toISOString().slice(0, 16);
    }

    function minimumAppointmentStartValue() {
        // The database requires a 10-minute lead time. Keep a one-minute
        // client-side buffer for the network round trip.
        return toDateTimeLocalValue(new Date(Date.now() + 11 * 60 * 1000));
    }

    function updateNoteCharacterCount(form) {
        const textarea = form?.querySelector('[data-care-note-text]');
        const counter = form?.querySelector('[data-care-note-count]');
        if (!textarea || !counter) return;
        const count = textarea.value.trim().length;
        counter.textContent = count.toLocaleString() + ' / 2,000 characters';
        counter.classList.toggle('bm-care-note-count--near-limit', count >= 1900);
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
        await loadMyAppointments();
    }

    function formatAppointmentTime(row) {
        if (!row?.starts_at) return 'Time unavailable';
        const parsed = new Date(row.starts_at);
        if (Number.isNaN(parsed.getTime())) return 'Time unavailable';
        const timeZone = String(row.timezone_name || 'Africa/Kampala');
        try {
            return new Intl.DateTimeFormat(undefined, {
                dateStyle: 'medium',
                timeStyle: 'short',
                timeZone
            }).format(parsed) + ' (' + timeZone + ')';
        } catch (_) {
            return parsed.toLocaleString();
        }
    }

    function renderAppointments(rows, role) {
        const host = $(role === 'pastor' ? 'pastor-pastoral-care-appointments' : 'my-pastoral-care-appointments');
        if (!host) return;
        if (!Array.isArray(rows) || rows.length === 0) {
            host.innerHTML = '<div class="rounded-xl border border-dashed border-slate-200 px-4 py-7 text-center text-sm text-slate-500">No appointments have been scheduled.</div>';
            return;
        }

        host.innerHTML = rows.map(row => {
            const requestKey = escapeHtml(row.request_id);
            const status = appointmentStatusLabels[row.appointment_status] || 'Status unavailable';
            let actions = '';
            if (role === 'member' && row.can_respond === true) {
                actions = '<button type="button" data-care-appointment-response="' + escapeHtml(row.appointment_id) + '" data-care-response="confirm" class="rounded-lg bg-blue-700 px-3 py-2 text-xs font-bold text-white hover:bg-blue-800">Confirm</button>' +
                    '<button type="button" data-care-appointment-response="' + escapeHtml(row.appointment_id) + '" data-care-response="decline" class="rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs font-bold text-slate-700 hover:border-rose-200 hover:text-rose-700">Decline</button>';
            } else if (role === 'pastor' && row.can_update_status === true) {
                actions = '<button type="button" data-care-appointment-status="' + escapeHtml(row.appointment_id) + '" data-care-new-status="cancelled" class="rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs font-bold text-slate-700 hover:border-slate-400">Cancel</button>';
                if (row.appointment_status === 'confirmed') {
                    actions += '<button type="button" data-care-appointment-status="' + escapeHtml(row.appointment_id) + '" data-care-new-status="completed" class="rounded-lg border border-emerald-200 bg-emerald-50 px-3 py-2 text-xs font-bold text-emerald-800 hover:bg-emerald-100">Complete</button>' +
                        '<button type="button" data-care-appointment-status="' + escapeHtml(row.appointment_id) + '" data-care-new-status="no_show" class="rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-xs font-bold text-amber-900 hover:bg-amber-100">Mark no-show</button>';
                }
            }
            return '<article class="bm-care-appointment-card">' +
                '<div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">' +
                '<div><p class="font-semibold text-slate-900">' + escapeHtml(role === 'member' ? 'With ' + (row.counterpart_name || 'appointed Pastor') : 'With ' + (row.counterpart_name || 'member')) + '</p>' +
                '<p class="mt-1 text-sm text-slate-600">' + escapeHtml(formatAppointmentTime(row)) + '</p>' +
                '<p class="mt-1 text-xs text-slate-500">' + escapeHtml(String(row.duration_minutes)) + ' minutes · ' + escapeHtml(row.category || 'Pastoral Care') + '</p></div>' +
                '<span class="inline-flex w-fit rounded-full bg-blue-50 px-3 py-1 text-xs font-bold text-blue-800">' + escapeHtml(status) + '</span></div>' +
                (actions ? '<div class="mt-4 flex flex-wrap gap-2">' + actions + '</div>' : '') +
                '</article>';
        }).join('');
    }

    async function loadMyAppointments() {
        const { data, error } = await state.client.rpc('get_my_pastoral_care_appointments');
        if (error) {
            if (isUnavailableRpc(error)) {
                notice('Appointments are not available in this environment yet. Your existing Pastoral Care access is unchanged.', 'info');
                return;
            }
            throw error;
        }
        renderAppointments(data || [], state.profile.role);
    }

    async function renderFollowUpNotes(requestId, host) {
        host.innerHTML = '<p class="text-xs text-slate-500">Loading restricted notes…</p>';
        const { data, error } = await state.client.rpc('get_my_pastoral_care_follow_up_notes', {
            p_request_id: requestId
        });
        if (error) {
            host.textContent = 'Notes could not be loaded for this assignment.';
            notice(error.message || 'Follow-up notes could not be loaded.', 'error');
            return;
        }
        if (!Array.isArray(data) || data.length === 0) {
            host.innerHTML = '<p class="text-xs text-slate-500">No follow-up notes have been recorded for this assignment.</p>';
            return;
        }
        host.innerHTML = data.map(note =>
            '<article class="rounded-lg border border-slate-200 bg-slate-50 p-3">' +
            '<div class="flex flex-wrap items-center justify-between gap-2"><span class="text-xs font-bold uppercase tracking-wide text-slate-600">' + escapeHtml(String(note.note_type).replace(/_/g, ' ')) + '</span>' +
            '<span class="text-xs text-slate-500">' + escapeHtml(formatDate(note.created_at)) + '</span></div>' +
            '<p class="mt-2 whitespace-pre-wrap text-sm leading-6 text-slate-700">' + escapeHtml(note.note_text) + '</p></article>'
        ).join('');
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
        await loadMyAppointments();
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
                '<div class="mt-4 flex flex-wrap gap-2">' + markContacted + close + '</div>' +
                '<div class="mt-4 grid gap-4 border-t border-slate-100 pt-4 lg:grid-cols-2">' +
                    '<form data-care-schedule-form="' + requestKey + '" class="bm-care-form">' +
                        '<h3 class="bm-care-form__title">Propose an appointment</h3>' +
                        '<div class="bm-care-field">' +
                            '<label for="care-start-' + requestKey + '" class="bm-care-field__label">Date and time</label>' +
                            '<input id="care-start-' + requestKey + '" type="datetime-local" name="appointment_start" data-care-start min="' + escapeHtml(minimumAppointmentStartValue()) + '" class="bm-care-control" aria-describedby="care-start-help-' + requestKey + '" required>' +
                            '<p id="care-start-help-' + requestKey + '" class="bm-care-help">Choose a time at least 10 minutes from now. Your device time zone (' + escapeHtml(getDeviceTimeZone()) + ') will be saved with the appointment.</p>' +
                        '</div>' +
                        '<div class="bm-care-field">' +
                            '<label for="care-duration-' + requestKey + '" class="bm-care-field__label">Appointment duration</label>' +
                            '<select id="care-duration-' + requestKey + '" name="duration_minutes" data-care-duration class="bm-care-control">' +
                                '<option value="15">15 minutes</option><option value="30" selected>30 minutes</option><option value="45">45 minutes</option><option value="60">60 minutes</option><option value="75">75 minutes</option><option value="90">90 minutes</option><option value="120">2 hours</option><option value="180">3 hours</option>' +
                            '</select>' +
                        '</div>' +
                        '<div class="bm-care-form__actions"><button type="submit" class="rounded-xl bg-blue-700 px-4 py-2.5 text-xs font-bold text-white hover:bg-blue-800">Send proposed time</button></div>' +
                    '</form>' +
                    '<form data-care-note-form="' + requestKey + '" class="bm-care-form">' +
                        '<h3 class="bm-care-form__title">Restricted follow-up note</h3>' +
                        '<div class="bm-care-field">' +
                            '<label for="care-note-type-' + requestKey + '" class="bm-care-field__label">Note type</label>' +
                            '<select id="care-note-type-' + requestKey + '" name="note_type" data-care-note-type class="bm-care-control">' +
                                '<option value="contact_attempt">Contact attempt</option><option value="visit_outcome">Visit outcome</option><option value="next_step">Next step</option>' +
                            '</select>' +
                        '</div>' +
                        '<div class="bm-care-field">' +
                            '<label for="care-note-text-' + requestKey + '" class="bm-care-field__label">Operational note</label>' +
                            '<textarea id="care-note-text-' + requestKey + '" name="note_text" data-care-note-text rows="4" maxlength="2000" minlength="10" class="bm-care-control" aria-describedby="care-note-help-' + requestKey + ' care-note-count-' + requestKey + '" placeholder="Record a brief operational outcome or next step." required></textarea>' +
                            '<p id="care-note-help-' + requestKey + '" class="bm-care-help bm-care-help--safety">Enter 10–2,000 characters. Do not include counselling narratives, diagnoses, medical information, child matters, safeguarding disclosures or emergency details.</p>' +
                            '<p id="care-note-count-' + requestKey + '" class="bm-care-note-count" data-care-note-count aria-live="polite">0 / 2,000 characters</p>' +
                        '</div>' +
                        '<div class="bm-care-form__actions"><button type="submit" class="rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-xs font-bold text-slate-700 hover:border-blue-300 hover:text-blue-800">Save private note</button></div>' +
                    '</form></div>' +
                '<div class="mt-3"><button type="button" data-care-load-notes="' + escapeHtml(row.request_id) + '" class="text-xs font-semibold text-blue-700 hover:text-blue-900">View restricted follow-up notes</button>' +
                    '<div data-care-notes-for="' + escapeHtml(row.request_id) + '" class="mt-2 hidden space-y-2"></div></div></article>';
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

    async function scheduleAppointment(form) {
        const requestId = form.dataset.careScheduleForm;
        const startInput = form.querySelector('[data-care-start]');
        const startValue = startInput?.value;
        const minimumStart = minimumAppointmentStartValue();
        const duration = Number(form.querySelector('[data-care-duration]')?.value || 30);
        if (startInput) startInput.min = minimumStart;
        if (!requestId || !startValue) {
            notice('Choose an appointment date and time first.', 'error');
            startInput?.focus();
            return;
        }
        if (startValue < minimumStart) {
            startInput.setCustomValidity('Choose a time at least 10 minutes from now.');
            startInput.reportValidity();
            startInput.setCustomValidity('');
            notice('Choose an appointment time at least 10 minutes from now.', 'error');
            return;
        }
        const start = new Date(startValue);
        if (Number.isNaN(start.getTime())) {
            notice('The appointment date and time is invalid.', 'error');
            return;
        }
        const button = form.querySelector('button[type="submit"]');
        if (button) button.disabled = true;
        try {
            const timeZone = getDeviceTimeZone();
            const { error } = await state.client.rpc('schedule_my_pastoral_care_appointment', {
                p_request_id: requestId,
                p_starts_at: start.toISOString(),
                p_duration_minutes: duration,
                p_timezone_name: timeZone
            });
            if (error) throw error;
            form.reset();
            notice('The proposed appointment was sent to the member. They must confirm or decline it.', 'success');
            await Promise.all([loadPastorQueue(), loadMyAppointments()]);
        } catch (error) {
            notice(error?.message || 'The appointment could not be scheduled.', 'error');
        } finally {
            if (button) button.disabled = false;
        }
    }

    async function saveFollowUpNote(form) {
        const requestId = form.dataset.careNoteForm;
        const noteType = form.querySelector('[data-care-note-type]')?.value;
        const noteText = form.querySelector('[data-care-note-text]')?.value?.trim();
        if (!requestId || !noteType || !noteText || noteText.length < 10 || noteText.length > 2000) {
            notice('Choose a note type and enter between 10 and 2,000 characters.', 'error');
            form.querySelector('[data-care-note-text]')?.focus();
            return;
        }
        const button = form.querySelector('button[type="submit"]');
        if (button) button.disabled = true;
        try {
            const { error } = await state.client.rpc('add_my_pastoral_care_follow_up_note', {
                p_request_id: requestId,
                p_note_type: noteType,
                p_note_text: noteText,
                p_appointment_id: null
            });
            if (error) throw error;
            form.reset();
            updateNoteCharacterCount(form);
            notice('The private follow-up note was saved to this assigned request.', 'success');
            const host = $('pastor-pastoral-care-queue').querySelector('[data-care-notes-for="' + CSS.escape(requestId) + '"]');
            if (host) {
                host.classList.remove('hidden');
                await renderFollowUpNotes(requestId, host);
            }
        } catch (error) {
            notice(error?.message || 'The follow-up note could not be saved.', 'error');
        } finally {
            if (button) button.disabled = false;
        }
    }

    async function respondToAppointment(appointmentId, response) {
        if (!appointmentId || !['confirm', 'decline'].includes(response)) return;
        const question = response === 'confirm'
            ? 'Confirm this proposed Pastoral Care appointment?'
            : 'Decline this proposed Pastoral Care appointment?';
        if (!window.confirm(question)) return;
        try {
            const { error } = await state.client.rpc('respond_to_my_pastoral_care_appointment', {
                p_appointment_id: appointmentId,
                p_response: response
            });
            if (error) throw error;
            notice(response === 'confirm' ? 'The appointment has been confirmed.' : 'The proposed appointment was declined.', 'success');
            await loadMyAppointments();
        } catch (error) {
            notice(error?.message || 'Your appointment response could not be saved.', 'error');
        }
    }

    async function updateAppointmentStatus(appointmentId, newStatus) {
        if (!appointmentId || !['completed', 'cancelled', 'no_show'].includes(newStatus)) return;
        const labels = { completed: 'complete', cancelled: 'cancel', no_show: 'mark as no-show' };
        if (!window.confirm('Are you sure you want to ' + labels[newStatus] + ' this appointment?')) return;
        try {
            const { error } = await state.client.rpc('update_my_pastoral_care_appointment_status', {
                p_appointment_id: appointmentId,
                p_new_status: newStatus
            });
            if (error) throw error;
            notice('The appointment status was updated.', 'success');
            await loadMyAppointments();
        } catch (error) {
            notice(error?.message || 'The appointment status could not be updated.', 'error');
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
            const statusButton = event.target.closest('[data-care-assignment]');
            if (statusButton) updateAssignment(statusButton.dataset.careAssignment, statusButton.dataset.careStatus);
            const notesButton = event.target.closest('[data-care-load-notes]');
            if (notesButton) {
                const host = $('pastor-pastoral-care-queue').querySelector('[data-care-notes-for="' + CSS.escape(notesButton.dataset.careLoadNotes) + '"]');
                if (host) {
                    host.classList.toggle('hidden');
                    if (!host.classList.contains('hidden')) renderFollowUpNotes(notesButton.dataset.careLoadNotes, host);
                }
            }
        });
        $('pastor-pastoral-care-queue').addEventListener('input', event => {
            const textarea = event.target.closest('[data-care-note-text]');
            if (textarea) updateNoteCharacterCount(textarea.closest('[data-care-note-form]'));
        });
        $('pastor-pastoral-care-queue').addEventListener('focusin', event => {
            const startInput = event.target.closest('[data-care-start]');
            if (startInput) startInput.min = minimumAppointmentStartValue();
        });
        $('pastor-pastoral-care-queue').addEventListener('submit', event => {
            const scheduleForm = event.target.closest('[data-care-schedule-form]');
            if (scheduleForm) {
                event.preventDefault();
                scheduleAppointment(scheduleForm);
            }
            const noteForm = event.target.closest('[data-care-note-form]');
            if (noteForm) {
                event.preventDefault();
                saveFollowUpNote(noteForm);
            }
        });
        $('my-pastoral-care-appointments').addEventListener('click', event => {
            const button = event.target.closest('[data-care-appointment-response]');
            if (button) respondToAppointment(button.dataset.careAppointmentResponse, button.dataset.careResponse);
        });
        $('pastor-pastoral-care-appointments').addEventListener('click', event => {
            const button = event.target.closest('[data-care-appointment-status]');
            if (button) updateAppointmentStatus(button.dataset.careAppointmentStatus, button.dataset.careNewStatus);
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
