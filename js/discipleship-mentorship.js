'use strict';

(function () {
    const client = window.sbClient || window.supabaseClient;
    const state = { client, organizationId: null, branchId: null, branchName: '', canManage: false, candidates: [], courses: [], learners: [], mine: [], admin: [], mentored: [], busy: false };
    const byId = id => document.getElementById(id);
    const make = (tag, cls, value) => {
        const el = document.createElement(tag);
        if (cls) el.className = cls;
        if (value !== undefined && value !== null) el.textContent = String(value);
        return el;
    };
    const makeButton = (label, cls, handler) => {
        const el = make('button', cls, label);
        el.type = 'button';
        el.addEventListener('click', handler);
        return el;
    };

    function message(value, type = 'info') {
        const host = byId('mentorship-status');
        host.textContent = value || '';
        host.className = 'mt-6 rounded-2xl border px-4 py-3 text-sm';
        if (!value) return host.classList.add('hidden');
        const styles = {
            info: ['border-blue-200', 'bg-blue-50', 'text-blue-900'],
            success: ['border-emerald-200', 'bg-emerald-50', 'text-emerald-900'],
            warning: ['border-amber-200', 'bg-amber-50', 'text-amber-900'],
            error: ['border-rose-200', 'bg-rose-50', 'text-rose-900']
        };
        host.classList.add(...(styles[type] || styles.info));
        host.classList.remove('hidden');
    }

    function busy(value) {
        state.busy = value;
        document.querySelectorAll('#mentorship-propose-form button, #mentorship-propose-form input, #mentorship-propose-form textarea, #mentorship-propose-form select')
            .forEach(el => { el.disabled = value; });
    }

    async function rpc(name, args) {
        const { data, error } = await state.client.rpc(name, args);
        if (error) throw error;
        return data;
    }

    function fmt(value) {
        if (!value) return 'Not recorded';
        const date = new Date(value);
        return Number.isNaN(date.getTime()) ? 'Not recorded' :
            new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(date);
    }

    function selectOptions(select, values, placeholder) {
        select.replaceChildren();
        const empty = make('option', '', placeholder);
        empty.value = '';
        select.appendChild(empty);
        values.forEach(item => {
            const option = make('option', '', item.display_name || 'Member');
            option.value = item.user_id;
            select.appendChild(option);
        });
    }

    function renderMine() {
        const host = byId('mentorship-my-list');
        host.replaceChildren();
        if (!state.mine.length) {
            host.appendChild(make('div', 'bm-p43a-card col-span-full p-6 text-sm text-slate-600',
                'You do not have mentorship proposals or active relationships in this branch.'));
            return;
        }

        state.mine.forEach(item => {
            const card = make('article', 'bm-p43a-card flex min-w-0 flex-col p-5');
            const learner = item.my_role === 'learner';
            card.appendChild(make('p', 'text-xs font-bold uppercase tracking-wide text-indigo-700',
                learner ? 'You are the learner' : 'You are the proposed mentor'));
            card.appendChild(make('h3', 'mt-1 text-lg font-extrabold text-slate-900', item.other_person_name || 'Branch member'));
            card.appendChild(make('p', 'mt-1 text-xs font-semibold text-indigo-700', item.course_title || 'Academy course'));
            card.appendChild(make('span', 'mt-3 w-fit rounded-full bg-slate-100 px-2.5 py-1 text-[11px] font-bold capitalize text-slate-700',
                String(item.assignment_status).replace(/_/g, ' ')));
            card.appendChild(make('p', 'mt-3 text-xs text-slate-500', 'Proposed ' + fmt(item.proposed_at)));
            if (item.accepted_at) card.appendChild(make('p', 'mt-1 text-xs text-slate-500', 'Mentor accepted ' + fmt(item.accepted_at)));
            if (item.consented_at) card.appendChild(make('p', 'mt-1 text-xs text-slate-500', 'Learner consented ' + fmt(item.consented_at)));

            if (item.assignment_status === 'proposed' && !learner) {
                const actions = make('div', 'mt-5 flex flex-wrap gap-2');
                actions.appendChild(makeButton('Accept proposal',
                    'bm-p43a-button rounded-xl bg-indigo-700 px-4 py-2 text-sm font-bold text-white hover:bg-indigo-800',
                    () => accept(item.assignment_id)));
                actions.appendChild(makeButton('Decline',
                    'bm-p43a-button rounded-xl border border-slate-300 bg-white px-4 py-2 text-sm font-bold text-slate-700 hover:bg-slate-50',
                    () => decline(item.assignment_id)));
                card.appendChild(actions);
                card.appendChild(make('p', 'mt-3 text-xs leading-5 text-slate-500',
                    'Acceptance does not grant data access; learner consent is still required.'));
            } else if (item.assignment_status === 'mentor_accepted' && learner) {
                card.appendChild(make('p', 'mt-4 text-sm leading-6 text-slate-700',
                    'The mentor accepted. Choose which learning summaries you consent to share.'));
                const courseLabel = make('label', 'mt-4 flex items-start gap-2 text-sm font-semibold text-slate-700');
                const course = document.createElement('input');
                course.type = 'checkbox'; course.checked = true; course.className = 'mt-1 h-4 w-4';
                courseLabel.append(course, make('span', '', 'Share course titles and enrolment status (required).'));
                card.appendChild(courseLabel);

                const progressLabel = make('label', 'mt-3 flex items-start gap-2 text-sm text-slate-700');
                const progress = document.createElement('input');
                progress.type = 'checkbox'; progress.checked = false; progress.className = 'mt-1 h-4 w-4';
                progressLabel.append(progress, make('span', '', 'Also share aggregate lesson completion counts (optional).'));
                card.appendChild(progressLabel);

                card.appendChild(makeButton('Grant selected consent',
                    'bm-p43a-button mt-5 w-full rounded-xl bg-indigo-700 px-4 py-2.5 text-sm font-bold text-white hover:bg-indigo-800',
                    () => {
                        if (!course.checked) return message('Course summary is required. Leave this proposal unconsented or select course summary.', 'warning');
                        const scopes = ['course_summary'];
                        if (progress.checked) scopes.push('lesson_progress_summary');
                        grant(item.assignment_id, scopes);
                    }));
            } else if (item.assignment_status === 'active') {
                if (learner) {
                    const scopes = Array.isArray(item.consent_scopes) ? item.consent_scopes : [];
                    card.appendChild(make('p', 'mt-4 rounded-xl bg-emerald-50 px-3 py-2 text-xs leading-5 text-emerald-900',
                        'Shared scopes: ' + scopes.join(', ') + '. You can revoke consent at any time.'));
                    card.appendChild(makeButton('Revoke learner consent',
                        'bm-p43a-button mt-4 w-full rounded-xl border border-rose-200 bg-rose-50 px-4 py-2.5 text-sm font-bold text-rose-800 hover:bg-rose-100',
                        () => revoke(item.assignment_id)));
                } else {
                    card.appendChild(make('p', 'mt-4 rounded-xl bg-blue-50 px-3 py-2 text-xs leading-5 text-blue-900',
                        'This relationship is active only within the learner-selected consent scopes.'));
                }
                card.appendChild(makeButton('End mentorship',
                    'bm-p43a-button mt-3 w-full rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-bold text-slate-700 hover:bg-slate-50',
                    () => endOwn(item.assignment_id)));
            } else if (['proposed', 'mentor_accepted'].includes(item.assignment_status)) {
                card.appendChild(makeButton('End proposal',
                    'bm-p43a-button mt-4 rounded-xl border border-slate-300 bg-white px-3 py-2 text-xs font-bold text-slate-700 hover:bg-slate-50',
                    () => endOwn(item.assignment_id)));
            } else {
                card.appendChild(make('p', 'mt-4 text-xs text-slate-500', 'This relationship is closed. A new proposal requires fresh acceptance and consent.'));
            }
            host.appendChild(card);
        });
    }

    function renderMentored() {
        const section = byId('mentorship-mentor-section');
        const host = byId('mentorship-mentor-list');
        host.replaceChildren();
        if (!state.mentored.length) {
            section.classList.add('hidden');
            return;
        }
        section.classList.remove('hidden');
        state.mentored.forEach(person => {
            const card = make('article', 'bm-p43a-card p-5');
            card.appendChild(make('p', 'text-xs font-bold uppercase tracking-wide text-indigo-700', 'Consented learner'));
            card.appendChild(make('h3', 'mt-1 text-lg font-extrabold text-slate-900', person.learner_display_name || 'Learner'));
            card.appendChild(make('p', 'mt-2 text-xs text-slate-500',
                'Consent scopes: ' + (person.consent_scopes || []).join(', ')));
            (person.courses || []).forEach(course => {
                const courseCard = make('div', 'mt-4 rounded-xl bg-slate-50 p-4');
                courseCard.appendChild(make('h4', 'text-sm font-bold text-slate-900', course.course_title || 'Academy course'));
                courseCard.appendChild(make('p', 'mt-1 text-xs capitalize text-slate-500',
                    'Enrolment: ' + String(course.enrolment_status || 'unknown').replace(/_/g, ' ')));
                if (course.lesson_progress) {
                    courseCard.appendChild(make('p', 'mt-2 text-sm font-semibold text-slate-700',
                        Number(course.lesson_progress.completed_lessons) + ' of ' +
                        Number(course.lesson_progress.total_lessons) + ' lessons completed'));
                }
                card.appendChild(courseCard);
            });
            card.appendChild(make('p', 'mt-4 text-xs leading-5 text-slate-500',
                'Private reflections, pastoral notes, counselling information and full assessment answers are not available here.'));
            host.appendChild(card);
        });
    }

    async function loadLearnersForCourse(publicationId) {
        if (!publicationId || !state.canManage) {
            state.learners = [];
            selectOptions(byId('mentorship-learner'), [], 'Choose a course first');
            byId('mentorship-propose-submit').disabled = true;
            return;
        }
        const learners = await rpc('list_my_discipleship_mentor_learner_candidates', {
            p_publication_id: publicationId
        });
        state.learners = Array.isArray(learners) ? learners : [];
        selectOptions(byId('mentorship-learner'), state.learners, 'Choose a learner enrolled in this course');
        byId('mentorship-propose-submit').disabled =
            state.busy || !state.learners.length || !state.candidates.length;
    }

    function renderManager() {
        const section = byId('mentorship-admin-section');
        const host = byId('mentorship-admin-list');
        host.replaceChildren();
        if (!state.canManage) {
            section.classList.add('hidden');
            return;
        }
        section.classList.remove('hidden');

        const courseSelect = byId('mentorship-publication');
        const previousPublication = courseSelect.value;
        courseSelect.replaceChildren();
        const empty = make('option', '', 'Choose a course with enrolled learners');
        empty.value = '';
        courseSelect.appendChild(empty);
        state.courses.forEach(course => {
            const option = make('option', '',
                (course.course_title || 'Academy course') + ' (v' + course.version_number + ')');
            option.value = course.publication_id;
            courseSelect.appendChild(option);
        });
        if (state.courses.some(course => course.publication_id === previousPublication)) {
            courseSelect.value = previousPublication;
        } else if (state.courses.length) {
            courseSelect.value = state.courses[0].publication_id;
        }

        selectOptions(byId('mentorship-learner'), state.learners, 'Choose a learner enrolled in this course');
        selectOptions(byId('mentorship-mentor'), state.candidates, 'Choose a mentor from this branch');
        byId('mentorship-propose-submit').disabled = state.busy ||
            !state.courses.length || !state.learners.length || !state.candidates.length;

        if (!state.admin.length) {
            host.appendChild(make('div', 'bm-p43a-card p-5 text-sm text-slate-600',
                'No mentorship assignments have been proposed in this branch.'));
            return;
        }
        state.admin.forEach(item => {
            const card = make('article', 'bm-p43a-card flex flex-wrap items-center justify-between gap-4 p-5');
            const details = make('div', 'min-w-0');
            details.appendChild(make('h3', 'text-sm font-extrabold text-slate-900',
                (item.learner_name || 'Learner') + ' → ' + (item.mentor_name || 'Mentor')));
            details.appendChild(make('p', 'mt-1 text-xs font-semibold text-indigo-700',
                item.course_title || 'Academy course'));
            details.appendChild(make('p', 'mt-1 text-xs capitalize text-slate-500',
                String(item.assignment_status).replace(/_/g, ' ') + ' · Proposed ' + fmt(item.proposed_at)));
            details.appendChild(make('p', 'mt-1 text-xs text-slate-500',
                item.has_current_eligibility ? 'Both people currently eligible in this branch' : 'Eligibility is no longer current'));
            card.appendChild(details);
            if (['proposed', 'mentor_accepted', 'active'].includes(item.assignment_status)) {
                card.appendChild(makeButton('End assignment',
                    'bm-p43a-button rounded-xl border border-slate-300 bg-white px-3 py-2 text-xs font-bold text-slate-700 hover:bg-slate-50',
                    () => managerEnd(item.assignment_id)));
            }
            host.appendChild(card);
        });
    }

    async function loadPage() {
        const [mine, mentored] = await Promise.all([
            rpc('list_my_discipleship_mentorships', { p_church_id: state.branchId }),
            rpc('list_my_discipleship_mentored_learners', { p_church_id: state.branchId })
        ]);
        state.mine = Array.isArray(mine) ? mine : [];
        state.mentored = Array.isArray(mentored) ? mentored : [];
        renderMine();
        renderMentored();

        const permission = await rpc('can_manage_my_discipleship_workspace', {
            p_organization_id: state.organizationId,
            p_church_id: state.branchId
        });
        state.canManage = permission?.can_manage_branch === true;
        if (state.canManage) {
            const [candidates, admin, courses] = await Promise.all([
                rpc('list_my_discipleship_mentor_candidates', { p_church_id: state.branchId }),
                rpc('list_my_discipleship_mentor_admin_workspace', { p_church_id: state.branchId }),
                rpc('list_my_discipleship_mentor_course_options', { p_church_id: state.branchId })
            ]);
            state.candidates = Array.isArray(candidates) ? candidates : [];
            state.admin = Array.isArray(admin?.assignments) ? admin.assignments : [];
            state.courses = Array.isArray(courses) ? courses : [];
        } else {
            state.candidates = [];
            state.learners = [];
            state.courses = [];
            state.admin = [];
        }
        renderManager();
        if (state.canManage && byId('mentorship-publication').value) {
            await loadLearnersForCourse(byId('mentorship-publication').value);
        }
    }

    async function action(successMessage, callback) {
        if (state.busy) return;
        busy(true);
        try {
            await callback();
            await loadPage();
            message(successMessage, 'success');
        } catch (error) {
            console.error('Mentorship action failed:', error);
            message(error?.message || 'The mentorship action could not be completed.', 'error');
        } finally {
            busy(false);
        }
    }

    function reasonPrompt(question) {
        const reason = window.prompt(question);
        if (reason === null) return null;
        if (reason.trim().length < 5) {
            message('Enter a reason of at least five characters.', 'warning');
            return null;
        }
        return reason.trim();
    }

    function accept(id) {
        return action('You accepted the proposal. Learner consent is still required.',
            () => rpc('accept_my_discipleship_mentorship', { p_assignment_id: id }));
    }

    function decline(id) {
        if (!window.confirm('Decline this mentorship proposal? No learner information will be shared.')) return;
        return action('The mentorship proposal was declined.',
            () => rpc('decline_my_discipleship_mentorship', { p_assignment_id: id }));
    }

    function grant(id, scopes) {
        return action('Your consent was recorded. The mentor can see only the agreed summaries.',
            () => rpc('grant_my_discipleship_mentorship_consent', { p_assignment_id: id, p_scopes: scopes }));
    }

    function revoke(id) {
        const reason = reasonPrompt('Why are you revoking mentorship consent?');
        if (!reason) return;
        return action('Consent was revoked and mentor access is closed.',
            () => rpc('revoke_my_discipleship_mentorship_consent', { p_assignment_id: id, p_reason: reason }));
    }

    function endOwn(id) {
        const reason = reasonPrompt('Why are you ending this mentorship?');
        if (!reason) return;
        return action('The mentorship was ended.',
            () => rpc('end_my_discipleship_mentorship', { p_assignment_id: id, p_reason: reason }));
    }

    function managerEnd(id) {
        const reason = reasonPrompt('Why is this branch mentorship assignment being ended?');
        if (!reason) return;
        return action('The branch mentorship assignment was ended.',
            () => rpc('end_my_discipleship_mentor_assignment', { p_assignment_id: id, p_reason: reason }));
    }

    function propose(event) {
        event.preventDefault();
        const learner = byId('mentorship-learner').value;
        const mentor = byId('mentorship-mentor').value;
        const reason = byId('mentorship-reason').value.trim();
        const publicationId = byId('mentorship-publication').value;
        if (!publicationId || !learner || !mentor || learner === mentor || reason.length < 10) {
            return message('Choose a course, an enrolled learner, a different branch mentor and enter an administrative reason of at least ten characters.', 'warning');
        }
        return action('Proposal sent for the selected course. Mentor acceptance and learner consent are required before sharing starts.',
            async () => {
                await rpc('propose_my_discipleship_mentorship', {
                    p_church_id: state.branchId,
                    p_publication_id: publicationId,
                    p_learner_user_id: learner,
                    p_mentor_user_id: mentor,
                    p_reason: reason
                });
                byId('mentorship-propose-form').reset();
            });
    }

    async function initialize() {
        if (!state.client?.auth) return message('BelieversMeet could not connect to the Academy. Refresh or sign in again.', 'error');
        try {
            const { data, error } = await state.client.auth.getUser();
            if (error) throw error;
            if (!data?.user) return window.location.replace('login.html');
            if (window.BelieversMeetBranchContextReady) await window.BelieversMeetBranchContextReady;
            const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
            if (!branch?.organization_id || !branch?.branch_id) throw new Error('Choose an approved branch from the shared workspace selector.');
            state.organizationId = branch.organization_id;
            state.branchId = branch.branch_id;
            state.branchName = branch.branch_name || 'Selected branch';
            byId('mentorship-branch-label').textContent = state.branchName;
            await loadPage();
        } catch (error) {
            console.error('Mentorship workspace initialization failed:', error);
            message(error?.message || 'The mentorship workspace could not be loaded.', 'error');
        }
    }

    byId('mentorship-propose-form').addEventListener('submit', propose);
    byId('mentorship-publication').addEventListener('change', () => {
        if (state.busy) return;
        loadLearnersForCourse(byId('mentorship-publication').value)
            .catch(error => message(error?.message || 'Course learners could not be loaded.', 'error'));
    });
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        void initialize();
    }

    window.addEventListener('bm:active-branch-changed', () => {
        const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
        if (!branch?.organization_id || !branch?.branch_id) return message('Choose an approved branch to view mentorship.', 'warning');
        state.organizationId = branch.organization_id;
        state.branchId = branch.branch_id;
        state.branchName = branch.branch_name || 'Selected branch';
        byId('mentorship-branch-label').textContent = state.branchName;
        if (!state.busy) void loadPage().catch(error => message(error?.message || 'Could not load the selected branch.', 'error'));
    });
})();
