'use strict';

(function () {
    const client = window.sbClient || window.supabaseClient;
    const state = {
        client,
        userId: null,
        organizationId: null,
        branchId: null,
        branchName: null,
        canManageCurriculum: false,
        canManageBranch: false,
        curricula: [],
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
        const host = byId('discipleship-admin-status');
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
        document.querySelectorAll('#discipleship-admin-dashboard button, #discipleship-admin-dashboard input, #discipleship-admin-dashboard textarea, #discipleship-admin-dashboard select')
            .forEach(control => { control.disabled = busy; });
        byId('discipleship-admin-refresh').disabled = busy;
    }

    function statusLabel(status) {
        return ({
            draft: 'Draft',
            active: 'Active',
            archived: 'Archived',
            published: 'Published'
        })[status] || status || 'Not prepared';
    }

    function statusBadge(status) {
        const badge = makeNode('span', 'inline-flex rounded-full px-2.5 py-1 text-[11px] font-extrabold');
        badge.textContent = statusLabel(status);
        badge.classList.add(...(status === 'active' || status === 'published'
            ? ['bg-emerald-100', 'text-emerald-800']
            : status === 'archived'
                ? ['bg-slate-100', 'text-slate-700']
                : ['bg-amber-100', 'text-amber-800']));
        return badge;
    }

    function renderStats() {
        let versionCount = 0;
        let publishedCount = 0;
        let activeEnrolments = 0;
        let completedEnrolments = 0;
        state.curricula.forEach(curriculum => {
            (curriculum.versions || []).forEach(version => {
                versionCount += 1;
                if (version.publication_status === 'published') publishedCount += 1;
                activeEnrolments += Number(version.active_enrolments) || 0;
                completedEnrolments += Number(version.completed_enrolments) || 0;
            });
        });

        const stats = [
            ['Curriculum templates', state.curricula.length],
            ['Course versions', versionCount],
            ['Published in this branch', publishedCount],
            ['Active / completed learners', activeEnrolments + ' / ' + completedEnrolments]
        ];
        const host = byId('discipleship-admin-stats');
        host.replaceChildren();
        stats.forEach(([label, value]) => {
            const card = makeNode('article', 'bm-p42-card p-4');
            card.appendChild(makeNode('p', 'text-xs font-bold uppercase tracking-wide text-slate-500', label));
            card.appendChild(makeNode('p', 'mt-2 text-2xl font-extrabold tabular-nums text-slate-900', value));
            host.appendChild(card);
        });
    }

    function renderVersion(curriculum, version) {
        const row = makeNode('article', 'rounded-2xl border border-slate-200 bg-slate-50 p-4');
        const head = makeNode('div', 'flex flex-wrap items-start justify-between gap-3');
        const title = makeNode('div', 'min-w-0');
        title.appendChild(makeNode('p', 'text-[11px] font-extrabold uppercase tracking-wide text-blue-700', 'Version ' + version.version_number));
        title.appendChild(makeNode('h4', 'mt-1 break-words font-extrabold text-slate-900', version.course_title));
        if (version.course_summary) title.appendChild(makeNode('p', 'mt-1 text-sm leading-6 text-slate-600', version.course_summary));
        head.append(title, statusBadge(version.publication_status));
        row.appendChild(head);

        const report = makeNode('div', 'mt-4 flex flex-wrap gap-x-4 gap-y-2 text-xs font-semibold text-slate-500');
        report.appendChild(makeNode('span', '', (Number(version.active_enrolments) || 0) + ' active'));
        report.appendChild(makeNode('span', '', (Number(version.completed_enrolments) || 0) + ' completed'));
        report.appendChild(makeNode('span', '', (Number(version.withdrawn_enrolments) || 0) + ' withdrawn'));
        report.appendChild(makeNode('span', '', (Number(version.unique_learners) || 0) + ' learners'));
        row.appendChild(report);

        const actions = makeNode('div', 'mt-4 flex flex-wrap gap-2');
        if (state.canManageBranch) {
            if (!version.publication_id || version.publication_status === 'archived') {
                actions.appendChild(makeButton('Prepare for this branch',
                    'bm-p42-button rounded-xl bg-blue-700 px-3 py-2 text-xs font-extrabold text-white hover:bg-blue-800',
                    () => runAction('create publication', 'create_my_discipleship_branch_publication', {
                        p_organization_id: state.organizationId,
                        p_church_id: state.branchId,
                        p_curriculum_id: curriculum.curriculum_id,
                        p_course_version_id: version.course_version_id
                    })));
            } else if (version.publication_status === 'draft') {
                actions.appendChild(makeButton('Publish to this branch',
                    'bm-p42-button rounded-xl bg-emerald-700 px-3 py-2 text-xs font-extrabold text-white hover:bg-emerald-800',
                    () => runAction('publish course', 'publish_my_discipleship_branch_course', {
                        p_organization_id: state.organizationId,
                        p_church_id: state.branchId,
                        p_publication_id: version.publication_id
                    })));
            } else if (version.publication_status === 'published') {
                actions.appendChild(makeButton('Archive branch offering',
                    'bm-p42-button rounded-xl border border-slate-300 bg-white px-3 py-2 text-xs font-extrabold text-slate-700 hover:bg-slate-100',
                    () => runAction('archive branch offering', 'archive_my_discipleship_branch_course', {
                        p_organization_id: state.organizationId,
                        p_church_id: state.branchId,
                        p_publication_id: version.publication_id
                    })));
            }
        }
        row.appendChild(actions);
        return row;
    }

    function renderCurricula() {
        const host = byId('discipleship-admin-curricula');
        host.replaceChildren();

        if (!state.curricula.length) {
            host.appendChild(makeNode('div', 'bm-p42-card col-span-full p-7 text-sm leading-6 text-slate-600',
                'No curriculum templates are available in this organization yet. An Organization Owner or Administrator can create the first draft.'));
            return;
        }

        state.curricula.forEach(curriculum => {
            const card = makeNode('article', 'bm-p42-card min-w-0 p-5 sm:p-6');
            const head = makeNode('div', 'flex flex-wrap items-start justify-between gap-3');
            const text = makeNode('div', 'min-w-0');
            text.appendChild(makeNode('h3', 'break-words text-lg font-extrabold text-slate-900', curriculum.title));
            if (curriculum.summary) text.appendChild(makeNode('p', 'mt-2 text-sm leading-6 text-slate-600', curriculum.summary));
            head.append(text, statusBadge(curriculum.curriculum_status));
            card.appendChild(head);

            const actions = makeNode('div', 'mt-4 flex flex-wrap gap-2');
            if (state.canManageCurriculum && curriculum.curriculum_status === 'draft' && (curriculum.versions || []).length) {
                actions.appendChild(makeButton('Activate curriculum',
                    'bm-p42-button rounded-xl bg-indigo-700 px-3 py-2 text-xs font-extrabold text-white hover:bg-indigo-800',
                    () => runAction('activate curriculum', 'activate_my_discipleship_curriculum', {
                        p_organization_id: state.organizationId,
                        p_curriculum_id: curriculum.curriculum_id
                    })));
            }
            if (state.canManageCurriculum && curriculum.curriculum_status !== 'archived') {
                actions.appendChild(makeButton('Archive curriculum',
                    'bm-p42-button rounded-xl border border-slate-300 bg-white px-3 py-2 text-xs font-extrabold text-slate-700 hover:bg-slate-100',
                    () => {
                        if (window.confirm('Archive this curriculum? New enrolments will stop, while existing learners keep access to their immutable course version.')) {
                            void runAction('archive curriculum', 'archive_my_discipleship_curriculum', {
                                p_organization_id: state.organizationId,
                                p_curriculum_id: curriculum.curriculum_id
                            });
                        }
                    }));
            }
            card.appendChild(actions);

            const versions = makeNode('div', 'mt-5 space-y-3');
            (curriculum.versions || []).forEach(version => versions.appendChild(renderVersion(curriculum, version)));
            if (!(curriculum.versions || []).length) {
                versions.appendChild(makeNode('p', 'rounded-xl border border-dashed border-slate-300 p-4 text-sm text-slate-500',
                    'No course versions have been authored for this curriculum yet.'));
            }
            card.appendChild(versions);
            host.appendChild(card);
        });
    }

    function populateVersionEditor() {
        const select = byId('version-curriculum');
        const eligible = state.curricula.filter(curriculum => curriculum.curriculum_status !== 'archived');
        select.replaceChildren();
        eligible.forEach(curriculum => {
            const option = document.createElement('option');
            option.value = curriculum.curriculum_id;
            option.textContent = curriculum.title;
            select.appendChild(option);
        });
        if (!eligible.length) {
            byId('version-editor').classList.add('hidden');
            return;
        }
        byId('version-editor').classList.remove('hidden');
        const current = eligible.find(curriculum => curriculum.curriculum_id === select.value) || eligible[0];
        select.value = current.curriculum_id;
        const latest = (current.versions || [])[0];
        if (latest && latest.content) {
            byId('version-course-title').value = latest.course_title || '';
            byId('version-course-summary').value = latest.course_summary || '';
            byId('version-content').value = JSON.stringify(latest.content, null, 2);
        } else {
            byId('version-course-title').value = current.title || '';
            byId('version-course-summary').value = current.summary || '';
            byId('version-content').value = JSON.stringify({ modules: [] }, null, 2);
        }
    }

    async function loadWorkspace() {
        const { data, error } = await state.client.rpc('list_my_discipleship_admin_workspace', {
            p_organization_id: state.organizationId,
            p_church_id: state.branchId
        });
        if (error) throw error;
        state.canManageCurriculum = data?.can_manage_curriculum === true;
        state.canManageBranch = data?.can_manage_branch === true;
        state.curricula = Array.isArray(data?.curricula) ? data.curricula : [];
        byId('curriculum-editor').classList.toggle('hidden', !state.canManageCurriculum);
        if (!state.canManageCurriculum) {
            byId('version-editor').classList.add('hidden');
        }
        renderStats();
        renderCurricula();
        if (state.canManageCurriculum) populateVersionEditor();
        byId('discipleship-admin-dashboard').classList.remove('hidden');
        setStatus('', 'info');
    }

    async function runAction(label, rpc, args) {
        if (state.busy) return;
        setBusy(true);
        try {
            const { data, error } = await state.client.rpc(rpc, args);
            if (error) throw error;
            setStatus('Successfully completed: ' + label + '.', 'success');
            await loadWorkspace();
        } catch (error) {
            console.error('Discipleship administration action failed:', error);
            setStatus(error?.message || ('Could not ' + label + '. Refresh and try again.'), 'error');
        } finally {
            setBusy(false);
        }
    }

    async function createCurriculum(event) {
        event.preventDefault();
        if (state.busy) return;
        let content;
        try {
            content = JSON.parse(byId('curriculum-content').value);
        } catch (_) {
            setStatus('Course content must be valid JSON before the curriculum can be saved.', 'error');
            return;
        }

        setBusy(true);
        try {
            const created = await state.client.rpc('create_my_discipleship_curriculum', {
                p_organization_id: state.organizationId,
                p_title: byId('curriculum-title').value.trim(),
                p_summary: byId('curriculum-summary').value.trim() || null
            });
            if (created.error) throw created.error;
            const curriculumId = created.data?.curriculum_id;
            if (!curriculumId) throw new Error('The curriculum was created but its identifier was not returned.');

            const version = await state.client.rpc('create_my_discipleship_course_version', {
                p_organization_id: state.organizationId,
                p_curriculum_id: curriculumId,
                p_course_title: byId('first-course-title').value.trim(),
                p_course_summary: byId('first-course-summary').value.trim() || null,
                p_content: content
            });
            if (version.error) throw version.error;
            byId('curriculum-create-form').reset();
            setStatus('Draft curriculum and its first immutable course version were created. Review the draft, then activate it when ready.', 'success');
            await loadWorkspace();
        } catch (error) {
            console.error('Curriculum creation failed:', error);
            setStatus(error?.message || 'The curriculum could not be created.', 'error');
            await loadWorkspace().catch(() => {});
        } finally {
            setBusy(false);
        }
    }

    async function createVersion(event) {
        event.preventDefault();
        if (state.busy) return;
        let content;
        try {
            content = JSON.parse(byId('version-content').value);
        } catch (_) {
            setStatus('Course content must be valid JSON before a new version can be saved.', 'error');
            return;
        }

        await runAction('new immutable course version', 'create_my_discipleship_course_version', {
            p_organization_id: state.organizationId,
            p_curriculum_id: byId('version-curriculum').value,
            p_course_title: byId('version-course-title').value.trim(),
            p_course_summary: byId('version-course-summary').value.trim() || null,
            p_content: content
        });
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
                throw new Error('Choose an active organization branch from the workspace selector before opening Academy Administration.');
            }

            state.organizationId = branch.organization_id;
            state.branchId = branch.branch_id;
            state.branchName = branch.branch_name || 'Selected branch';
            byId('discipleship-admin-branch').textContent = state.branchName;
            await loadWorkspace();
        } catch (error) {
            console.error('Discipleship Academy administration could not initialize:', error);
            setStatus(error?.message || 'You do not have permission to administer this Academy branch.', 'error');
        }
    }

    byId('curriculum-create-form').addEventListener('submit', createCurriculum);
    byId('course-version-form').addEventListener('submit', createVersion);
    byId('version-curriculum').addEventListener('change', populateVersionEditor);
    byId('discipleship-admin-refresh').addEventListener('click', async () => {
        if (state.busy) return;
        setBusy(true);
        try {
            await loadWorkspace();
            setStatus('The branch curriculum and learning report are up to date.', 'success');
        } catch (error) {
            setStatus(error?.message || 'Refresh failed.', 'error');
        } finally {
            setBusy(false);
        }
    });

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        void initialize();
    }

    window.addEventListener('bm:active-branch-changed', () => {
        const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
        if (!branch?.organization_id || !branch?.branch_id) return;
        state.organizationId = branch.organization_id;
        state.branchId = branch.branch_id;
        state.branchName = branch.branch_name || 'Selected branch';
        byId('discipleship-admin-branch').textContent = state.branchName;
        void loadWorkspace().catch(error => setStatus(error?.message || 'Could not load the selected branch.', 'error'));
    });
})();
