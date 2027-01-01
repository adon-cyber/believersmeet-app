'use strict';

(() => {
    const byId = id => document.getElementById(id);
    const state = {
        client: null,
        user: null,
        profile: null,
        branchId: null,
        branchName: null,
        catalogue: [],
        learning: [],
        course: null,
        returnView: 'catalogue',
        searchTimer: null,
        busy: false
    };

    function escapeHtml(value) {
        return String(value ?? '').replace(/[&<>"']/g, character => ({
            '&': '&amp;',
            '<': '&lt;',
            '>': '&gt;',
            '"': '&quot;',
            "'": '&#39;'
        })[character]);
    }

    function showMessage(message, kind = 'info') {
        const host = byId('academy-message');
        if (!host) return;
        host.textContent = String(message || '');
        host.className = 'mt-5 rounded-2xl border px-4 py-3 text-sm';
        if (kind === 'error') {
            host.classList.add('border-rose-200', 'bg-rose-50', 'text-rose-800');
        } else if (kind === 'success') {
            host.classList.add('border-emerald-200', 'bg-emerald-50', 'text-emerald-800');
        } else {
            host.classList.add('border-blue-200', 'bg-blue-50', 'text-blue-800');
        }
    }

    function clearMessage() {
        const host = byId('academy-message');
        if (!host) return;
        host.textContent = '';
        host.className = 'hidden mt-5 rounded-2xl border px-4 py-3 text-sm';
    }

    function setLoading(containerId, message) {
        const container = byId(containerId);
        if (container) {
            container.innerHTML = '<div class="col-span-full rounded-2xl border border-dashed border-slate-300 bg-slate-50 p-8 text-center text-sm text-slate-500">' +
                escapeHtml(message) + '</div>';
        }
    }

    function humanError(error, fallback) {
        const message = typeof error?.message === 'string' ? error.message : '';
        if (/active branch|branch|sign in|course|learning record|lesson/i.test(message)) return message;
        return fallback;
    }

    async function rpc(name, args) {
        const { data, error } = await state.client.rpc(name, args);
        if (error) throw error;
        return data;
    }

    function setView(view) {
        const isLearning = view === 'learning';
        const catalogue = byId('academy-catalogue-view');
        const learning = byId('academy-learning-view');
        const detail = byId('academy-course-detail');
        const catalogueTab = byId('academy-tab-catalogue');
        const learningTab = byId('academy-tab-learning');
        if (detail) detail.classList.add('hidden');
        if (catalogue) catalogue.classList.toggle('hidden', isLearning);
        if (learning) learning.classList.toggle('hidden', !isLearning);
        if (catalogueTab) catalogueTab.setAttribute('aria-selected', String(!isLearning));
        if (learningTab) learningTab.setAttribute('aria-selected', String(isLearning));
        state.returnView = view;
        state.course = null;
    }

    function updateStats() {
        const completed = state.learning.filter(item => item.enrolment_status === 'completed').length;
        const inProgress = state.learning.filter(item => item.enrolment_status === 'active').length;
        const available = state.catalogue.length;
        byId('academy-stat-available').textContent = String(available);
        byId('academy-stat-progress').textContent = String(inProgress);
        byId('academy-stat-completed').textContent = String(completed);
    }

    function renderCatalogue() {
        const host = byId('academy-course-grid');
        if (!host) return;

        if (!state.catalogue.length) {
            host.innerHTML = '<div class="col-span-full rounded-2xl border border-dashed border-slate-300 bg-slate-50 p-9 text-center">' +
                '<div class="mx-auto grid h-12 w-12 place-items-center rounded-2xl bg-blue-50 text-blue-700"><i class="fas fa-book-open"></i></div>' +
                '<h3 class="mt-3 font-extrabold text-slate-900">No published courses yet</h3>' +
                '<p class="mt-1 text-sm text-slate-500">When your church publishes a discipleship course for this branch, it will appear here.</p></div>';
            updateStats();
            return;
        }

        host.innerHTML = state.catalogue.map(course => {
            const enrolled = course.is_enrolled === true;
            const status = String(course.enrolment_status || '');
            const statusLabel = status === 'completed' ? 'Completed' :
                status === 'withdrawn' ? 'Withdrawn' :
                enrolled ? 'In progress' : 'Available';
            const statusClass = status === 'completed'
                ? 'bg-emerald-50 text-emerald-700'
                : status === 'withdrawn'
                    ? 'bg-slate-100 text-slate-600'
                    : enrolled
                        ? 'bg-amber-50 text-amber-700'
                        : 'bg-blue-50 text-blue-700';
            const lessonCount = Number(course.lesson_count || 0);
            const moduleCount = Number(course.module_count || 0);
            const duration = Number(course.estimated_minutes || 0);
            return `
                <article class="bm-academy-card flex flex-col p-5">
                    <div class="flex items-start justify-between gap-3">
                        <span class="grid h-11 w-11 shrink-0 place-items-center rounded-xl bg-indigo-50 text-indigo-700"><i class="fas fa-book-bible text-lg"></i></span>
                        <span class="rounded-full px-3 py-1 text-[11px] font-extrabold ${statusClass}">${escapeHtml(statusLabel)}</span>
                    </div>
                    <div class="mt-4 flex-1">
                        <p class="text-[10px] font-extrabold uppercase tracking-[.16em] text-slate-400">Course · Version ${escapeHtml(course.version_number)}</p>
                        <h3 class="mt-1 text-lg font-extrabold leading-snug text-slate-900">${escapeHtml(course.course_title)}</h3>
                        <p class="mt-2 text-sm leading-6 text-slate-600">${escapeHtml(course.course_summary || 'A guided learning course prepared by your church.')}</p>
                    </div>
                    <div class="mt-4 flex flex-wrap items-center gap-x-4 gap-y-2 border-t border-slate-100 pt-3 text-xs font-semibold text-slate-500">
                        <span><i class="fas fa-layer-group mr-1.5 text-blue-500"></i>${moduleCount} modules</span>
                        <span><i class="fas fa-list-check mr-1.5 text-blue-500"></i>${lessonCount} lessons</span>
                        ${duration ? `<span><i class="far fa-clock mr-1.5 text-blue-500"></i>${duration} min</span>` : ''}
                    </div>
                    <button type="button" data-open-course="${escapeHtml(course.publication_id)}" class="mt-4 inline-flex items-center justify-center gap-2 rounded-xl bg-blue-700 px-4 py-3 text-sm font-extrabold text-white hover:bg-blue-600 focus:outline-none focus:ring-4 focus:ring-blue-200">
                        ${status === 'completed' ? 'Review course' : enrolled ? 'Continue learning' : 'View course'}
                        <i class="fas fa-arrow-right"></i>
                    </button>
                </article>
            `;
        }).join('');
        updateStats();
    }

    function renderLearning() {
        const host = byId('academy-learning-grid');
        if (!host) return;

        if (!state.learning.length) {
            host.innerHTML = '<div class="col-span-full rounded-2xl border border-dashed border-slate-300 bg-slate-50 p-9 text-center">' +
                '<div class="mx-auto grid h-12 w-12 place-items-center rounded-2xl bg-emerald-50 text-emerald-700"><i class="fas fa-route"></i></div>' +
                '<h3 class="mt-3 font-extrabold text-slate-900">Your learning journey starts here</h3>' +
                '<p class="mt-1 text-sm text-slate-500">Explore the published courses and enrol in one when you are ready.</p>' +
                '<button type="button" data-go-catalogue class="mt-4 rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-bold text-white hover:bg-blue-600">Explore courses</button></div>';
            updateStats();
            return;
        }

        host.innerHTML = state.learning.map(item => {
            const status = String(item.enrolment_status || '');
            const percent = Math.max(0, Math.min(100, Number(item.progress_percent || 0)));
            const statusLabel = status === 'completed' ? 'Completed' :
                status === 'withdrawn' ? 'Withdrawn' : 'In progress';
            const statusClass = status === 'completed'
                ? 'bg-emerald-50 text-emerald-700'
                : status === 'withdrawn'
                    ? 'bg-slate-100 text-slate-600'
                    : 'bg-amber-50 text-amber-700';
            const canOpen = item.publication_status === 'published' || status === 'active' || status === 'completed';
            return `
                <article class="bm-academy-card flex flex-col p-5">
                    <div class="flex items-start justify-between gap-3">
                        <span class="grid h-10 w-10 place-items-center rounded-xl bg-blue-50 text-blue-700"><i class="fas fa-book-open"></i></span>
                        <span class="rounded-full px-3 py-1 text-[11px] font-extrabold ${statusClass}">${escapeHtml(statusLabel)}</span>
                    </div>
                    <div class="mt-4 flex-1">
                        <h3 class="text-lg font-extrabold leading-snug text-slate-900">${escapeHtml(item.course_title)}</h3>
                        <p class="mt-1 text-xs font-semibold text-slate-500">Version ${escapeHtml(item.version_number)} · ${Number(item.completed_lesson_count || 0)} of ${Number(item.lesson_count || 0)} lessons complete</p>
                        <div class="bm-academy-progress-track mt-3" role="progressbar" aria-label="Course progress" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${percent}">
                            <div class="bm-academy-progress-fill" style="width:${percent}%"></div>
                        </div>
                        <p class="mt-1.5 text-right text-xs font-extrabold text-slate-600">${percent}%</p>
                        <p class="mt-2 text-sm leading-6 text-slate-600">${escapeHtml(item.course_summary || 'Continue your church learning journey.')}</p>
                    </div>
                    <div class="mt-4 flex flex-wrap gap-2">
                        ${canOpen ? `<button type="button" data-open-course="${escapeHtml(item.publication_id)}" class="flex-1 rounded-xl bg-blue-700 px-4 py-3 text-sm font-extrabold text-white hover:bg-blue-600">${status === 'completed' ? 'Review course' : 'Open course'}</button>` : '<span class="text-xs text-slate-500">This course is archived and no longer available.</span>'}
                        ${status === 'active' ? `<button type="button" data-withdraw-enrolment="${escapeHtml(item.enrolment_id)}" class="rounded-xl border border-slate-200 px-3 py-3 text-xs font-bold text-slate-600 hover:bg-slate-50">Withdraw</button>` : ''}
                    </div>
                </article>
            `;
        }).join('');
        updateStats();
    }

    function renderCourse(course) {
        const host = byId('academy-detail-content');
        if (!host) return;
        const content = course.content && typeof course.content === 'object' ? course.content : {};
        const modules = Array.isArray(content.modules) ? content.modules : [];
        const progressRows = Array.isArray(course.progress) ? course.progress : [];
        const progressByLesson = new Map(progressRows.map(row => [String(row.lesson_key), row]));
        const enrolment = course.enrolment || null;
        const enrolmentStatus = String(enrolment?.status || '');
        const enrolled = Boolean(enrolment);
        const canTrack = enrolled && enrolmentStatus === 'active';
        const withdrawn = enrolmentStatus === 'withdrawn';
        const completed = enrolmentStatus === 'completed';
        const lessons = modules.flatMap(module => Array.isArray(module.lessons) ? module.lessons : []);
        const completedCount = lessons.filter(lesson => progressByLesson.get(String(lesson.id))?.status === 'completed').length;
        const progressPercent = lessons.length ? Math.floor(100 * completedCount / lessons.length) : 0;
        const objectives = Array.isArray(content.learning_objectives) ? content.learning_objectives : [];

        const moduleMarkup = modules.map((module, moduleIndex) => {
            const moduleLessons = Array.isArray(module.lessons) ? module.lessons : [];
            const lessonMarkup = moduleLessons.map((lesson, lessonIndex) => {
                const lessonId = String(lesson.id || '');
                const lessonProgress = progressByLesson.get(lessonId);
                const lessonStatus = String(lessonProgress?.status || '');
                const isComplete = lessonStatus === 'completed';
                const actionButton = canTrack
                    ? isComplete
                        ? '<span class="inline-flex items-center gap-2 rounded-full bg-emerald-50 px-3 py-1.5 text-xs font-extrabold text-emerald-700"><i class="fas fa-check-circle"></i> Completed</span>'
                        : `<button type="button" data-lesson-key="${escapeHtml(lessonId)}" data-progress-status="${lessonStatus === 'in_progress' ? 'completed' : 'in_progress'}" class="rounded-xl ${lessonStatus === 'in_progress' ? 'bg-emerald-700 hover:bg-emerald-600' : 'bg-blue-700 hover:bg-blue-600'} px-3 py-2 text-xs font-extrabold text-white">${lessonStatus === 'in_progress' ? 'Mark complete' : 'Start lesson'}</button>`
                    : isComplete
                        ? '<span class="inline-flex items-center gap-2 rounded-full bg-emerald-50 px-3 py-1.5 text-xs font-extrabold text-emerald-700"><i class="fas fa-check-circle"></i> Completed</span>'
                        : '';
                const references = Array.isArray(lesson.scripture_references) ? lesson.scripture_references : [];
                return `
                    <article class="bm-academy-lesson p-4">
                        <div class="flex flex-col sm:flex-row sm:items-start justify-between gap-3">
                            <div class="min-w-0">
                                <p class="text-[10px] font-extrabold uppercase tracking-[.16em] text-slate-400">Lesson ${moduleIndex + 1}.${lessonIndex + 1}</p>
                                <h4 class="mt-1 font-extrabold text-slate-900">${escapeHtml(lesson.title)}</h4>
                            </div>
                            <div class="shrink-0">${actionButton}</div>
                        </div>
                        ${lesson.summary ? `<p class="mt-3 text-sm font-semibold leading-6 text-slate-600">${escapeHtml(lesson.summary)}</p>` : ''}
                        ${lesson.body ? `<p class="bm-academy-lesson-body mt-2 text-sm leading-7 text-slate-700">${escapeHtml(lesson.body)}</p>` : ''}
                        ${references.length ? `<div class="mt-3 flex flex-wrap gap-2">${references.map(reference => `<span class="rounded-lg bg-indigo-50 px-2.5 py-1 text-xs font-bold text-indigo-700"><i class="fas fa-book-bible mr-1"></i>${escapeHtml(reference)}</span>`).join('')}</div>` : ''}
                    </article>
                `;
            }).join('');
            return `
                <section class="mt-5">
                    <div class="mb-3">
                        <p class="text-[10px] font-extrabold uppercase tracking-[.16em] text-blue-600">Module ${moduleIndex + 1}</p>
                        <h3 class="mt-1 text-lg font-extrabold text-slate-900">${escapeHtml(module.title)}</h3>
                        ${module.summary ? `<p class="mt-1 text-sm text-slate-600">${escapeHtml(module.summary)}</p>` : ''}
                    </div>
                    <div class="space-y-3">${lessonMarkup}</div>
                </section>
            `;
        }).join('');

        host.innerHTML = `
            <section class="rounded-2xl border border-slate-200 bg-gradient-to-br from-slate-50 to-blue-50/70 p-5 sm:p-7">
                <div class="flex flex-col lg:flex-row lg:items-start justify-between gap-5">
                    <div class="min-w-0">
                        <p class="text-[10px] font-extrabold uppercase tracking-[.18em] text-blue-700">Discipleship course · Version ${escapeHtml(course.version_number)}</p>
                        <h2 class="mt-2 text-2xl font-black tracking-tight text-slate-900">${escapeHtml(course.course_title)}</h2>
                        <p class="mt-2 max-w-3xl text-sm leading-6 text-slate-600">${escapeHtml(course.course_summary || 'A guided learning course prepared for your branch.')}</p>
                    </div>
                    <div class="flex shrink-0 flex-col gap-2 sm:flex-row">
                        ${!enrolled ? `<button type="button" data-enrol-course="${escapeHtml(course.publication_id)}" class="rounded-xl bg-blue-700 px-5 py-3 text-sm font-extrabold text-white hover:bg-blue-600">Enrol and begin</button>` : ''}
                        ${completed ? '<span class="rounded-xl bg-emerald-100 px-4 py-3 text-center text-sm font-extrabold text-emerald-800"><i class="fas fa-award mr-1.5"></i> Course completed</span>' : ''}
                        ${withdrawn ? '<span class="rounded-xl bg-slate-200 px-4 py-3 text-center text-sm font-extrabold text-slate-600">You withdrew from this course</span>' : ''}
                    </div>
                </div>
                ${enrolled ? `
                    <div class="mt-5 max-w-xl">
                        <div class="flex items-center justify-between text-xs font-bold text-slate-600"><span>Your progress</span><span>${completedCount} of ${lessons.length} lessons · ${progressPercent}%</span></div>
                        <div class="bm-academy-progress-track mt-2"><div class="bm-academy-progress-fill" style="width:${progressPercent}%"></div></div>
                    </div>
                ` : ''}
                ${objectives.length ? `<div class="mt-5 border-t border-blue-100 pt-4"><h3 class="text-xs font-extrabold uppercase tracking-wider text-slate-600">Learning objectives</h3><ul class="mt-2 grid gap-2 sm:grid-cols-2">${objectives.map(objective => `<li class="flex gap-2 text-sm text-slate-700"><i class="fas fa-check text-emerald-600 mt-1"></i><span>${escapeHtml(objective)}</span></li>`).join('')}</ul></div>` : ''}
            </section>
            <div class="mt-5 flex items-center justify-between gap-3">
                <h3 class="text-lg font-extrabold text-slate-900">Course lessons</h3>
                <span class="text-xs font-bold text-slate-500">${lessons.length} lessons</span>
            </div>
            ${moduleMarkup || '<p class="mt-3 text-sm text-slate-500">This course has no published lesson content yet.</p>'}
        `;
    }

    async function loadCatalogue(search) {
        setLoading('academy-course-grid', 'Loading courses for your active branch…');
        try {
            const data = await rpc('list_my_available_discipleship_courses', {
                p_church_id: state.branchId,
                p_search: search || null
            });
            state.catalogue = Array.isArray(data) ? data : [];
            renderCatalogue();
        } catch (error) {
            setLoading('academy-course-grid', 'Courses could not be loaded. Refresh the page or ask your church administrator for help.');
            showMessage(humanError(error, 'We could not load courses for this branch.'), 'error');
        }
    }

    async function loadLearning() {
        setLoading('academy-learning-grid', 'Loading your learning journey…');
        try {
            const data = await rpc('get_my_discipleship_learning', {
                p_church_id: state.branchId
            });
            state.learning = Array.isArray(data) ? data : [];
            renderLearning();
        } catch (error) {
            setLoading('academy-learning-grid', 'Your learning history could not be loaded. Refresh the page and try again.');
            showMessage(humanError(error, 'We could not load your learning journey.'), 'error');
        }
    }

    async function openCourse(publicationId, returnView) {
        if (!publicationId) return;
        clearMessage();
        state.returnView = returnView || state.returnView || 'catalogue';
        byId('academy-catalogue-view').classList.add('hidden');
        byId('academy-learning-view').classList.add('hidden');
        byId('academy-detail-content').innerHTML = '<div class="rounded-2xl border border-dashed border-slate-300 bg-slate-50 p-8 text-center text-sm text-slate-500">Opening course…</div>';
        byId('academy-course-detail').classList.remove('hidden');
        try {
            state.course = await rpc('get_my_discipleship_course', {
                p_publication_id: publicationId
            });
            renderCourse(state.course);
            byId('academy-course-detail').scrollIntoView({ behavior: 'smooth', block: 'start' });
        } catch (error) {
            byId('academy-detail-content').innerHTML = '<div class="rounded-2xl border border-amber-200 bg-amber-50 p-6 text-sm text-amber-900">This course is not available in your active branch, or your access has changed. Return to the course list and refresh.</div>';
            showMessage(humanError(error, 'This course is not available right now.'), 'error');
        }
    }

    async function refreshCurrentCourse() {
        if (!state.course?.publication_id) return;
        const publicationId = state.course.publication_id;
        const returnView = state.returnView;
        await Promise.all([loadCatalogue(byId('academy-search').value.trim()), loadLearning()]);
        await openCourse(publicationId, returnView);
    }

    async function enrol(publicationId, button) {
        if (state.busy) return;
        state.busy = true;
        if (button) button.disabled = true;
        clearMessage();
        try {
            const result = await rpc('enrol_myself_in_discipleship_course', {
                p_publication_id: publicationId
            });
            if (result?.status === 'already_withdrawn') {
                showMessage('You previously withdrew from this course. Contact your church learning coordinator if you need help rejoining.', 'info');
            } else if (result?.status === 'enrolled' || result?.status === 'already_enrolled') {
                showMessage(result.status === 'enrolled' ? 'You are enrolled. Your learning journey is ready.' : 'You are already enrolled in this course.', 'success');
            } else if (result?.status === 'already_completed') {
                showMessage('You have already completed this course.', 'success');
            }
            await Promise.all([loadCatalogue(byId('academy-search').value.trim()), loadLearning()]);
            await openCourse(publicationId, state.returnView);
        } catch (error) {
            showMessage(humanError(error, 'We could not enrol you in this course. Please try again.'), 'error');
            if (button) button.disabled = false;
        } finally {
            state.busy = false;
        }
    }

    async function updateLesson(lessonKey, progressStatus, button) {
        if (state.busy || !state.course?.enrolment?.id) return;
        state.busy = true;
        if (button) button.disabled = true;
        clearMessage();
        try {
            await rpc('record_my_discipleship_lesson_progress', {
                p_enrolment_id: state.course.enrolment.id,
                p_lesson_key: lessonKey,
                p_progress_status: progressStatus
            });
            await Promise.all([loadLearning(), loadCatalogue(byId('academy-search').value.trim())]);
            await openCourse(state.course.publication_id, state.returnView);
            showMessage(progressStatus === 'completed' ? 'Lesson marked complete. Your progress has been saved.' : 'Lesson started. Your progress has been saved.', 'success');
        } catch (error) {
            showMessage(humanError(error, 'We could not update this lesson. Please refresh and try again.'), 'error');
            if (button) button.disabled = false;
        } finally {
            state.busy = false;
        }
    }

    async function withdraw(enrolmentId, button) {
        if (state.busy || !enrolmentId) return;
        if (!window.confirm('Withdraw from this course? Your completed lesson history will remain recorded, but you will not be able to add further progress.')) return;
        state.busy = true;
        if (button) button.disabled = true;
        clearMessage();
        try {
            const result = await rpc('withdraw_my_discipleship_enrolment', {
                p_enrolment_id: enrolmentId
            });
            await Promise.all([loadLearning(), loadCatalogue(byId('academy-search').value.trim())]);
            setView('learning');
            showMessage(result?.status === 'withdrawn' ? 'You have withdrawn from this course.' : 'Your enrolment is already closed.', 'success');
        } catch (error) {
            showMessage(humanError(error, 'We could not withdraw from this course. Please try again.'), 'error');
            if (button) button.disabled = false;
        } finally {
            state.busy = false;
        }
    }

    function registerEvents() {
        byId('academy-tab-catalogue').addEventListener('click', () => {
            setView('catalogue');
            clearMessage();
        });
        byId('academy-tab-learning').addEventListener('click', () => {
            setView('learning');
            clearMessage();
            void loadLearning();
        });
        byId('academy-detail-back').addEventListener('click', () => {
            const target = state.returnView;
            state.course = null;
            byId('academy-course-detail').classList.add('hidden');
            setView(target);
        });
        byId('academy-search').addEventListener('input', () => {
            window.clearTimeout(state.searchTimer);
            state.searchTimer = window.setTimeout(() => {
                void loadCatalogue(byId('academy-search').value.trim());
            }, 250);
        });
        byId('academy-refresh-catalogue').addEventListener('click', () => {
            void loadCatalogue(byId('academy-search').value.trim());
            void loadLearning();
        });

        byId('academy-course-grid').addEventListener('click', event => {
            const button = event.target.closest('[data-open-course]');
            if (!button) return;
            openCourse(button.getAttribute('data-open-course'), 'catalogue');
        });
        byId('academy-learning-grid').addEventListener('click', event => {
            const openButton = event.target.closest('[data-open-course]');
            if (openButton) {
                openCourse(openButton.getAttribute('data-open-course'), 'learning');
                return;
            }
            const withdrawButton = event.target.closest('[data-withdraw-enrolment]');
            if (withdrawButton) {
                void withdraw(withdrawButton.getAttribute('data-withdraw-enrolment'), withdrawButton);
                return;
            }
            if (event.target.closest('[data-go-catalogue]')) {
                setView('catalogue');
            }
        });
        byId('academy-detail-content').addEventListener('click', event => {
            const enrolButton = event.target.closest('[data-enrol-course]');
            if (enrolButton) {
                void enrol(enrolButton.getAttribute('data-enrol-course'), enrolButton);
                return;
            }
            const progressButton = event.target.closest('[data-lesson-key]');
            if (progressButton) {
                void updateLesson(
                    progressButton.getAttribute('data-lesson-key'),
                    progressButton.getAttribute('data-progress-status'),
                    progressButton
                );
            }
        });
    }

    async function initialize() {
        let attempts = 0;
        while (!window.sbClient && attempts < 25) {
            await new Promise(resolve => window.setTimeout(resolve, 160));
            attempts += 1;
        }
        if (!window.sbClient) {
            showMessage('The BelieversMeet connection could not be initialized. Please refresh the page.', 'error');
            return;
        }
        state.client = window.sbClient;

        const authResult = await state.client.auth.getUser();
        if (authResult.error) throw authResult.error;
        if (!authResult.data?.user) {
            window.location.replace('login.html');
            return;
        }
        state.user = authResult.data.user;

        const profileResult = await state.client
            .from('profiles')
            .select('id, church_id, role, status, is_blocked, full_name, display_name')
            .eq('id', state.user.id)
            .maybeSingle();
        if (profileResult.error) throw profileResult.error;
        if (!profileResult.data || profileResult.data.status !== 'active' || profileResult.data.is_blocked === true) {
            showMessage('Your account is not currently eligible to use the Discipleship Academy. Please contact your church administrator.', 'error');
            return;
        }
        state.profile = profileResult.data;

        const branchContext = await (window.BelieversMeetBranchContextReady || Promise.resolve(null));
        if (branchContext) {
            const selected = branchContext.getSelectedBranch?.();
            state.branchId = branchContext.getSelectedBranchId?.() || null;
            state.branchName = selected?.branch_name || null;
        } else {
            state.branchId = state.profile.church_id || null;
            state.branchName = null;
        }

        if (!state.branchId) {
            showMessage('No active church branch is available to your account. Ask your church administrator to confirm your branch membership.', 'error');
            return;
        }

        byId('academy-branch-name').textContent = state.branchName || 'Your primary branch';
        registerEvents();
        await Promise.all([
            loadCatalogue(''),
            loadLearning()
        ]);
    }

    document.addEventListener('DOMContentLoaded', () => {
        initialize().catch(error => {
            console.error('Discipleship Academy initialization failed:', error);
            showMessage(humanError(error, 'The Discipleship Academy could not be opened. Please refresh and try again.'), 'error');
        });
    });
})();
