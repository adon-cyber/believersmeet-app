/* Leadership Inbox: open work, archived approvals and immutable activity history. */
(function () {
    'use strict';

    const labels = {
        new_believer: 'New Believer Connection',
        prayer_guidance: 'Prayer & Spiritual Guidance',
        prayer_request: 'Prayer Request',
        counseling: 'Counseling Appointment'
    };
    const pageSize = 50;
    const state = {
        client: null, filter: 'open', offset: 0, loading: false,
        counts: { total_count: 0, open_count: 0, archived_count: 0 },
        followups: new Map()
    };
    const $ = id => document.getElementById(id);
    const escapeHtml = value => String(value ?? '').replace(/[&<>"']/g, ch => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    })[ch]);

    function notice(message, kind) {
        const element = $('inbox-notice');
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

    async function waitForClient() {
        for (let i = 0; i < 40; i += 1) {
            const client = window.sbClient || window.supabaseClient;
            if (client) return client;
            await new Promise(resolve => setTimeout(resolve, 100));
        }
        throw new Error('BelieversMeet could not connect to the database.');
    }

    function dateLabel(value) {
        if (!value) return 'Date unavailable';
        const date = new Date(value);
        return Number.isNaN(date.getTime()) ? 'Date unavailable' : date.toLocaleString();
    }

    function dateTimeLocalValue(value) {
        if (!value) return '';
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return '';
        const local = new Date(date.getTime() - date.getTimezoneOffset() * 60000);
        return local.toISOString().slice(0, 16);
    }

    function archived(row) {
        return row.is_archived === true || row.assignment_status === 'closed';
    }

    function actionLabel(event) {
        const labelsByAction = {
            assigned: 'Assigned to leadership',
            marked_contacted: 'Marked contacted',
            assignment_archived: 'Assignment archived',
            assignment_removed: 'Assignment removed',
            approved: 'Request approved',
            declined: 'Request declined',
            request_status_changed: 'Request status changed',
            legacy_state_imported: 'Existing record imported into archive'
        };
        return labelsByAction[event.action_type] || 'Request activity';
    }

    function renderHistory(row) {
        const history = Array.isArray(row.action_history) ? row.action_history : [];
        const events = history.map(event => {
            const actor = event.actor_role
                ? escapeHtml(String(event.actor_role).replace(/_/g, ' '))
                : 'System / earlier record';
            const requestTransition = event.previous_request_status || event.new_request_status
                ? '<p class="mt-1 text-[11px] text-slate-500">Request status: ' +
                    escapeHtml(event.previous_request_status || '—') + ' → ' +
                    escapeHtml(event.new_request_status || '—') + '</p>' : '';
            const assignmentTransition = event.previous_assignment_status || event.new_assignment_status
                ? '<p class="mt-1 text-[11px] text-slate-500">Assignment: ' +
                    escapeHtml(event.previous_assignment_status || '—') + ' → ' +
                    escapeHtml(event.new_assignment_status || '—') + '</p>' : '';
            const legacyNote = event.action_type === 'legacy_state_imported'
                ? '<p class="mt-1 text-[11px] leading-5 text-amber-700">This record existed before detailed archiving was enabled. Its earlier decision timestamp was not retained, so the import time is shown instead.</p>'
                : '';
            return '<li class="relative border-l border-slate-200 pb-4 pl-4 last:border-l-transparent last:pb-0">' +
                '<span class="absolute -left-[5px] top-1 h-2.5 w-2.5 rounded-full bg-blue-500 ring-4 ring-white"></span>' +
                '<div class="flex flex-wrap items-start justify-between gap-2">' +
                '<p class="text-xs font-semibold text-slate-800">' + escapeHtml(actionLabel(event)) + '</p>' +
                '<time class="text-[11px] text-slate-500">' + escapeHtml(dateLabel(event.occurred_at)) + '</time></div>' +
                '<p class="mt-1 text-[11px] text-slate-500">Recorded by ' + actor + '</p>' +
                requestTransition + assignmentTransition + legacyNote + '</li>';
        }).join('');
        return '<details class="mt-4 rounded-xl border border-slate-200 bg-slate-50 px-4 py-3">' +
            '<summary class="cursor-pointer text-xs font-bold text-slate-700">Approval &amp; activity history ' +
            '<span class="ml-1 rounded-full bg-white px-2 py-0.5 text-slate-600">' + history.length + '</span></summary>' +
            '<ol class="mt-4 space-y-0">' + (events || '<li class="text-xs text-slate-500">No activity entries are available for this earlier record.</li>') +
            '</ol></details>';
    }

    function updateFilterControls() {
        document.querySelectorAll('[data-inbox-filter]').forEach(button => {
            const selected = button.dataset.inboxFilter === state.filter;
            button.setAttribute('aria-selected', selected ? 'true' : 'false');
            button.className = selected
                ? 'rounded-xl border border-blue-700 bg-blue-700 px-4 py-2 text-xs font-bold text-white shadow-sm'
                : 'rounded-xl border border-slate-200 bg-white px-4 py-2 text-xs font-bold text-slate-700 hover:border-blue-200';
        });
        $('inbox-open-count').textContent = String(state.counts.open_count || 0);
        $('inbox-archived-count').textContent = String(state.counts.archived_count || 0);
        $('inbox-total-count').textContent = String(state.counts.total_count || 0);
    }

    function renderPagination(total) {
        const host = $('inbox-pagination');
        const start = total ? state.offset + 1 : 0;
        const end = Math.min(state.offset + pageSize, total);
        const pages = Math.max(1, Math.ceil(total / pageSize));
        const current = Math.floor(state.offset / pageSize) + 1;
        host.classList.toggle('hidden', total <= pageSize);
        host.classList.toggle('flex', total > pageSize);
        $('inbox-pagination-label').textContent =
            'Showing ' + start + '–' + end + ' of ' + total + ' records · Page ' + current + ' of ' + pages;
        $('inbox-previous').disabled = state.offset <= 0;
        $('inbox-next').disabled = state.offset + pageSize >= total;
    }

    function renderFollowupPanel(row, followup) {
        if (!['new_believer', 'prayer_guidance'].includes(row.request_type)) return '';
        const due = followup && followup.next_follow_up_at
            ? dateLabel(followup.next_follow_up_at) : 'Not scheduled';
        const lastContact = followup && followup.last_contact_at
            ? dateLabel(followup.last_contact_at) : 'No contact logged yet';
        const attempts = Number(followup && followup.contact_attempt_count || 0);
        const outcome = followup && followup.follow_up_outcome
            ? String(followup.follow_up_outcome).replace(/_/g, ' ') : 'Awaiting first contact';
        const latestNote = followup && followup.last_followup_note
            ? '<p class="mt-2 rounded-lg bg-white p-2 text-xs leading-5 text-slate-600">' +
                escapeHtml(followup.last_followup_note) + '</p>' : '';

        if (archived(row)) {
            return '<section class="mt-4 rounded-xl border border-slate-200 bg-slate-50 p-4">' +
                '<div class="flex flex-wrap items-center justify-between gap-2">' +
                '<h4 class="text-xs font-bold text-slate-800">Connection follow-up summary</h4>' +
                '<span class="text-[10px] font-semibold text-slate-500">Archived</span></div>' +
                '<p class="mt-2 text-xs text-slate-600">Outcome: ' + escapeHtml(outcome) +
                ' · Contact attempts: ' + attempts + '</p>' +
                '<p class="mt-1 text-[11px] text-slate-500">Last contact: ' + escapeHtml(lastContact) +
                ' · Next follow-up: ' + escapeHtml(due) + '</p>' + latestNote + '</section>';
        }

        return '<section class="mt-4 rounded-xl border border-blue-100 bg-blue-50/70 p-4">' +
            '<div class="flex flex-wrap items-center justify-between gap-2">' +
            '<h4 class="text-xs font-extrabold text-blue-950"><i class="fas fa-user-clock mr-1.5" aria-hidden="true"></i>Connection follow-up</h4>' +
            '<span class="text-[10px] font-semibold text-blue-800">' + attempts + ' contact attempt(s)</span></div>' +
            '<p class="mt-2 text-[11px] text-blue-900">Outcome: ' + escapeHtml(outcome) +
            ' · Next follow-up: ' + escapeHtml(due) + ' · Last contact: ' + escapeHtml(lastContact) + '</p>' +
            latestNote +
            '<form data-followup-form data-assignment-id="' + escapeHtml(row.assignment_id) + '" class="mt-3 grid gap-3">' +
                '<div class="grid gap-3 sm:grid-cols-2">' +
                    '<div><label class="mb-1 block text-[10px] font-bold uppercase tracking-wide text-slate-600">Action</label>' +
                    '<select data-followup-action class="w-full rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs text-slate-800">' +
                        '<option value="schedule">Schedule next follow-up</option>' +
                        '<option value="contact_attempt">Log contact attempt</option>' +
                        '<option value="contacted">Record successful contact</option>' +
                        '<option value="meeting_scheduled">Meeting scheduled</option>' +
                        '<option value="referred">Refer to another church leader</option>' +
                        '<option value="completed">Complete follow-up</option>' +
                        '<option value="declined">Person declined further contact</option>' +
                    '</select></div>' +
                    '<div><label class="mb-1 block text-[10px] font-bold uppercase tracking-wide text-slate-600">Next follow-up / meeting time</label>' +
                    '<input data-followup-date type="datetime-local" value="' + dateTimeLocalValue(followup && followup.next_follow_up_at) +
                    '" class="w-full rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs text-slate-800"></div>' +
                '</div>' +
                '<div class="grid gap-3 sm:grid-cols-2">' +
                    '<div><label class="mb-1 block text-[10px] font-bold uppercase tracking-wide text-slate-600">Contact method</label>' +
                    '<select data-followup-method class="w-full rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs text-slate-800">' +
                        '<option value="">Not applicable</option><option value="phone">Phone</option><option value="email">Email</option>' +
                        '<option value="in_person">In person</option><option value="message">Message</option><option value="other">Other</option>' +
                    '</select></div>' +
                    '<div><label class="mb-1 block text-[10px] font-bold uppercase tracking-wide text-slate-600">Outcome</label>' +
                    '<select data-followup-outcome class="w-full rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs text-slate-800">' +
                        '<option value="">Choose outcome where applicable</option>' +
                        '<option value="attempted_no_answer">No answer</option><option value="invalid_contact">Contact details invalid</option>' +
                        '<option value="follow_up_required">Follow-up needed</option><option value="contacted">Contact made</option>' +
                        '<option value="meeting_scheduled">Meeting arranged</option><option value="not_interested">Not interested</option>' +
                    '</select></div>' +
                '</div>' +
                '<div><label class="mb-1 block text-[10px] font-bold uppercase tracking-wide text-slate-600">Operational note (optional)</label>' +
                '<textarea data-followup-note rows="2" maxlength="500" placeholder="Record only the contact outcome or next action. Do not enter prayer or counselling details." ' +
                'class="w-full rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs leading-5 text-slate-800"></textarea></div>' +
                '<div class="flex flex-wrap items-center justify-between gap-2"><p class="max-w-xl text-[10px] leading-4 text-slate-500">Use this for consented connection follow-up only. Sensitive prayer and counselling details do not belong in these notes.</p>' +
                '<button type="submit" class="rounded-lg bg-blue-700 px-4 py-2.5 text-xs font-bold text-white hover:bg-blue-800">Save follow-up</button></div>' +
            '</form></section>';
    }

    function renderAssignments(rows, total) {
        const container = $('leadership-inbox-list');
        const title = state.filter === 'open' ? 'Open assignments'
            : state.filter === 'archived' ? 'Archived approvals & requests' : 'All assigned records';
        $('inbox-section-title').textContent = title;
        $('inbox-page-caption').textContent = total + ' ' +
            (state.filter === 'open' ? 'open items' : state.filter === 'archived' ? 'archived records' : 'assigned records') +
            ' · Records remain available for reference';
        $('inbox-count').textContent = total + ' record' + (total === 1 ? '' : 's');
        updateFilterControls();
        renderPagination(total);

        if (!rows.length) {
            const heading = state.filter === 'archived' ? 'No archived records yet'
                : state.filter === 'all' ? 'No assigned records yet' : 'No open assignments';
            const message = state.filter === 'archived'
                ? 'Completed approvals and closed requests will be retained here.'
                : state.filter === 'all'
                    ? 'No requests have been assigned to your account yet.'
                    : 'There are no open requests assigned to you.';
            container.innerHTML = '<div class="rounded-2xl border border-slate-200 bg-white p-10 text-center shadow-sm">' +
                '<span class="mx-auto flex h-14 w-14 items-center justify-center rounded-2xl bg-blue-50 text-blue-700"><i class="fas ' +
                (state.filter === 'archived' ? 'fa-box-archive' : 'fa-inbox') + ' text-xl"></i></span>' +
                '<h3 class="mt-4 font-bold text-slate-900">' + heading + '</h3>' +
                '<p class="mx-auto mt-2 max-w-lg text-sm leading-6 text-slate-500">' + message + '</p></div>';
            return;
        }

        container.innerHTML = rows.map(row => {
            const isArchived = archived(row);
            const isPrivate = row.is_private === true;
            const typeLabel = labels[row.request_type] || 'Church Request';
            const submitted = dateLabel(row.created_at);
            const contact = row.contact_detail
                ? '<p class="mt-2 text-xs text-slate-500"><i class="fas fa-address-card mr-1"></i>' +
                    escapeHtml(row.contact_detail) + '</p>' : '';
            const requestStatus = String(row.request_status || 'pending');
            const statusText = isArchived ? requestStatus.replace(/_/g, ' ')
                : String(row.assignment_status || 'assigned').replace(/_/g, ' ');
            const statusClass = isArchived
                ? 'border-slate-200 bg-slate-100 text-slate-700'
                : 'border-blue-100 bg-blue-50 text-blue-800';
            let actions = '';
            if (!isArchived && row.request_type === 'counseling' && requestStatus.toLowerCase() === 'pending') {
                actions = '<button type="button" data-counseling-id="' + escapeHtml(row.request_id) +
                    '" data-counseling-decision="Approved" class="rounded-xl bg-emerald-700 px-4 py-2.5 text-xs font-bold text-white shadow-sm transition hover:bg-emerald-800">Approve appointment</button>' +
                    '<button type="button" data-counseling-id="' + escapeHtml(row.request_id) +
                    '" data-counseling-decision="Declined" class="rounded-xl border border-rose-200 bg-white px-4 py-2.5 text-xs font-bold text-rose-700 transition hover:bg-rose-50">Decline appointment</button>';
            } else if (!isArchived && ['new_believer', 'prayer_guidance'].includes(row.request_type)) {
                actions = '';
            } else if (!isArchived) {
                const nextStatus = row.assignment_status === 'contacted' ? 'closed' : 'contacted';
                const label = nextStatus === 'closed' ? 'Close & archive' : 'Mark contacted';
                actions = '<button type="button" data-assignment-id="' + escapeHtml(row.assignment_id) +
                    '" data-next-status="' + nextStatus +
                    '" class="rounded-xl bg-blue-700 px-4 py-2.5 text-xs font-bold text-white shadow-sm transition hover:bg-blue-800">' + label + '</button>';
            } else {
                actions = '<span class="inline-flex items-center gap-2 text-xs font-semibold text-slate-500"><i class="fas fa-box-archive"></i> Archived record · retained for reference</span>';
            }
            return '<article class="rounded-2xl border border-slate-200 bg-white p-5 shadow-sm">' +
                '<div class="flex flex-wrap items-start justify-between gap-3"><div>' +
                '<div class="flex flex-wrap items-center gap-2">' +
                '<span class="rounded-full bg-blue-50 px-2.5 py-1 text-[10px] font-bold uppercase tracking-wide text-blue-700">' + escapeHtml(typeLabel) + '</span>' +
                (isPrivate ? '<span class="rounded-full bg-rose-50 px-2.5 py-1 text-[10px] font-bold uppercase tracking-wide text-rose-700">Private</span>' : '') +
                (isArchived ? '<span class="rounded-full bg-slate-100 px-2.5 py-1 text-[10px] font-bold uppercase tracking-wide text-slate-600">Archived</span>' : '') +
                '</div><h3 class="mt-3 text-base font-bold text-slate-900">' + escapeHtml(row.requester_name || 'Church visitor') + '</h3>' +
                '<p class="mt-1 text-xs text-slate-500">' + escapeHtml(row.church_name || 'Your church') + ' · Submitted ' + escapeHtml(submitted) + '</p>' +
                '<p class="mt-1 text-[11px] text-slate-500">Assigned ' + escapeHtml(dateLabel(row.assigned_at)) +
                ' · Last activity ' + escapeHtml(dateLabel(row.last_activity_at)) + '</p></div>' +
                '<span class="rounded-full border px-3 py-1 text-xs font-semibold capitalize ' + statusClass + '">' + escapeHtml(statusText) + '</span></div>' +
                '<p class="mt-4 whitespace-pre-wrap break-words text-sm leading-7 text-slate-700">' +
                escapeHtml(row.request_summary || 'No additional message supplied.') + '</p>' + contact +
                renderFollowupPanel(row, row.followup || null) + renderHistory(row) +
                '<div class="mt-5 flex flex-wrap justify-end gap-2 border-t border-slate-100 pt-4">' + actions + '</div></article>';
        }).join('');

        container.querySelectorAll('[data-assignment-id]').forEach(button => {
            button.addEventListener('click', () => updateAssignment(button));
        });
        container.querySelectorAll('[data-counseling-id]').forEach(button => {
            button.addEventListener('click', () => respondCounseling(button));
        });
        container.querySelectorAll('[data-followup-form]').forEach(form => {
            form.addEventListener('submit', saveFollowup);
        });
    }

    async function loadInbox(filter = state.filter, offset = state.offset) {
        if (state.loading) return;
        state.loading = true;
        state.filter = filter;
        state.offset = Math.max(0, offset);
        $('leadership-inbox-list').innerHTML = '<div class="rounded-2xl border border-slate-200 bg-white p-10 text-center text-sm text-slate-500 shadow-sm"><i class="fas fa-circle-notch fa-spin mr-2 text-blue-600"></i> Loading assigned records and approval history…</div>';
        try {
            const client = state.client || await waitForClient();
            state.client = client;
            const auth = await client.auth.getUser();
            if (auth.error) throw auth.error;
            if (!auth.data || !auth.data.user) {
                window.location.replace('login.html?redirect=leadership-inbox.html');
                return;
            }
            const profileResult = await client.from('profiles')
                .select('role, status, is_blocked')
                .eq('id', auth.data.user.id)
                .maybeSingle();
            if (profileResult.error) throw profileResult.error;
            const profile = profileResult.data;
            if (!profile || !['pastor', 'deacon'].includes(profile.role) ||
                profile.status !== 'active' || profile.is_blocked) {
                throw new Error('The Leadership Inbox is available only to active, appointed Pastors and Deacons.');
            }

            const countsResult = await client.rpc('get_my_leadership_inbox_counts');
            if (countsResult.error) throw countsResult.error;
            const counts = Array.isArray(countsResult.data) ? countsResult.data[0] : countsResult.data;
            state.counts = counts || { total_count: 0, open_count: 0, archived_count: 0 };
            const total = Number(state.filter === 'open' ? state.counts.open_count
                : state.filter === 'archived' ? state.counts.archived_count : state.counts.total_count) || 0;
            let inboxResult;
            let rows = [];
            do {
                inboxResult = await client.rpc('get_my_leadership_inbox', {
                    p_limit: pageSize, p_offset: state.offset, p_archive_filter: state.filter
                });
                if (inboxResult.error) throw inboxResult.error;
                rows = inboxResult.data || [];
                if (rows.length || state.offset <= 0 || total <= 0) break;
                state.offset = Math.max(0, state.offset - pageSize);
            } while (true);

            const followupsResult = await client.rpc('get_my_leadership_followup_overview');
            if (followupsResult.error) throw followupsResult.error;
            state.followups = new Map((followupsResult.data || []).map(item => [item.assignment_id, item]));
            rows = rows.map(row => ({
                ...row,
                followup: state.followups.get(row.assignment_id) || null
            }));
            renderAssignments(rows, total);
        } finally {
            state.loading = false;
        }
    }

    async function respondCounseling(button) {
        const decision = button.dataset.counselingDecision;
        const verb = decision === 'Approved' ? 'approve' : 'decline';
        if (!window.confirm('Are you sure you want to ' + verb +
            ' this counseling appointment? The decision will be retained in your approval history.')) return;
        const original = button.textContent;
        button.disabled = true;
        button.textContent = 'Saving…';
        try {
            const result = await state.client.rpc('update_counseling_appointment_status', {
                p_appointment_id: button.dataset.counselingId, p_new_status: decision
            });
            if (result.error) throw result.error;
            notice('Counseling appointment ' + decision.toLowerCase() +
                ' successfully. The decision has been archived and the requester has been notified.', 'success');
            await loadInbox(state.filter, state.offset);
        } catch (error) {
            notice(error.message || 'The counseling response could not be saved.', 'error');
            button.disabled = false;
            button.textContent = original;
        }
    }

    async function saveFollowup(event) {
        event.preventDefault();
        const form = event.currentTarget;
        const assignmentId = form.dataset.assignmentId;
        const action = form.querySelector('[data-followup-action]').value;
        const dueValue = form.querySelector('[data-followup-date]').value;
        const contactMethod = form.querySelector('[data-followup-method]').value || null;
        const outcome = form.querySelector('[data-followup-outcome]').value || null;
        const operationalNote = form.querySelector('[data-followup-note]').value.trim() || null;
        const button = form.querySelector('button[type="submit"]');

        if (['schedule','meeting_scheduled'].includes(action) && !dueValue) {
            notice('Choose a future date and time for the next follow-up or meeting.', 'error');
            return;
        }
        if (['contact_attempt','contacted','meeting_scheduled'].includes(action) && !contactMethod) {
            notice('Choose the contact method used.', 'error');
            return;
        }
        if (['contact_attempt','contacted'].includes(action) && !outcome) {
            notice('Choose the outcome of the contact.', 'error');
            return;
        }
        if (operationalNote && operationalNote.length > 500) {
            notice('Operational notes may not exceed 500 characters.', 'error');
            return;
        }
        if (['completed','declined'].includes(action) &&
            !window.confirm(action === 'completed'
                ? 'Complete and archive this connection follow-up?'
                : 'Record that the person declined further contact and archive this follow-up?')) return;

        const original = button.textContent;
        button.disabled = true;
        button.textContent = 'Saving…';
        try {
            const nextFollowUpAt = ['schedule','meeting_scheduled'].includes(action) && dueValue
                ? new Date(dueValue).toISOString() : null;
            const result = await state.client.rpc('record_my_leadership_followup', {
                p_assignment_id: assignmentId,
                p_action: action,
                p_next_follow_up_at: nextFollowUpAt,
                p_contact_method: contactMethod,
                p_outcome: outcome,
                p_operational_note: operationalNote
            });
            if (result.error) throw result.error;
            notice('Connection follow-up saved and added to its private activity record.', 'success');
            await loadInbox(state.filter, state.offset);
        } catch (error) {
            notice(error.message || 'The follow-up could not be saved.', 'error');
            button.disabled = false;
            button.textContent = original;
        }
    }

    async function updateAssignment(button) {
        const nextStatus = button.dataset.nextStatus;
        const original = button.textContent;
        button.disabled = true;
        button.textContent = 'Saving…';
        try {
            const result = await state.client.rpc('update_my_leadership_request_status', {
                p_assignment_id: button.dataset.assignmentId, p_new_status: nextStatus
            });
            if (result.error) throw result.error;
            notice(nextStatus === 'closed'
                ? 'Assignment closed and archived. It remains available under Archived and All records.'
                : 'Request marked as contacted. This action has been added to its activity history.', 'success');
            await loadInbox(state.filter, state.offset);
        } catch (error) {
            notice(error.message || 'The assignment could not be updated.', 'error');
            button.disabled = false;
            button.textContent = original;
        }
    }

    document.addEventListener('DOMContentLoaded', () => {
        document.querySelectorAll('[data-inbox-filter]').forEach(button => {
            button.addEventListener('click', () => loadInbox(button.dataset.inboxFilter, 0)
                .catch(error => notice(error.message || 'Inbox filter could not be loaded.', 'error')));
        });
        $('inbox-previous').addEventListener('click', () => loadInbox(state.filter, Math.max(0, state.offset - pageSize))
            .catch(error => notice(error.message || 'Previous page could not be loaded.', 'error')));
        $('inbox-next').addEventListener('click', () => loadInbox(state.filter, state.offset + pageSize)
            .catch(error => notice(error.message || 'Next page could not be loaded.', 'error')));
        $('refresh-inbox').addEventListener('click', () => loadInbox(state.filter, state.offset)
            .catch(error => notice(error.message || 'Inbox refresh failed.', 'error')));
        loadInbox().catch(error => {
            $('leadership-inbox-list').innerHTML = '';
            notice(error.message || 'Leadership Inbox could not be loaded.', 'error');
        });
    });
})();