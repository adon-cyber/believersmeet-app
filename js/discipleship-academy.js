'use strict';

(function () {
    const client = window.sbClient || window.supabaseClient;
    const state = {
        client,
        userId: null,
        branchId: null,
        organizationId: null,
        courses: [],
        enrolments: [],
        currentEnrolment: null,
        busy: false
    };

    const byId = id => document.getElementById(id);
    const setText = (id, value) => {
        const node = byId(id);
        if (node) node.textContent = String(value ?? '');
    };

    function node(tag, className, value) {
        const element = document.createElement(tag);
        if (className) element.className = className;
        if (value !== undefined && value !== null) element.textContent = String(value);
        return element;
    }

    function makeButton(label, className, onClick) {
        const button = node('button', className, label);
        button.type = 'button';
        button.addEventListener('click', onClick);
        return button;
    }

    function setStatus(message, kind = 'info') {
        const host = byId('academy-status');
        if (!host) return;
        host.textContent = message;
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

    function formatDate(value) {
        if (!value) return '—';
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return '—';
        return new Intl.DateTimeFormat(undefined, {
            year: 'numeric', month: 'short', day: 'numeric'
        }).format(date);
    }

    function progressText(completed, total) {
        const done = Math.max(0, Number(completed) || 0);
        const all = Math.max(0, Number(total) || 0);
        return done + ' of ' + all + ' lessons complete';
    }

    function progressPercent(completed, total) {
        const all = Math.max(0, Number(total) || 0);
        const done = Math.max(0, Number(completed) || 0);
        return all ? Math.min(100, Math.round((done / all) * 100)) : 0;
    }

    function setBusy(busy) {
        state.busy = busy;
        const refresh = byId('academy-refresh');
        if (refresh) {
            refresh.disabled = busy;
            refresh.classList.toggle('opacity-60', busy);
        }
    }

    function switchTab(name) {
        const explore = name === 'explore';
        byId('academy-view-explore')?.classList.toggle('hidden', !explore);
        byId('academy-view-learning')?.classList.toggle('hidden', explore);
        byId('academy-tab-explore')?.setAttribute('aria-selected', String(explore));
        byId('academy-tab-learning')?.setAttribute('aria-selected', String(!explore));
    }

    function renderStats() {
        setText('academy-stat-available', state.courses.length);
        setText('academy-stat-active', state.enrolments.filter(item => item.enrolment_status === 'active').length);
        setText('academy-stat-completed', state.enrolments.filter(item => item.enrolment_status === 'completed').length);
        setText('academy-course-count', state.courses.length + ' ' + (state.courses.length === 1 ? 'course' : 'courses'));
    }

    function renderCourses() {
        const host = byId('academy-courses');
        host.replaceChildren();

        if (!state.courses.length) {
            host.appendChild(node('div', 'bm-academy-card col-span-full p-7 text-sm text-slate-600',
                'There are no published courses for this branch yet. Check back when your church adds a learning pathway.'));
            return;
        }

        state.courses.forEach(course => {
            const card = node('article', 'bm-academy-card flex min-w-0 flex-col p-5');
            const top = node('div', 'flex items-start justify-between gap-3');
            const titleArea = node('div', 'min-w-0');
            titleArea.appendChild(node('p', 'text-xs font-bold uppercase tracking-wide text-blue-700', course.curriculum_title || 'Discipleship course'));
            titleArea.appendChild(node('h3', 'mt-2 text-lg font-extrabold leading-snug text-slate-900', course.course_title || 'Course'));
            top.appendChild(titleArea);

            const status = course.my_enrolment_status;
            if (status) {
                const badge = node('span', 'shrink-0 rounded-full px-2.5 py-1 text-[11px] font-bold');
                badge.textContent = status === 'completed' ? 'Completed' : status === 'withdrawn' ? 'Withdrawn' : 'Enrolled';
                badge.classList.add(...(status === 'completed'
                    ? ['bg-emerald-100', 'text-emerald-800']
                    : status === 'withdrawn'
                        ? ['bg-slate-100', 'text-slate-700']
                        : ['bg-blue-100', 'text-blue-800']));
                top.appendChild(badge);
            }
            card.appendChild(top);

            card.appendChild(node('p', 'mt-3 min-h-12 text-sm leading-6 text-slate-600',
                course.course_summary || 'A learning course prepared by your church.'));

            const meta = node('div', 'mt-4 flex flex-wrap gap-x-4 gap-y-2 text-xs font-semibold text-slate-500');
            meta.appendChild(node('span', '', 'Version ' + (course.version_number || 1)));
            meta.appendChild(node('span', '', (course.module_count || 0) + ' modules'));
            meta.appendChild(node('span', '', (course.lesson_count || 0) + ' lessons'));
            card.appendChild(meta);

            if (status === 'active' || status === 'completed') {
                const progress = node('div', 'mt-5');
                progress.appendChild(node('div', 'mb-2 flex justify-between gap-2 text-xs font-semibold text-slate-600',
                    progressText(course.my_completed_lessons, course.my_total_lessons)));
                const track = node('div', 'bm-academy-progress');
                const bar = node('span');
                bar.style.width = progressPercent(course.my_completed_lessons, course.my_total_lessons) + '%';
                track.appendChild(bar);
                progress.appendChild(track);
                card.appendChild(progress);
            } else {
                card.appendChild(node('p', 'mt-5 text-xs text-slate-500',
                    'Enrol when you are ready. You can learn at your own pace.'));
            }

            const actionLabel = status === 'active' ? 'Continue learning'
                : status === 'completed' ? 'Review course'
                    : status === 'withdrawn' ? 'Start again' : 'Enrol in course';
            const action = makeButton(actionLabel,
                'bm-academy-focus mt-5 inline-flex w-full items-center justify-center gap-2 rounded-xl bg-blue-700 px-4 py-3 text-sm font-bold text-white transition hover:bg-blue-800 disabled:cursor-not-allowed disabled:opacity-60',
                () => handleCourseAction(course));
            card.appendChild(action);
            host.appendChild(card);
        });
    }

    function renderEnrolments() {
        const host = byId('academy-enrolments');
        host.replaceChildren();

        if (!state.enrolments.length) {
            host.appendChild(node('div', 'bm-academy-card col-span-full p-7 text-sm text-slate-600',
                'You have not enrolled in a course yet. Explore the published courses and choose a learning journey when you are ready.'));
            return;
        }

        state.enrolments.forEach(enrolment => {
            const card = node('article', 'bm-academy-card flex min-w-0 flex-col p-5');
            card.appendChild(node('h3', 'text-lg font-extrabold text-slate-900', enrolment.course_title || 'Course'));
            card.appendChild(node('p', 'mt-1 text-xs text-slate-500',
                'Version ' + (enrolment.version_number || 1) + ' · Enrolled ' + formatDate(enrolment.enrolled_at)));

            const status = enrolment.enrolment_status || 'active';
            const badge = node('span', 'mt-4 w-fit rounded-full px-3 py-1 text-xs font-bold');
            badge.textContent = status === 'completed' ? 'Completed'
                : status === 'withdrawn' ? 'Withdrawn' : 'In progress';
            badge.classList.add(...(status === 'completed'
                ? ['bg-emerald-100', 'text-emerald-800']
                : status === 'withdrawn'
                    ? ['bg-slate-100', 'text-slate-700']
                    : ['bg-blue-100', 'text-blue-800']));
            card.appendChild(badge);

            card.appendChild(node('p', 'mt-4 text-xs font-semibold text-slate-600',
                progressText(enrolment.completed_lessons, enrolment.total_lessons)));
            const track = node('div', 'bm-academy-progress mt-2');
            const bar = node('span');
            bar.style.width = progressPercent(enrolment.completed_lessons, enrolment.total_lessons) + '%';
            track.appendChild(bar);
            card.appendChild(track);

            card.appendChild(node('p', 'mt-4 text-xs text-slate-500',
                status === 'completed' ? 'Completed ' + formatDate(enrolment.completed_at)
                    : status === 'withdrawn' ? 'Withdrawn ' + formatDate(enrolment.withdrawn_at)
                        : 'Started ' + formatDate(enrolment.enrolled_at)));

            card.appendChild(makeButton(status === 'withdrawn' ? 'View learning record' : 'Open learning',
                'bm-academy-focus mt-5 inline-flex w-full items-center justify-center rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-bold text-slate-700 hover:bg-slate-50',
                () => openEnrolment(enrolment.enrolment_id)));
            host.appendChild(card);
        });
    }

    async function handleCourseAction(course) {
        if (state.busy) return;
        const existingId = course.my_enrolment_id;
        if (existingId && ['active', 'completed'].includes(course.my_enrolment_status)) {
            await openEnrolment(existingId);
            return;
        }

        setBusy(true);
        try {
            const { data, error } = await state.client.rpc('enrol_myself_in_discipleship_course', {
                p_publication_id: course.publication_id
            });
            if (error) throw error;
            if (!data?.enrolment_id) throw new Error('The course enrolment response was incomplete.');
            setStatus(data.status === 'already_completed'
                ? 'You have already completed this course. Your progress is available below.'
                : data.status === 'already_enrolled'
                    ? 'You are already enrolled in this course.'
                    : 'You are enrolled. Your learning journey is ready.', 'success');
            await loadAcademy(false);
            await openEnrolment(data.enrolment_id);
            switchTab('learning');
        } catch (error) {
            console.error('Discipleship course enrolment failed:', error);
            setStatus(error?.message || 'We could not enrol you in this course. Refresh and try again.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function openEnrolment(enrolmentId) {
        if (!enrolmentId) return;
        setBusy(true);
        try {
            const { data, error } = await state.client.rpc('get_my_discipleship_enrolment', {
                p_enrolment_id: enrolmentId
            });
            if (error) throw error;
            if (!data?.enrolment_id) throw new Error('This learning record is unavailable.');
            state.currentEnrolment = data;
            renderEnrolmentDetail(data);
            byId('academy-detail').classList.remove('hidden');
            byId('academy-detail').scrollIntoView({ behavior: 'smooth', block: 'start' });
        } catch (error) {
            console.error('Discipleship learning record could not be opened:', error);
            setStatus(error?.message || 'We could not open this learning record.', 'error');
        } finally {
            setBusy(false);
        }
    }

    function renderEnrolmentDetail(enrolment) {
        setText('academy-detail-eyebrow', (enrolment.curriculum_title || 'Discipleship course') + ' · Version ' + (enrolment.version_number || 1));
        setText('academy-detail-title', enrolment.course_title || 'Your course');
        setText('academy-detail-summary', enrolment.course_summary || '');
        setText('academy-detail-progress-label', progressText(enrolment.completed_lessons, enrolment.total_lessons));
        byId('academy-detail-progress-bar').style.width =
            progressPercent(enrolment.completed_lessons, enrolment.total_lessons) + '%';

        const withdrawn = enrolment.enrolment_status === 'withdrawn';
        const completed = enrolment.enrolment_status === 'completed';
        const withdrawButton = byId('academy-withdraw');
        withdrawButton.classList.toggle('hidden', withdrawn || completed);
        withdrawButton.disabled = false;
        withdrawButton.onclick = () => withdrawEnrolment(enrolment.enrolment_id);

        const host = byId('academy-detail-content');
        host.replaceChildren();

        if (withdrawn) {
            const note = node('div', 'rounded-2xl border border-slate-200 bg-slate-50 p-5');
            note.appendChild(node('h3', 'font-bold text-slate-900', 'This learning attempt was withdrawn'));
            note.appendChild(node('p', 'mt-2 text-sm leading-6 text-slate-600',
                'Your previous progress remains in your learning history. If the course is still published, you may start a new attempt from Explore courses.'));
            host.appendChild(note);
            return;
        }

        const content = enrolment.course_content;
        const modules = Array.isArray(content?.modules) ? content.modules : [];
        const completedKeys = new Set(
            (Array.isArray(enrolment.progress) ? enrolment.progress : [])
                .filter(item => item?.progress_status === 'completed')
                .map(item => item.lesson_key)
        );

        if (!modules.length) {
            host.appendChild(node('p', 'text-sm text-slate-600', 'Course lessons are not available yet.'));
            return;
        }

        modules.forEach((module, moduleIndex) => {
            const moduleCard = node('section', 'space-y-4');
            const heading = node('div', 'flex items-start gap-3 border-b border-slate-200 pb-3');
            const number = node('span', 'flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-blue-100 text-sm font-extrabold text-blue-800', moduleIndex + 1);
            const titleArea = node('div', 'min-w-0');
            titleArea.appendChild(node('h3', 'font-extrabold text-slate-900', module?.title || ('Module ' + (moduleIndex + 1))));
            titleArea.appendChild(node('p', 'mt-1 text-xs text-slate-500',
                (Array.isArray(module?.lessons) ? module.lessons.length : 0) + ' lessons'));
            heading.replaceChildren(number, titleArea);
            moduleCard.appendChild(heading);

            (Array.isArray(module?.lessons) ? module.lessons : []).forEach((lesson, lessonIndex) => {
                const lessonKey = lesson?.id;
                const isComplete = typeof lessonKey === 'string' && completedKeys.has(lessonKey);
                const lessonCard = node('article', 'bm-academy-lesson p-4' + (isComplete ? ' is-complete' : ''));
                const row = node('div', 'flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between');
                const lessonHeading = node('div', 'min-w-0');
                lessonHeading.appendChild(node('p', 'text-[11px] font-bold uppercase tracking-wide text-slate-500', 'Lesson ' + (lessonIndex + 1)));
                lessonHeading.appendChild(node('h4', 'mt-1 font-bold text-slate-900', lesson?.title || ('Lesson ' + (lessonIndex + 1))));
                if (typeof lesson?.body === 'string' && lesson.body.trim()) {
                    lessonHeading.appendChild(node('p', 'mt-3 whitespace-pre-wrap text-sm leading-7 text-slate-700', lesson.body));
                }
                row.appendChild(lessonHeading);

                const doneButton = makeButton(isComplete ? 'Completed' : 'Mark complete',
                    'bm-academy-focus inline-flex shrink-0 items-center justify-center gap-2 rounded-xl px-3 py-2 text-xs font-bold',
                    () => completeLesson(lessonKey));
                doneButton.disabled = isComplete || completed || !lessonKey;
                doneButton.classList.add(...(isComplete
                    ? ['bg-emerald-100', 'text-emerald-800']
                    : ['bg-blue-700', 'text-white', 'hover:bg-blue-800']));
                row.appendChild(doneButton);
                lessonCard.appendChild(row);
                moduleCard.appendChild(lessonCard);
            });
            host.appendChild(moduleCard);
        });

        if (completed) {
            host.appendChild(node('p', 'rounded-xl border border-emerald-200 bg-emerald-50 p-4 text-sm font-semibold text-emerald-800',
                'Course completed ' + formatDate(enrolment.completed_at) + '. You can review the lessons at any time.'));
        }
    }

    async function completeLesson(lessonKey) {
        const enrolment = state.currentEnrolment;
        if (!enrolment || state.busy || !lessonKey) return;
        setBusy(true);
        try {
            const { data, error } = await state.client.rpc('complete_my_discipleship_lesson', {
                p_enrolment_id: enrolment.enrolment_id,
                p_lesson_key: lessonKey
            });
            if (error) throw error;
            setStatus(data?.status === 'course_completed'
                ? 'Wonderful work. You have completed this course.'
                : data?.status === 'already_completed'
                    ? 'This lesson was already marked complete.'
                    : 'Lesson progress saved.', 'success');
            await loadAcademy(false);
            const refreshed = await state.client.rpc('get_my_discipleship_enrolment', {
                p_enrolment_id: enrolment.enrolment_id
            });
            if (refreshed.error) throw refreshed.error;
            state.currentEnrolment = refreshed.data;
            renderEnrolmentDetail(refreshed.data);
        } catch (error) {
            console.error('Discipleship lesson completion failed:', error);
            setStatus(error?.message || 'We could not save lesson progress. Refresh and try again.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function withdrawEnrolment(enrolmentId) {
        if (state.busy || !enrolmentId) return;
        const accepted = window.confirm('Withdraw from this course? Your existing progress will remain in your learning history.');
        if (!accepted) return;

        setBusy(true);
        try {
            const { data, error } = await state.client.rpc('withdraw_my_discipleship_enrolment', {
                p_enrolment_id: enrolmentId
            });
            if (error) throw error;
            setStatus(data?.status === 'already_withdrawn'
                ? 'This course was already withdrawn.'
                : 'You have withdrawn from this course. Your learning history has been kept.', 'success');
            await loadAcademy(false);
            await openEnrolment(enrolmentId);
            switchTab('learning');
        } catch (error) {
            console.error('Discipleship withdrawal failed:', error);
            setStatus(error?.message || 'We could not withdraw from this course. Refresh and try again.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function loadAcademy(showLoading = true) {
        if (!state.client || !state.userId || !state.branchId) {
            throw new Error('Your active branch context is not available. Choose an active branch and refresh.');
        }
        if (showLoading) {
            setStatus('Loading courses and your learning history…', 'info');
            byId('academy-courses').setAttribute('aria-busy', 'true');
            byId('academy-enrolments').setAttribute('aria-busy', 'true');
        }

        const [coursesResult, enrolmentsResult] = await Promise.all([
            state.client.rpc('list_my_discipleship_courses', { p_church_id: state.branchId }),
            state.client.rpc('get_my_discipleship_enrolments', { p_church_id: state.branchId })
        ]);
        if (coursesResult.error) throw coursesResult.error;
        if (enrolmentsResult.error) throw enrolmentsResult.error;

        state.courses = Array.isArray(coursesResult.data) ? coursesResult.data : [];
        state.enrolments = Array.isArray(enrolmentsResult.data) ? enrolmentsResult.data : [];
        renderStats();
        renderCourses();
        renderEnrolments();
        byId('academy-courses').removeAttribute('aria-busy');
        byId('academy-enrolments').removeAttribute('aria-busy');
        if (showLoading) setStatus('', 'info');
    }

    async function initialize() {
        if (!state.client?.auth) {
            setStatus('The learning workspace could not connect to BelieversMeet. Refresh the page or sign in again.', 'error');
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

            const { data: profile, error: profileError } = await state.client
                .from('profiles')
                .select('church_id,status,is_blocked')
                .eq('id', state.userId)
                .maybeSingle();
            if (profileError) throw profileError;
            if (!profile || profile.status !== 'active' || profile.is_blocked === true) {
                throw new Error('Your account is not currently eligible to access the learning workspace.');
            }

            if (window.BelieversMeetBranchContextReady) {
                await window.BelieversMeetBranchContextReady;
            }
            const branchContext = window.BelieversMeetBranchContext;
            const selectedBranch = branchContext?.getSelectedBranch?.() || null;
            state.organizationId = selectedBranch?.organization_id || null;
            state.branchId = selectedBranch?.branch_id || branchContext?.getSelectedBranchId?.() || profile.church_id || null;
            if (state.organizationId && state.branchId) {
                const access = await state.client.rpc('can_manage_my_discipleship_workspace', {
                    p_organization_id: state.organizationId,
                    p_church_id: state.branchId
                });
                if (!access.error && access.data?.can_manage === true) {
                    byId('academy-admin-link')?.classList.remove('hidden');
                }
            }
            if (!state.branchId) {
                throw new Error('Your account does not currently have an active church branch. Contact your church administrator for help.');
            }

            await loadAcademy(true);
        } catch (error) {
            console.error('Discipleship Academy could not initialize:', error);
            const message = /PGRST202|function .* does not exist|schema cache/i.test(String(error?.message || ''))
                ? 'The Discipleship Academy database foundation is not installed in this environment yet. This release requires the P4.0 and P4.1 migrations.'
                : error?.message || 'The Academy could not be loaded. Refresh and try again.';
            setStatus(message, 'warning');
            byId('academy-courses').replaceChildren(node('div', 'bm-academy-card col-span-full p-6 text-sm text-slate-600', message));
            byId('academy-enrolments').replaceChildren(node('div', 'bm-academy-card col-span-full p-6 text-sm text-slate-600', 'Your learning history is unavailable until the Academy is enabled for this environment.'));
        }
    }

    byId('academy-tab-explore')?.addEventListener('click', () => switchTab('explore'));
    byId('academy-tab-learning')?.addEventListener('click', () => switchTab('learning'));
    byId('academy-refresh')?.addEventListener('click', async () => {
        setBusy(true);
        try {
            await loadAcademy(true);
        } catch (error) {
            setStatus(error?.message || 'Refresh failed.', 'error');
        } finally {
            setBusy(false);
        }
    });
    byId('academy-close-detail')?.addEventListener('click', () => {
        byId('academy-detail').classList.add('hidden');
        state.currentEnrolment = null;
    });

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        void initialize();
    }

    window.addEventListener('bm:active-branch-changed', () => {
        if (!state.userId) return;
        const selectedBranch = window.BelieversMeetBranchContext?.getSelectedBranch?.() || null;
        state.branchId = selectedBranch?.branch_id || null;
        state.organizationId = selectedBranch?.organization_id || null;
        if (state.organizationId && state.branchId) {
            void state.client.rpc('can_manage_my_discipleship_workspace', {
                p_organization_id: state.organizationId,
                p_church_id: state.branchId
            }).then(({ data, error }) => {
                byId('academy-admin-link')?.classList.toggle('hidden', !!error || data?.can_manage !== true);
            }).catch(() => byId('academy-admin-link')?.classList.add('hidden'));
        } else {
            byId('academy-admin-link')?.classList.add('hidden');
        }
        void loadAcademy(true).catch(error =>
            setStatus(error?.message || 'The selected branch could not be loaded.', 'error')
        );
    });
})();
