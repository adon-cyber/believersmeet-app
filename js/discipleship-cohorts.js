'use strict';

(function () {
    const client = window.sbClient || window.supabaseClient;
    const state = {
        client,
        userId: null,
        organizationId: null,
        branchId: null,
        branchName: null,
        canManageBranch: false,
        courses: [],
        groups: [],
        memberCohorts: [],
        myParticipations: [],
        adminCohorts: [],
        facilitatedCohorts: [],
        busy: false
    };

    const byId = id => document.getElementById(id);

    function makeNode(tag, className, value) {
        const element = document.createElement(tag);
        if (className) element.className = className;
        if (value !== undefined && value !== null) element.textContent = String(value);
        return element;
    }

    function makeButton(label, className, callback) {
        const button = makeNode('button', className, label);
        button.type = 'button';
        button.addEventListener('click', callback);
        return button;
    }

    function setStatus(message, kind = 'info') {
        const host = byId('cohort-page-status');
        if (!host) return;
        host.textContent = message || '';
        host.className = 'mt-6 rounded-2xl border px-4 py-3 text-sm';
        if (!message) {
            host.classList.add('hidden');
            return;
        }
        const palette = {
            info: ['border-blue-200', 'bg-blue-50', 'text-blue-900'],
            success: ['border-emerald-200', 'bg-emerald-50', 'text-emerald-900'],
            warning: ['border-amber-200', 'bg-amber-50', 'text-amber-900'],
            error: ['border-rose-200', 'bg-rose-50', 'text-rose-900']
        }[kind] || ['border-blue-200', 'bg-blue-50', 'text-blue-900'];
        host.classList.add(...palette);
        host.classList.remove('hidden');
    }

    function setBusy(busy) {
        state.busy = busy;
        document.querySelectorAll('#cohort-create-form button, #cohort-create-form input, #cohort-create-form textarea, #cohort-create-form select, #cohort-refresh')
            .forEach(control => { control.disabled = busy; });
    }

    function formatDate(value) {
        if (!value) return 'Not scheduled';
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return 'Not scheduled';
        return new Intl.DateTimeFormat(undefined, {
            dateStyle: 'medium',
            timeStyle: 'short'
        }).format(date);
    }

    function formatWindow(startsAt, endsAt) {
        if (!startsAt && !endsAt) return 'Schedule to be confirmed';
        if (startsAt && endsAt) return formatDate(startsAt) + ' – ' + formatDate(endsAt);
        return startsAt ? 'Starts ' + formatDate(startsAt) : 'Ends ' + formatDate(endsAt);
    }

    async function rpc(name, args) {
        const result = await state.client.rpc(name, args);
        if (result.error) throw result.error;
        return result.data;
    }

    function renderSelect(select, items, placeholder, getValue, getLabel) {
        select.replaceChildren();
        const empty = document.createElement('option');
        empty.value = '';
        empty.textContent = placeholder;
        select.appendChild(empty);
        (items || []).forEach(item => {
            const option = document.createElement('option');
            option.value = String(getValue(item));
            option.textContent = String(getLabel(item));
            select.appendChild(option);
        });
    }

    function renderMemberCohorts() {
        const host = byId('cohort-member-list');
        host.replaceChildren();

        if (!state.memberCohorts.length) {
            host.appendChild(makeNode('div', 'bm-p42b-card col-span-full p-6 text-sm leading-6 text-slate-600',
                'There are no open learning cohorts available to your account in this branch right now. Check back when your church opens a learning circle.'));
            return;
        }

        state.memberCohorts.forEach(cohort => {
            const card = makeNode('article', 'bm-p42b-card flex min-w-0 flex-col p-5');
            const top = makeNode('div', 'flex items-start justify-between gap-3');
            const titleArea = makeNode('div', 'min-w-0');
            titleArea.appendChild(makeNode('p', 'text-xs font-bold uppercase tracking-wide text-blue-700', cohort.course_title || 'Academy course'));
            titleArea.appendChild(makeNode('h3', 'mt-1 break-words text-lg font-extrabold text-slate-900', cohort.title || 'Learning cohort'));
            top.appendChild(titleArea);
            top.appendChild(makeNode('span', 'shrink-0 rounded-full bg-blue-50 px-2.5 py-1 text-[11px] font-bold text-blue-800', 'Open'));
            card.appendChild(top);

            if (cohort.description) {
                card.appendChild(makeNode('p', 'mt-3 text-sm leading-6 text-slate-600', cohort.description));
            }
            card.appendChild(makeNode('p', 'mt-4 text-xs font-semibold text-slate-500',
                cohort.group_name ? 'Small Group: ' + cohort.group_name : 'Branch-wide cohort'));
            card.appendChild(makeNode('p', 'mt-1 text-xs text-slate-500', formatWindow(cohort.starts_at, cohort.ends_at)));
            card.appendChild(makeNode('p', 'mt-4 text-xs font-semibold text-slate-600',
                (Number(cohort.active_participants) || 0) + ' active participants'));

            if (cohort.my_participation_id) {
                card.appendChild(makeNode('p', 'mt-4 rounded-xl bg-emerald-50 px-3 py-2 text-xs font-bold text-emerald-800',
                    'You are participating in this cohort.'));
                card.appendChild(makeButton('Leave cohort',
                    'bm-p42b-button mt-4 w-full rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-bold text-slate-700 hover:bg-slate-50',
                    () => leaveCohort(cohort.my_participation_id)));
            } else if (!cohort.has_course_enrolment) {
                card.appendChild(makeNode('p', 'mt-4 rounded-xl bg-amber-50 px-3 py-2 text-xs leading-5 text-amber-900',
                    'Enrol in this published Academy course before joining the cohort. Your course enrolment remains your choice.'));
                card.appendChild(makeButton('Explore Academy course',
                    'bm-p42b-button mt-4 w-full rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-bold text-white hover:bg-blue-800',
                    () => { window.location.href = 'discipleship-academy.html'; }));
            } else {
                card.appendChild(makeNode('p', 'mt-4 text-xs leading-5 text-slate-500',
                    'Your course enrolment is active. Joining this cohort is a separate voluntary choice.'));
                card.appendChild(makeButton('Join cohort',
                    'bm-p42b-button mt-4 w-full rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-bold text-white hover:bg-blue-800',
                    () => joinCohort(cohort.cohort_id)));
            }
            host.appendChild(card);
        });
    }

    function renderMyParticipations() {
        const host = byId('cohort-my-participation-list');
        host.replaceChildren();

        if (!state.myParticipations.length) {
            host.appendChild(makeNode('div', 'bm-p42b-card col-span-full p-6 text-sm text-slate-600',
                'You have not joined a learning cohort in this branch.'));
            return;
        }

        state.myParticipations.forEach(item => {
            const card = makeNode('article', 'bm-p42b-card flex min-w-0 flex-col p-5');
            card.appendChild(makeNode('p', 'text-xs font-bold uppercase tracking-wide text-blue-700', item.course_title || 'Academy course'));
            card.appendChild(makeNode('h3', 'mt-1 break-words text-lg font-extrabold text-slate-900', item.cohort_title || 'Learning cohort'));

            const active = item.participant_status === 'active';
            const statusLabel = active ? 'Participating' : 'Left';
            const statusClass = active
                ? 'mt-3 w-fit rounded-full bg-blue-50 px-2.5 py-1 text-[11px] font-bold text-blue-800'
                : 'mt-3 w-fit rounded-full bg-slate-100 px-2.5 py-1 text-[11px] font-bold text-slate-700';
            card.appendChild(makeNode('span', statusClass, statusLabel));
            card.appendChild(makeNode('p', 'mt-3 text-xs text-slate-500', 'Joined ' + formatDate(item.joined_at)));
            if (item.left_at) card.appendChild(makeNode('p', 'mt-1 text-xs text-slate-500', 'Left ' + formatDate(item.left_at)));

            if (active && item.has_current_access !== true) {
                card.appendChild(makeNode('p', 'mt-4 rounded-xl bg-amber-50 px-3 py-2 text-xs leading-5 text-amber-900',
                    'Your access to this cohort is no longer active. This can happen when approved Small Group membership changes. Your course enrolment and learning history remain separate.'));
            } else if (active) {
                card.appendChild(makeNode('p', 'mt-4 text-xs text-slate-500',
                    'Your cohort participation is active. You can leave at any time.'));
            }

            if (active) {
                card.appendChild(makeButton('Leave cohort',
                    'bm-p42b-button mt-4 w-full rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-bold text-slate-700 hover:bg-slate-50',
                    () => leaveCohort(item.participation_id)));
            }
            host.appendChild(card);
        });
    }

    function renderFacilitatedCohorts() {
        const section = byId('cohort-facilitator-section');
        const host = byId('cohort-facilitator-list');
        host.replaceChildren();

        if (!state.facilitatedCohorts.length) {
            section.classList.add('hidden');
            return;
        }
        section.classList.remove('hidden');

        state.facilitatedCohorts.forEach(cohort => {
            const card = makeNode('article', 'bm-p42b-card p-5');
            card.appendChild(makeNode('p', 'text-xs font-bold uppercase tracking-wide text-indigo-700', cohort.course_title || 'Academy course'));
            card.appendChild(makeNode('h3', 'mt-1 text-lg font-extrabold text-slate-900', cohort.title || 'Learning cohort'));
            card.appendChild(makeNode('p', 'mt-2 text-xs text-slate-500',
                cohort.group_name ? 'Small Group: ' + cohort.group_name : 'Branch-wide cohort'));
            card.appendChild(makeNode('p', 'mt-3 text-xs text-slate-500', formatWindow(cohort.starts_at, cohort.ends_at)));

            const stats = makeNode('div', 'mt-5 grid grid-cols-2 gap-3');
            const participants = makeNode('div', 'rounded-xl bg-slate-50 p-3');
            participants.appendChild(makeNode('p', 'text-[11px] font-bold uppercase tracking-wide text-slate-500', 'Active participants'));
            participants.appendChild(makeNode('p', 'mt-1 text-2xl font-extrabold tabular-nums text-slate-900', Number(cohort.active_participants) || 0));
            const completed = makeNode('div', 'rounded-xl bg-slate-50 p-3');
            completed.appendChild(makeNode('p', 'text-[11px] font-bold uppercase tracking-wide text-slate-500', 'Course completed'));
            completed.appendChild(makeNode('p', 'mt-1 text-2xl font-extrabold tabular-nums text-slate-900', Number(cohort.completed_course_learners) || 0));
            stats.append(participants, completed);
            card.appendChild(stats);
            card.appendChild(makeNode('p', 'mt-4 text-xs leading-5 text-slate-500',
                'Aggregate cohort information only. Individual learner identities and lesson histories are not available in this workspace.'));
            host.appendChild(card);
        });
    }

    function renderAdminCohorts() {
        const host = byId('cohort-admin-list');
        host.replaceChildren();

        if (!state.adminCohorts.length) {
            host.appendChild(makeNode('div', 'bm-p42b-card p-6 text-sm leading-6 text-slate-600',
                'No learning cohorts have been created for this branch yet.'));
            return;
        }

        state.adminCohorts.forEach(cohort => {
            const card = makeNode('article', 'bm-p42b-card p-5 sm:p-6');
            const head = makeNode('div', 'flex flex-wrap items-start justify-between gap-3');
            const titleArea = makeNode('div', 'min-w-0');
            titleArea.appendChild(makeNode('p', 'text-xs font-bold uppercase tracking-wide text-indigo-700', cohort.course_title || 'Academy course'));
            titleArea.appendChild(makeNode('h3', 'mt-1 break-words text-lg font-extrabold text-slate-900', cohort.title || 'Learning cohort'));
            if (cohort.description) titleArea.appendChild(makeNode('p', 'mt-2 text-sm leading-6 text-slate-600', cohort.description));
            head.append(titleArea, makeNode('span', cohort.cohort_status === 'open'
                ? 'rounded-full bg-emerald-50 px-2.5 py-1 text-[11px] font-bold text-emerald-800'
                : 'rounded-full bg-slate-100 px-2.5 py-1 text-[11px] font-bold text-slate-700',
            cohort.cohort_status === 'open' ? 'Open' : 'Closed'));
            card.appendChild(head);

            card.appendChild(makeNode('p', 'mt-3 text-xs text-slate-500',
                cohort.group_link_required
                    ? (cohort.group_name ? 'Linked Small Group: ' + cohort.group_name : 'Linked Small Group unavailable; cohort closed')
                    : 'Branch-wide cohort'));
            card.appendChild(makeNode('p', 'mt-1 text-xs text-slate-500', formatWindow(cohort.starts_at, cohort.ends_at)));

            const stats = makeNode('div', 'mt-4 grid grid-cols-2 gap-3 sm:grid-cols-3');
            [
                ['Active participants', cohort.active_participants],
                ['Completed learners', cohort.completed_course_learners],
                ['Facilitators', Array.isArray(cohort.facilitators) ? cohort.facilitators.length : 0]
            ].forEach(([label, value]) => {
                const item = makeNode('div', 'rounded-xl bg-slate-50 p-3');
                item.appendChild(makeNode('p', 'text-[11px] font-bold uppercase tracking-wide text-slate-500', label));
                item.appendChild(makeNode('p', 'mt-1 text-xl font-extrabold tabular-nums text-slate-900', Number(value) || 0));
                stats.appendChild(item);
            });
            card.appendChild(stats);

            const facilitatorHost = makeNode('div', 'mt-4');
            facilitatorHost.appendChild(makeNode('p', 'text-xs font-bold uppercase tracking-wide text-slate-500', 'Assigned facilitators'));
            const assigned = makeNode('div', 'mt-2 flex flex-wrap gap-2');
            (Array.isArray(cohort.facilitators) ? cohort.facilitators : []).forEach(facilitator => {
                const chip = makeNode('div', 'inline-flex items-center gap-2 rounded-full border border-slate-200 bg-white px-3 py-1.5 text-xs font-semibold text-slate-700');
                chip.appendChild(makeNode('span', '', facilitator.display_name || 'Facilitator'));
                if (facilitator.access_current === false) {
                    chip.appendChild(makeNode('span', 'rounded-full bg-amber-50 px-2 py-0.5 text-[10px] font-bold text-amber-800', 'Access paused'));
                }
                if (cohort.cohort_status === 'open') {
                    chip.appendChild(makeButton('Revoke',
                        'rounded-full px-2 py-0.5 text-[11px] font-bold text-rose-700 hover:bg-rose-50',
                        () => revokeFacilitator(facilitator.assignment_id)));
                }
                assigned.appendChild(chip);
            });
            if (!(cohort.facilitators || []).length) {
                assigned.appendChild(makeNode('p', 'text-xs text-slate-500', 'No active facilitator assignment.'));
            }
            facilitatorHost.appendChild(assigned);

            const picker = makeNode('div', 'mt-3');
            if (cohort.cohort_status === 'open') {
                picker.appendChild(makeButton('Assign facilitator',
                    'bm-p42b-button rounded-xl border border-indigo-200 bg-indigo-50 px-3 py-2 text-xs font-extrabold text-indigo-800 hover:bg-indigo-100',
                    () => openFacilitatorPicker(cohort.cohort_id, picker)));
            }
            facilitatorHost.appendChild(picker);
            card.appendChild(facilitatorHost);

            if (cohort.cohort_status === 'open') {
                card.appendChild(makeButton('Close cohort',
                    'bm-p42b-button mt-5 rounded-xl border border-slate-300 bg-white px-3 py-2 text-xs font-bold text-slate-700 hover:bg-slate-50',
                    () => closeCohort(cohort.cohort_id)));
            }
            host.appendChild(card);
        });
    }

    async function openFacilitatorPicker(cohortId, host) {
        if (state.busy) return;
        host.replaceChildren(makeNode('p', 'text-xs text-slate-500', 'Loading eligible branch facilitators…'));
        try {
            const candidates = await rpc('list_my_discipleship_cohort_facilitator_candidates', {
                p_cohort_id: cohortId
            });
            host.replaceChildren();
            if (!Array.isArray(candidates) || !candidates.length) {
                host.appendChild(makeNode('p', 'text-xs leading-5 text-slate-500',
                    'No eligible facilitators are available. For a Small Group-linked cohort, candidates must be approved group members or designated group people with current branch membership.'));
                return;
            }

            const row = makeNode('div', 'grid gap-2 sm:grid-cols-[1fr_1fr_auto]');
            const select = document.createElement('select');
            select.className = 'bm-p42b-field';
            renderSelect(select, candidates, 'Choose a facilitator', item => item.user_id, item => item.display_name);
            const reason = document.createElement('input');
            reason.className = 'bm-p42b-field';
            reason.maxLength = 500;
            reason.placeholder = 'Reason for assignment (5–500 characters)';
            reason.required = true;
            const assign = makeButton('Assign',
                'bm-p42b-button rounded-xl bg-indigo-700 px-4 py-2 text-sm font-bold text-white hover:bg-indigo-800',
                async () => {
                    if (!select.value || reason.value.trim().length < 5) {
                        setStatus('Choose a facilitator and enter a reason of at least five characters.', 'warning');
                        return;
                    }
                    await assignFacilitator(cohortId, select.value, reason.value.trim());
                });
            row.append(select, reason, assign);
            host.appendChild(row);
        } catch (error) {
            host.replaceChildren(makeNode('p', 'text-xs text-rose-700', error?.message || 'Eligible facilitators could not be loaded.'));
        }
    }

    function renderAdminForm() {
        const courseSelect = byId('cohort-publication');
        const groupSelect = byId('cohort-group');
        renderSelect(courseSelect, state.courses, 'Choose a published Academy course',
            course => course.publication_id,
            course => (course.curriculum_title || 'Academy') + ' — ' + (course.course_title || 'Course') + ' (v' + (course.version_number || 1) + ')');
        renderSelect(groupSelect, state.groups, 'No Small Group link — branch-wide cohort',
            group => group.group_id,
            group => group.group_name || 'Small Group');

        const submit = byId('cohort-create-submit');
        submit.disabled = !state.courses.length || state.busy;
        if (!state.courses.length) {
            setStatus('This branch has no published Academy courses yet. Publish a course before creating its learning cohort.', 'info');
        }
    }

    async function loadPage() {
        const [memberCohorts, participations, facilitated] = await Promise.all([
            rpc('list_my_discipleship_cohorts', { p_church_id: state.branchId }),
            rpc('get_my_discipleship_cohort_participations', { p_church_id: state.branchId }),
            rpc('list_my_discipleship_facilitated_cohorts', { p_church_id: state.branchId })
        ]);

        state.memberCohorts = Array.isArray(memberCohorts) ? memberCohorts : [];
        state.myParticipations = Array.isArray(participations) ? participations : [];
        state.facilitatedCohorts = Array.isArray(facilitated) ? facilitated : [];
        renderMemberCohorts();
        renderMyParticipations();
        renderFacilitatedCohorts();

        const capability = await rpc('can_manage_my_discipleship_workspace', {
            p_organization_id: state.organizationId,
            p_church_id: state.branchId
        });
        state.canManageBranch = capability?.can_manage_branch === true;
        byId('cohort-admin-section').classList.toggle('hidden', !state.canManageBranch);

        if (state.canManageBranch) {
            const [admin, groups, courses] = await Promise.all([
                rpc('list_my_discipleship_cohort_admin_workspace', {
                    p_organization_id: state.organizationId,
                    p_church_id: state.branchId
                }),
                rpc('list_my_discipleship_cohort_groups', { p_church_id: state.branchId }),
                rpc('list_my_discipleship_courses', { p_church_id: state.branchId })
            ]);
            state.adminCohorts = Array.isArray(admin?.cohorts) ? admin.cohorts : [];
            state.groups = Array.isArray(groups) ? groups : [];
            state.courses = Array.isArray(courses) ? courses : [];
            renderAdminForm();
            renderAdminCohorts();
        } else {
            state.adminCohorts = [];
            state.groups = [];
            state.courses = [];
        }
    }

    async function refresh() {
        if (state.busy) return;
        setBusy(true);
        try {
            await loadPage();
            setStatus('', 'info');
        } catch (error) {
            console.error('Discipleship cohorts could not refresh:', error);
            setStatus(error?.message || 'Cohort information could not be refreshed. Try again.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function createCohort(event) {
        event.preventDefault();
        if (state.busy || !state.canManageBranch) return;
        const startsValue = byId('cohort-starts-at').value;
        const endsValue = byId('cohort-ends-at').value;
        const startsAt = startsValue ? new Date(startsValue) : null;
        const endsAt = endsValue ? new Date(endsValue) : null;

        if (startsAt && Number.isNaN(startsAt.getTime())) {
            setStatus('Enter a valid cohort start date.', 'error');
            return;
        }
        if (endsAt && Number.isNaN(endsAt.getTime())) {
            setStatus('Enter a valid cohort end date.', 'error');
            return;
        }
        if (startsAt && endsAt && endsAt <= startsAt) {
            setStatus('The cohort end must be later than its start.', 'error');
            return;
        }

        setBusy(true);
        try {
            const result = await rpc('create_my_discipleship_cohort', {
                p_organization_id: state.organizationId,
                p_church_id: state.branchId,
                p_publication_id: byId('cohort-publication').value,
                p_group_id: byId('cohort-group').value || null,
                p_title: byId('cohort-title').value.trim(),
                p_description: byId('cohort-description').value.trim() || null,
                p_starts_at: startsAt ? startsAt.toISOString() : null,
                p_ends_at: endsAt ? endsAt.toISOString() : null
            });
            if (result?.status !== 'created') throw new Error('The cohort creation response was incomplete.');
            byId('cohort-create-form').reset();
            setStatus('The learning cohort has been created. Members still choose whether to enrol and join.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Learning cohort creation failed:', error);
            setStatus(error?.message || 'The cohort could not be created.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function joinCohort(cohortId) {
        if (state.busy || !cohortId) return;
        setBusy(true);
        try {
            const result = await rpc('join_my_discipleship_cohort', { p_cohort_id: cohortId });
            setStatus(result?.status === 'already_joined'
                ? 'You are already participating in this cohort.'
                : 'You have joined the learning cohort.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Learning cohort join failed:', error);
            setStatus(error?.message || 'You could not join this cohort. Check your course enrolment and approved Small Group membership.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function leaveCohort(participationId) {
        if (state.busy || !participationId) return;
        if (!window.confirm('Leave this learning cohort? Your Academy course enrolment and lesson progress will remain unchanged.')) return;
        setBusy(true);
        try {
            await rpc('leave_my_discipleship_cohort', { p_participation_id: participationId });
            setStatus('You have left the cohort. Your Academy course enrolment and progress were not changed.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Learning cohort leave failed:', error);
            setStatus(error?.message || 'You could not leave this cohort. Refresh and try again.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function assignFacilitator(cohortId, userId, reason) {
        if (state.busy) return;
        setBusy(true);
        try {
            await rpc('assign_my_discipleship_cohort_facilitator', {
                p_cohort_id: cohortId,
                p_facilitator_user_id: userId,
                p_reason: reason
            });
            setStatus('The facilitator has been explicitly assigned to this cohort.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Cohort facilitator assignment failed:', error);
            setStatus(error?.message || 'The facilitator could not be assigned.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function revokeFacilitator(assignmentId) {
        if (state.busy || !assignmentId) return;
        const reason = window.prompt('Why is this facilitator assignment being revoked?');
        if (reason === null) return;
        if (reason.trim().length < 5) {
            setStatus('Enter a revocation reason of at least five characters.', 'warning');
            return;
        }
        setBusy(true);
        try {
            await rpc('revoke_my_discipleship_cohort_facilitator', {
                p_assignment_id: assignmentId,
                p_reason: reason.trim()
            });
            setStatus('The facilitator assignment has been revoked.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Cohort facilitator revocation failed:', error);
            setStatus(error?.message || 'The facilitator assignment could not be revoked.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function closeCohort(cohortId) {
        if (state.busy || !cohortId) return;
        const reason = window.prompt('Why is this cohort being closed?');
        if (reason === null) return;
        if (reason.trim().length < 5) {
            setStatus('Enter a closure reason of at least five characters.', 'warning');
            return;
        }
        setBusy(true);
        try {
            await rpc('close_my_discipleship_cohort', {
                p_cohort_id: cohortId,
                p_reason: reason.trim()
            });
            setStatus('The cohort has been closed. Learner course records and progress remain intact.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Cohort closure failed:', error);
            setStatus(error?.message || 'The cohort could not be closed.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function initialize() {
        if (!state.client?.auth) {
            setStatus('BelieversMeet could not connect to the Academy. Refresh or sign in again.', 'error');
            return;
        }

        try {
            const { data: authData, error: authError } = await state.client.auth.getUser();
            if (authError) throw authError;
            if (!authData?.user) {
                window.location.replace('login.html');
                return;
            }
            state.userId = authData.user.id;

            if (window.BelieversMeetBranchContextReady) {
                await window.BelieversMeetBranchContextReady;
            }
            const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
            if (!branch?.organization_id || !branch?.branch_id) {
                throw new Error('Choose an approved organization branch from the shared workspace selector before opening learning cohorts.');
            }

            state.organizationId = branch.organization_id;
            state.branchId = branch.branch_id;
            state.branchName = branch.branch_name || 'Selected branch';
            byId('cohort-branch-label').textContent = state.branchName;
            await loadPage();
        } catch (error) {
            console.error('Learning cohorts could not initialize:', error);
            setStatus(error?.message || 'The learning cohort workspace could not be loaded.', 'error');
            byId('cohort-member-list').replaceChildren(makeNode('div', 'bm-p42b-card col-span-full p-6 text-sm text-slate-600',
                'Learning cohorts are unavailable until the Academy foundations and active branch context are ready.'));
        }
    }

    byId('cohort-create-form').addEventListener('submit', createCohort);
    byId('cohort-refresh').addEventListener('click', refresh);

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        void initialize();
    }

    // Every cohort and facilitator read is re-authorized by its server RPC after branch changes.
    window.addEventListener('bm:active-branch-changed', () => {
        const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
        if (!branch?.organization_id || !branch?.branch_id) {
            setStatus('Choose an approved branch to view learning cohorts.', 'warning');
            return;
        }
        state.organizationId = branch.organization_id;
        state.branchId = branch.branch_id;
        state.branchName = branch.branch_name || 'Selected branch';
        byId('cohort-branch-label').textContent = state.branchName;
        void refresh();
    });
})();
