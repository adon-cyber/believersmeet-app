'use strict';

(function () {
    const client = window.sbClient || window.supabaseClient;
    const state = {
        client,
        organizationId: null,
        branchId: null,
        branchName: '',
        assessments: [],
        courseVersions: [],
        definitions: [],
        cohortSummaries: [],
        currentAssessment: null,
        busy: false
    };

    const byId = id => document.getElementById(id);

    function node(tag, className, value) {
        const element = document.createElement(tag);
        if (className) element.className = className;
        if (value !== undefined && value !== null) element.textContent = String(value);
        return element;
    }

    function button(label, className, handler) {
        const element = node('button', className, label);
        element.type = 'button';
        element.addEventListener('click', handler);
        return element;
    }

    function status(message, kind = 'info') {
        const host = byId('assessment-status');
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

    function setBusy(value) {
        state.busy = value;
        document.querySelectorAll(
            '#assessment-create-form button, #assessment-create-form input, #assessment-create-form textarea, #assessment-create-form select, #assessment-refresh'
        ).forEach(control => { control.disabled = value; });
        byId('assessment-create-submit').disabled = value ||
            !state.courseVersions.some(item => item.has_assessment === false);
    }

    async function rpc(name, args) {
        const { data, error } = await state.client.rpc(name, args);
        if (error) throw error;
        return data;
    }

    function formatDate(value) {
        if (!value) return 'Not recorded';
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return 'Not recorded';
        return new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(date);
    }

    function renderAssessmentCatalogue() {
        const host = byId('assessment-catalogue');
        host.replaceChildren();

        if (!state.assessments.length) {
            host.appendChild(node('div', 'bm-p43b-card col-span-full p-6 text-sm leading-6 text-slate-600',
                'There are no assessments available for your enrolled courses in this branch yet.'));
            return;
        }

        state.assessments.forEach(item => {
            const card = node('article', 'bm-p43b-card flex min-w-0 flex-col p-5');
            card.appendChild(node('p', 'text-xs font-bold uppercase tracking-wide text-emerald-700', item.course_title || 'Academy course'));
            card.appendChild(node('h3', 'mt-1 text-lg font-extrabold text-slate-900', item.assessment_title || 'Knowledge check'));
            card.appendChild(node('p', 'mt-1 text-xs text-slate-500', 'Course version ' + item.version_number));
            if (item.instructions) card.appendChild(node('p', 'mt-3 text-sm leading-6 text-slate-600', item.instructions));

            const metrics = node('div', 'mt-4 grid grid-cols-2 gap-3');
            const attempts = node('div', 'rounded-xl bg-slate-50 p-3');
            attempts.appendChild(node('p', 'text-[11px] font-bold uppercase tracking-wide text-slate-500', 'Attempts remaining'));
            attempts.appendChild(node('p', 'mt-1 text-xl font-extrabold tabular-nums text-slate-900',
                Number(item.remaining_attempts) || 0));
            const pass = node('div', 'rounded-xl bg-slate-50 p-3');
            pass.appendChild(node('p', 'text-[11px] font-bold uppercase tracking-wide text-slate-500', 'Pass threshold'));
            pass.appendChild(node('p', 'mt-1 text-xl font-extrabold tabular-nums text-slate-900',
                (Number(item.pass_percentage) || 0) + '%'));
            metrics.append(attempts, pass);
            card.appendChild(metrics);

            card.appendChild(node('p', 'mt-3 text-xs text-slate-500',
                item.latest_score_percentage === null || item.latest_score_percentage === undefined
                    ? (Number(item.question_count) || 0) + ' questions · up to ' + item.max_attempts + ' attempts'
                    : 'Latest result: ' + item.latest_score_percentage + '% · ' +
                      (item.latest_passed ? 'Passed' : 'Not passed yet')));

            const inProgress = Boolean(item.in_progress_attempt_id);
            const canStart = inProgress || Number(item.remaining_attempts) > 0;
            card.appendChild(button(
                inProgress ? 'Continue assessment' : 'Start assessment',
                'bm-p43b-button mt-5 w-full rounded-xl bg-emerald-700 px-4 py-2.5 text-sm font-extrabold text-white hover:bg-emerald-800 disabled:cursor-not-allowed disabled:opacity-50',
                () => openAssessment(item.enrolment_id)
            ));
            const startButton = card.lastChild;
            startButton.disabled = !canStart || state.busy;
            if (!canStart) {
                card.appendChild(node('p', 'mt-2 text-xs text-slate-500', 'You have used all attempts for this assessment.'));
            }

            card.appendChild(button('View my attempt history',
                'bm-p43b-button mt-3 rounded-xl border border-slate-300 bg-white px-4 py-2 text-xs font-bold text-slate-700 hover:bg-slate-50',
                () => showHistory(item.enrolment_id, card)));
            host.appendChild(card);
        });
    }

    function renderQuestionForm(assessment, attempt) {
        const section = byId('assessment-active-section');
        const host = byId('assessment-active-content');
        host.replaceChildren();
        section.classList.remove('hidden');
        byId('assessment-active-title').textContent = assessment.assessment_title || 'Course assessment';

        const intro = node('div', 'bm-p43b-card mb-4 p-5');
        intro.appendChild(node('p', 'text-sm font-bold text-emerald-800',
            'Attempt ' + attempt.attempt_number + ' of ' + assessment.max_attempts));
        intro.appendChild(node('p', 'mt-2 text-sm leading-6 text-slate-600',
            assessment.instructions || 'Choose one answer for each question. Your responses are private to you.'));
        intro.appendChild(node('p', 'mt-2 text-xs text-slate-500',
            'Pass threshold: ' + assessment.pass_percentage + '%. The score is calculated on the server when you submit.'));
        host.appendChild(intro);

        const form = document.createElement('form');
        form.id = 'assessment-answer-form';
        form.className = 'space-y-4';

        (assessment.questions || []).forEach((question, index) => {
            const card = node('fieldset', 'bm-p43b-card p-5');
            const legend = node('legend', 'text-sm font-extrabold text-slate-900',
                (index + 1) + '. ' + (question.prompt || 'Question'));
            card.appendChild(legend);
            const options = node('div', 'mt-4 space-y-3');
            (question.options || []).forEach(option => {
                const label = node('label', 'flex cursor-pointer items-start gap-3 rounded-xl border border-slate-200 p-3 text-sm leading-5 text-slate-700 transition hover:border-emerald-300 hover:bg-emerald-50/40');
                const input = document.createElement('input');
                input.type = 'radio';
                input.name = 'question_' + question.question_key;
                input.value = option.option_key;
                input.required = true;
                input.className = 'mt-0.5 h-4 w-4 shrink-0';
                label.append(input, node('span', '', option.label || 'Option'));
                options.appendChild(label);
            });
            card.appendChild(options);
            form.appendChild(card);
        });

        const actions = node('div', 'flex flex-wrap items-center gap-3');
        const submit = document.createElement('button');
        submit.type = 'submit';
        submit.className = 'bm-p43b-button rounded-xl bg-emerald-700 px-5 py-3 text-sm font-extrabold text-white hover:bg-emerald-800 disabled:cursor-not-allowed disabled:opacity-50';
        submit.textContent = 'Submit assessment';
        actions.appendChild(submit);
        actions.appendChild(node('span', 'text-xs leading-5 text-slate-500',
            'Submission is final. Review each answer before submitting.'));
        form.appendChild(actions);
        form.addEventListener('submit', event => submitAssessment(event, assessment, attempt));
        host.appendChild(form);
        section.scrollIntoView({ behavior: 'smooth', block: 'start' });
    }

    async function openAssessment(enrolmentId) {
        if (state.busy || !enrolmentId) return;
        setBusy(true);
        try {
            const [assessment, attempt] = await Promise.all([
                rpc('get_my_discipleship_assessment', { p_enrolment_id: enrolmentId }),
                rpc('start_my_discipleship_assessment', { p_enrolment_id: enrolmentId })
            ]);
            state.currentAssessment = {
                assessment,
                attempt
            };
            renderQuestionForm(assessment, attempt);
            status(attempt.status === 'already_in_progress'
                ? 'Your in-progress attempt has been reopened.'
                : 'Assessment attempt started. Take your time and submit when every question is answered.', 'success');
        } catch (error) {
            console.error('Assessment could not open:', error);
            status(error?.message || 'This assessment could not be opened. Refresh and try again.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function submitAssessment(event, assessment, attempt) {
        event.preventDefault();
        if (state.busy) return;
        const form = event.currentTarget;
        const formData = new FormData(form);
        const answers = (assessment.questions || []).map(question => ({
            question_key: question.question_key,
            option_key: formData.get('question_' + question.question_key)
        }));

        if (answers.some(answer => !answer.option_key)) {
            status('Answer every question before submitting.', 'warning');
            return;
        }
        if (!window.confirm('Submit this assessment? Your submission cannot be changed after it is recorded.')) return;

        setBusy(true);
        try {
            const result = await rpc('submit_my_discipleship_assessment', {
                p_attempt_id: attempt.attempt_id,
                p_answers: answers
            });
            const passed = result.passed === true;
            const resultCard = node('div', 'bm-p43b-card mb-4 p-6');
            resultCard.appendChild(node('p', 'text-xs font-bold uppercase tracking-wide text-emerald-700', 'Assessment result'));
            resultCard.appendChild(node('h3', 'mt-2 text-3xl font-extrabold tabular-nums text-slate-900',
                (Number(result.score_percentage) || 0) + '%'));
            resultCard.appendChild(node('p', 'mt-2 text-sm font-semibold ' + (passed ? 'text-emerald-800' : 'text-amber-800'),
                passed ? 'You passed this course knowledge check.' : 'You did not reach the pass threshold on this attempt.'));
            resultCard.appendChild(node('p', 'mt-2 text-xs leading-5 text-slate-500',
                'Your course enrolment and lesson progress have not been changed by this assessment result.'));
            byId('assessment-active-content').replaceChildren(resultCard,
                button('Return to my assessments',
                    'bm-p43b-button rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-bold text-slate-700 hover:bg-slate-50',
                    async () => {
                        byId('assessment-active-section').classList.add('hidden');
                        state.currentAssessment = null;
                        await refresh();
                    }));
            status('Your assessment was submitted and the result was recorded.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Assessment submission failed:', error);
            status(error?.message || 'Your answers could not be submitted. Refresh and try again.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function showHistory(enrolmentId, card) {
        const existing = card.querySelector('[data-assessment-history]');
        if (existing) {
            existing.remove();
            return;
        }
        const host = node('div', 'mt-4 border-t border-slate-200 pt-4');
        host.dataset.assessmentHistory = 'true';
        host.appendChild(node('p', 'text-xs font-bold uppercase tracking-wide text-slate-500', 'Your attempts'));
        card.appendChild(host);
        try {
            const history = await rpc('list_my_discipleship_assessment_attempts', {
                p_enrolment_id: enrolmentId
            });
            if (!Array.isArray(history) || !history.length) {
                host.appendChild(node('p', 'mt-2 text-xs text-slate-500', 'No attempts recorded yet.'));
                return;
            }
            history.forEach(attempt => {
                const row = node('div', 'mt-3 flex flex-wrap items-center justify-between gap-3 rounded-xl bg-slate-50 p-3');
                const details = node('div', 'min-w-0');
                details.appendChild(node('p', 'text-sm font-bold text-slate-800',
                    'Attempt ' + attempt.attempt_number + ' · ' +
                    (attempt.score_percentage === null ? 'In progress' : attempt.score_percentage + '%')));
                details.appendChild(node('p', 'mt-1 text-xs text-slate-500',
                    attempt.passed === true ? 'Passed' : attempt.passed === false ? 'Not passed' : 'Not submitted'));
                row.appendChild(details);
                if (attempt.attempt_status === 'submitted') {
                    row.appendChild(button('Review my answers',
                        'bm-p43b-button rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-bold text-slate-700 hover:bg-slate-50',
                        () => reviewAttempt(attempt.attempt_id, host)));
                }
                host.appendChild(row);
            });
        } catch (error) {
            host.appendChild(node('p', 'mt-2 text-xs text-rose-700', error?.message || 'Your attempt history could not be loaded.'));
        }
    }

    async function reviewAttempt(attemptId, host) {
        try {
            const detail = await rpc('get_my_discipleship_assessment_attempt', {
                p_attempt_id: attemptId
            });
            const review = node('div', 'mt-3 space-y-3 rounded-xl border border-slate-200 bg-white p-4');
            review.appendChild(node('p', 'text-sm font-extrabold text-slate-900',
                'Your submitted answers · ' + detail.score_percentage + '%'));
            (detail.answers || []).forEach((answer, index) => {
                const line = node('div', 'rounded-lg bg-slate-50 p-3');
                line.appendChild(node('p', 'text-xs font-semibold text-slate-800',
                    (index + 1) + '. ' + answer.prompt));
                line.appendChild(node('p', 'mt-1 text-xs text-slate-600',
                    'Your answer: ' + (answer.selected_option_label || 'No answer recorded')));
                review.appendChild(line);
            });
            host.appendChild(review);
        } catch (error) {
            status(error?.message || 'Your answer review could not be loaded.', 'error');
        }
    }

    function renderAuthoring() {
        const section = byId('assessment-author-section');
        const courseSelect = byId('assessment-course-version');
        const host = byId('assessment-definition-list');
        section.classList.remove('hidden');
        courseSelect.replaceChildren();

        const available = state.courseVersions.filter(item => item.has_assessment === false);
        const placeholder = node('option', '', available.length
            ? 'Choose a course version without an assessment'
            : 'No course versions available for a new assessment');
        placeholder.value = '';
        courseSelect.appendChild(placeholder);

        available.forEach(course => {
            const option = node('option', '',
                course.curriculum_title + ' — ' + course.course_title + ' (v' + course.version_number + ')');
            option.value = course.course_version_id;
            courseSelect.appendChild(option);
        });

        byId('assessment-create-submit').disabled = state.busy || !available.length;

        host.replaceChildren();
        if (!state.definitions.length) {
            host.appendChild(node('div', 'bm-p43b-card p-5 text-sm text-slate-600',
                'No assessment definitions have been created for this organization yet.'));
        } else {
            state.definitions.forEach(definition => {
                const card = node('article', 'bm-p43b-card flex flex-wrap items-center justify-between gap-4 p-5');
                const details = node('div', 'min-w-0');
                details.appendChild(node('p', 'text-xs font-bold uppercase tracking-wide text-indigo-700',
                    definition.curriculum_title || 'Curriculum'));
                details.appendChild(node('h3', 'mt-1 text-base font-extrabold text-slate-900',
                    definition.assessment_title || 'Assessment'));
                details.appendChild(node('p', 'mt-1 text-xs text-slate-500',
                    (definition.course_title || 'Course') + ' · version ' + definition.version_number));
                details.appendChild(node('p', 'mt-1 text-xs text-slate-500',
                    definition.question_count + ' questions · pass ' + definition.pass_percentage +
                    '% · ' + definition.max_attempts + ' attempts maximum'));
                card.appendChild(details);
                card.appendChild(node('span', 'rounded-full bg-emerald-50 px-3 py-1 text-[11px] font-bold text-emerald-800',
                    'Immutable'));
                host.appendChild(card);
            });
        }
    }

    function renderCohortSummaries() {
        const section = byId('assessment-report-section');
        const host = byId('assessment-report-list');
        host.replaceChildren();
        if (!state.cohortSummaries.length) {
            section.classList.add('hidden');
            return;
        }
        section.classList.remove('hidden');

        state.cohortSummaries.forEach(summary => {
            const card = node('article', 'bm-p43b-card p-5');
            card.appendChild(node('p', 'text-xs font-bold uppercase tracking-wide text-indigo-700',
                summary.course_title || 'Academy course'));
            card.appendChild(node('h3', 'mt-1 text-base font-extrabold text-slate-900',
                summary.cohort_title || 'Learning cohort'));

            if (summary.suppressed) {
                card.appendChild(node('p', 'mt-4 rounded-xl bg-amber-50 px-3 py-2 text-sm leading-5 text-amber-900',
                    'Results are suppressed because this cohort has fewer than ' +
                    summary.minimum_eligible_learners + ' eligible learners.'));
            } else {
                const grid = node('div', 'mt-4 grid grid-cols-2 gap-3');
                [
                    ['Eligible learners', summary.eligible_learners],
                    ['Assessed learners', summary.assessed_learners],
                    ['Passed learners', summary.passed_learners],
                    ['Pass rate', summary.pass_rate_percentage === null ? '—' : summary.pass_rate_percentage + '%'],
                    ['Average score', summary.average_score_percentage === null ? '—' : summary.average_score_percentage + '%']
                ].forEach(([label, value]) => {
                    const metric = node('div', 'rounded-xl bg-slate-50 p-3');
                    metric.appendChild(node('p', 'text-[11px] font-bold uppercase tracking-wide text-slate-500', label));
                    metric.appendChild(node('p', 'mt-1 text-xl font-extrabold tabular-nums text-slate-900', value));
                    grid.appendChild(metric);
                });
                card.appendChild(grid);
            }
            card.appendChild(node('p', 'mt-4 text-xs leading-5 text-slate-500',
                'Aggregate results only. No learner names, individual scores or answer details are available.'));
            host.appendChild(card);
        });
    }

    async function loadManagerWorkspace() {
        try {
            const [courses, definitions] = await Promise.all([
                rpc('list_my_discipleship_assessment_course_versions', {
                    p_organization_id: state.organizationId
                }),
                rpc('list_my_discipleship_assessment_definitions', {
                    p_organization_id: state.organizationId
                })
            ]);
            state.courseVersions = Array.isArray(courses) ? courses : [];
            state.definitions = Array.isArray(definitions) ? definitions : [];
            renderAuthoring();
        } catch (error) {
            state.courseVersions = [];
            state.definitions = [];
            byId('assessment-author-section').classList.add('hidden');
            if (error?.code && error.code !== '42501') {
                console.warn('Assessment authoring workspace not available:', error.message);
            }
        }
    }

    async function loadCohortSummaries() {
        try {
            const summaries = await rpc('list_my_discipleship_cohort_assessment_summaries', {
                p_church_id: state.branchId
            });
            state.cohortSummaries = Array.isArray(summaries) ? summaries : [];
            renderCohortSummaries();
        } catch (error) {
            state.cohortSummaries = [];
            byId('assessment-report-section').classList.add('hidden');
            if (error?.code && error.code !== '42501') {
                console.warn('Assessment cohort summaries not available:', error.message);
            }
        }
    }

    async function loadPage() {
        const assessments = await rpc('list_my_discipleship_assessments', {
            p_church_id: state.branchId
        });
        state.assessments = Array.isArray(assessments) ? assessments : [];
        renderAssessmentCatalogue();
        await Promise.all([
            loadManagerWorkspace(),
            loadCohortSummaries()
        ]);
    }

    async function refresh() {
        if (state.busy) return;
        setBusy(true);
        try {
            await loadPage();
            status('', 'info');
        } catch (error) {
            console.error('Assessments could not refresh:', error);
            status(error?.message || 'Your assessments could not be refreshed.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function createDefinition(event) {
        event.preventDefault();
        if (state.busy) return;
        let questions;
        try {
            questions = JSON.parse(byId('assessment-questions').value);
        } catch {
            status('The question set must be valid JSON. Check the brackets, quotes and commas.', 'warning');
            return;
        }

        const courseVersionId = byId('assessment-course-version').value;
        const title = byId('assessment-title').value.trim();
        const instructions = byId('assessment-instructions').value.trim() || null;
        const pass = Number(byId('assessment-pass').value);
        const attempts = Number(byId('assessment-attempt-limit').value);

        if (!courseVersionId || !title || !Array.isArray(questions) ||
            !Number.isInteger(pass) || pass < 0 || pass > 100 ||
            !Number.isInteger(attempts) || attempts < 1 || attempts > 10) {
            status('Select a course version and enter a title, pass threshold and attempt limit in the supported ranges.', 'warning');
            return;
        }

        setBusy(true);
        try {
            await rpc('create_my_discipleship_assessment_definition', {
                p_organization_id: state.organizationId,
                p_course_version_id: courseVersionId,
                p_title: title,
                p_instructions: instructions,
                p_questions: questions,
                p_pass_percentage: pass,
                p_max_attempts: attempts
            });
            byId('assessment-create-form').reset();
            byId('assessment-pass').value = '70';
            byId('assessment-attempt-limit').value = '3';
            setQuestionExample();
            status('The assessment definition was created and locked to this immutable course version.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Assessment definition creation failed:', error);
            status(error?.message || 'The assessment definition could not be created.', 'error');
        } finally {
            setBusy(false);
        }
    }

    function setQuestionExample() {
        const sample = [
            {
                question_key: 'lesson_foundation',
                question_type: 'single_choice',
                prompt: 'Which statement best reflects the central teaching in this lesson?',
                options: [
                    { option_key: 'a', label: 'An answer based on the lesson content.' },
                    { option_key: 'b', label: 'An unrelated answer.' }
                ],
                correct_option_key: 'a'
            },
            {
                question_key: 'lesson_practice',
                question_type: 'true_false',
                prompt: 'A learner can review their own course progress.',
                options: [
                    { option_key: 'true', label: 'True' },
                    { option_key: 'false', label: 'False' }
                ],
                correct_option_key: 'true'
            }
        ];
        byId('assessment-questions').value = JSON.stringify(sample, null, 2);
    }

    function closeActive() {
        byId('assessment-active-section').classList.add('hidden');
        byId('assessment-active-content').replaceChildren();
        state.currentAssessment = null;
    }

    async function initialize() {
        if (!state.client?.auth) {
            status('BelieversMeet could not connect to the Academy. Refresh or sign in again.', 'error');
            return;
        }
        try {
            const { data, error } = await state.client.auth.getUser();
            if (error) throw error;
            if (!data?.user) {
                window.location.replace('login.html');
                return;
            }
            if (window.BelieversMeetBranchContextReady) await window.BelieversMeetBranchContextReady;
            const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
            if (!branch?.organization_id || !branch?.branch_id) {
                throw new Error('Choose an approved organization branch from the shared workspace selector.');
            }
            state.organizationId = branch.organization_id;
            state.branchId = branch.branch_id;
            state.branchName = branch.branch_name || 'Selected branch';
            byId('assessment-branch-label').textContent = state.branchName;
            await refresh();
        } catch (error) {
            console.error('Assessment workspace could not initialize:', error);
            status(error?.message || 'The assessment workspace could not be loaded.', 'error');
            byId('assessment-catalogue').replaceChildren(
                node('div', 'bm-p43b-card col-span-full p-6 text-sm text-slate-600',
                    'Assessments are unavailable until you are signed in and an approved branch is selected.')
            );
        }
    }

    byId('assessment-create-form').addEventListener('submit', createDefinition);
    byId('assessment-refresh').addEventListener('click', refresh);
    byId('assessment-close').addEventListener('click', closeActive);
    setQuestionExample();

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        void initialize();
    }

    window.addEventListener('bm:active-branch-changed', () => {
        const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
        if (!branch?.organization_id || !branch?.branch_id) {
            status('Choose an approved branch to view assessments.', 'warning');
            return;
        }
        state.organizationId = branch.organization_id;
        state.branchId = branch.branch_id;
        state.branchName = branch.branch_name || 'Selected branch';
        byId('assessment-branch-label').textContent = state.branchName;
        closeActive();
        void refresh();
    });
})();
