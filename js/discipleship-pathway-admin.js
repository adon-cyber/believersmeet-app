'use strict';

(function () {
    const state = {
        client: window.sbClient || window.supabaseClient,
        userId: null,
        organizationId: null,
        branchId: null,
        branchName: 'Selected branch',
        courseOptions: [],
        pathwayRows: [],
        steps: [],
        canAuthor: false,
        busy: false
    };

    const byId = id => document.getElementById(id);

    function makeNode(tag, className, value) {
        const element = document.createElement(tag);
        if (className) element.className = className;
        if (value !== undefined && value !== null) element.textContent = String(value);
        return element;
    }

    function makeButton(label, className, onClick, disabled = false) {
        const button = makeNode('button', className, label);
        button.type = 'button';
        button.disabled = disabled;
        button.addEventListener('click', onClick);
        return button;
    }

    function setStatus(message, kind = 'info') {
        const host = byId('pathway-admin-status');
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
        byId('pathway-admin-refresh').disabled = busy;
        byId('pathway-save').disabled = busy || !state.canAuthor || state.steps.length < 2 || state.steps.length > 20;
        byId('pathway-add-course').disabled = busy || state.steps.length >= 20;
    }

    function renderSteps() {
        const host = byId('pathway-steps');
        host.replaceChildren();
        byId('pathway-step-count').textContent = state.steps.length + ' of 20 milestones';
        if (!state.steps.length) {
            host.appendChild(makeNode('li', 'rounded-xl border border-dashed border-slate-300 bg-white p-4 text-sm text-slate-500',
                'Add at least two course versions to build the pathway.'));
        } else {
            state.steps.forEach((step, index) => {
                const item = makeNode('li', 'flex flex-col gap-3 rounded-xl border border-slate-200 bg-white p-4 sm:flex-row sm:items-center');
                const number = makeNode('span', 'flex h-9 w-9 shrink-0 items-center justify-center rounded-full bg-indigo-50 text-sm font-extrabold text-indigo-800', index + 1);
                item.appendChild(number);
                const detail = makeNode('div', 'min-w-0 flex-1');
                detail.appendChild(makeNode('p', 'font-bold text-slate-900', step.course_title));
                detail.appendChild(makeNode('p', 'mt-1 text-xs text-slate-500',
                    (step.curriculum_title || 'Curriculum') + ' · Version ' + step.version_number));
                item.appendChild(detail);

                const controls = makeNode('div', 'flex flex-wrap gap-2');
                controls.appendChild(makeButton('Up', 'bm-p44-button rounded-lg border border-slate-300 px-3 py-2 text-xs font-bold text-slate-700 hover:bg-slate-50',
                    () => moveStep(index, -1), index === 0 || state.busy));
                controls.appendChild(makeButton('Down', 'bm-p44-button rounded-lg border border-slate-300 px-3 py-2 text-xs font-bold text-slate-700 hover:bg-slate-50',
                    () => moveStep(index, 1), index === state.steps.length - 1 || state.busy));
                controls.appendChild(makeButton('Remove', 'bm-p44-button rounded-lg border border-rose-200 px-3 py-2 text-xs font-bold text-rose-700 hover:bg-rose-50',
                    () => removeStep(index), state.busy));
                item.appendChild(controls);
                host.appendChild(item);
            });
        }
        byId('pathway-save').disabled = state.busy || !state.canAuthor || state.steps.length < 2 || state.steps.length > 20;
        byId('pathway-add-course').disabled = state.busy || state.steps.length >= 20;
    }

    function moveStep(index, direction) {
        const destination = index + direction;
        if (destination < 0 || destination >= state.steps.length) return;
        const current = state.steps[index];
        state.steps[index] = state.steps[destination];
        state.steps[destination] = current;
        renderSteps();
    }

    function removeStep(index) {
        state.steps.splice(index, 1);
        renderSteps();
    }

    function populateCourseOptions() {
        const select = byId('pathway-course-select');
        select.replaceChildren();
        select.appendChild(new Option('Choose an exact course version…', ''));
        state.courseOptions.forEach(course => {
            const label = course.curriculum_title + ' — ' + course.course_title + ' (v' + course.version_number + ')';
            const option = new Option(label, course.course_version_id);
            option.dataset.curriculumId = course.curriculum_id;
            select.appendChild(option);
        });
    }

    function populateExistingPathways() {
        const select = byId('pathway-existing');
        const selected = select.value;
        select.replaceChildren();
        select.appendChild(new Option('Create a new pathway', ''));
        const seen = new Set();
        state.pathwayRows.forEach(row => {
            if (seen.has(row.pathway_id)) return;
            seen.add(row.pathway_id);
            select.appendChild(new Option(row.pathway_title + ' (latest v' + row.version_number + ')', row.pathway_id));
        });
        if (selected && seen.has(selected)) select.value = selected;
    }

    function renderWorkspace() {
        const host = byId('pathway-admin-list');
        host.replaceChildren();
        if (!state.pathwayRows.length) {
            host.appendChild(makeNode('div', 'bm-p44-card col-span-full p-7 text-sm text-slate-600',
                'No pathway versions have been created for this organization yet. An organization Owner or Administrator can create the first version.'));
            populateExistingPathways();
            return;
        }

        state.pathwayRows.forEach(row => {
            const card = makeNode('article', 'bm-p44-card flex flex-col p-5');
            const header = makeNode('div', 'flex flex-wrap items-start justify-between gap-3');
            const title = makeNode('div', 'min-w-0');
            title.appendChild(makeNode('h3', 'text-lg font-extrabold text-slate-900', row.pathway_title || 'Pathway'));
            title.appendChild(makeNode('p', 'mt-1 text-xs text-slate-500', 'Version ' + row.version_number + ' · ' + row.milestone_count + ' milestones'));
            header.appendChild(title);
            const status = makeNode('span', 'rounded-full px-3 py-1 text-xs font-bold');
            const isPublished = row.publication_status === 'published';
            status.textContent = isPublished ? 'Published to this branch' : row.publication_status === 'archived' ? 'Archived' : 'Not published here';
            status.classList.add(...(isPublished ? ['bg-emerald-100', 'text-emerald-800']
                : row.publication_status === 'archived' ? ['bg-slate-100', 'text-slate-700']
                    : ['bg-amber-100', 'text-amber-800']));
            header.appendChild(status);
            card.appendChild(header);

            if (row.pathway_summary) card.appendChild(makeNode('p', 'mt-3 text-sm leading-6 text-slate-600', row.pathway_summary));
            card.appendChild(makeNode('p', 'mt-3 text-xs text-slate-500',
                row.published_at ? 'Published ' + new Date(row.published_at).toLocaleDateString() : 'Not yet published to this branch'));

            if (!isPublished) {
                card.appendChild(makeButton('Publish this version to selected branch',
                    'bm-p44-button mt-5 inline-flex items-center justify-center gap-2 rounded-xl bg-indigo-700 px-4 py-3 text-sm font-bold text-white hover:bg-indigo-800 disabled:opacity-60',
                    () => publishPathway(row), state.busy));
            } else {
                card.appendChild(makeNode('p', 'mt-5 rounded-xl bg-emerald-50 px-4 py-3 text-xs leading-5 text-emerald-900',
                    'This exact pathway version is published. A new version can be created without changing existing learners’ pathway history.'));
            }
            host.appendChild(card);
        });
        populateExistingPathways();
    }

    async function loadWorkspace() {
        if (!state.client || !state.userId || !state.organizationId || !state.branchId) {
            throw new Error('Select an active organization branch before opening pathway administration.');
        }
        setStatus('Loading pathway administration for ' + state.branchName + '…', 'info');

        const workspacePromise = state.client.rpc('list_my_discipleship_pathway_admin_workspace', {
            p_organization_id: state.organizationId,
            p_church_id: state.branchId
        });
        const coursePromise = state.client.rpc('list_my_discipleship_pathway_course_options', {
            p_organization_id: state.organizationId
        });

        const [workspaceResult, courseResult] = await Promise.all([workspacePromise, coursePromise]);
        if (workspaceResult.error) throw workspaceResult.error;

        state.pathwayRows = Array.isArray(workspaceResult.data) ? workspaceResult.data : [];
        state.canAuthor = !courseResult.error;
        state.courseOptions = state.canAuthor && Array.isArray(courseResult.data) ? courseResult.data : [];

        byId('pathway-authoring').classList.toggle('hidden', !state.canAuthor);
        if (state.canAuthor) populateCourseOptions();
        else {
            setStatus('You can publish pathways to this branch, but only an organization Owner or Administrator can create pathway definitions.', 'info');
        }

        renderWorkspace();
        renderSteps();
        if (!state.canAuthor) {
            byId('pathway-authoring').classList.add('hidden');
        }
        if (state.canAuthor) setStatus('', 'info');
    }

    async function publishPathway(row) {
        if (state.busy) return;
        state.busy = true;
        setBusy(true);
        try {
            const { data, error } = await state.client.rpc('publish_my_discipleship_pathway', {
                p_pathway_version_id: row.pathway_version_id,
                p_church_id: state.branchId
            });
            if (error) throw error;
            setStatus('Published "' + (data?.pathway_title || row.pathway_title) + '" to ' + state.branchName + '.', 'success');
            await loadWorkspace();
        } catch (error) {
            console.error('Pathway publication failed:', error);
            setStatus(error?.message || 'This pathway could not be published to the selected branch.', 'error');
        } finally {
            state.busy = false;
            setBusy(false);
        }
    }

    async function savePathway(event) {
        event.preventDefault();
        if (state.busy || !state.canAuthor) return;
        if (state.steps.length < 2 || state.steps.length > 20) {
            setStatus('A pathway must contain between 2 and 20 milestones.', 'warning');
            return;
        }
        state.busy = true;
        setBusy(true);
        try {
            const selectedPathwayId = byId('pathway-existing').value || null;
            const payload = state.steps.map(step => ({
                curriculum_id: step.curriculum_id,
                course_version_id: step.course_version_id,
                step_title: step.step_title || step.course_title
            }));
            const { data, error } = await state.client.rpc('create_my_discipleship_pathway_version', {
                p_organization_id: state.organizationId,
                p_pathway_id: selectedPathwayId,
                p_title: byId('pathway-title').value.trim(),
                p_summary: byId('pathway-summary').value.trim() || null,
                p_steps: payload
            });
            if (error) throw error;
            if (!data?.pathway_version_id) throw new Error('The pathway version was saved without a version identifier.');
            byId('pathway-create-form').reset();
            state.steps = [];
            renderSteps();
            setStatus('Saved immutable pathway version ' + data.version_number + ' with ' + data.milestone_count + ' ordered milestones. A branch manager can now publish it to this branch.', 'success');
            await loadWorkspace();
        } catch (error) {
            console.error('Pathway version creation failed:', error);
            setStatus(error?.message || 'The pathway version could not be saved.', 'error');
        } finally {
            state.busy = false;
            setBusy(false);
        }
    }

    function addSelectedCourse() {
        const select = byId('pathway-course-select');
        const selected = select.selectedOptions[0];
        if (!selected?.value) {
            setStatus('Choose an exact course version before adding a milestone.', 'warning');
            return;
        }
        if (state.steps.length >= 20) {
            setStatus('A pathway can contain at most 20 milestones.', 'warning');
            return;
        }
        if (state.steps.some(step => step.course_version_id === selected.value)) {
            setStatus('That exact course version is already in this pathway. Choose a different course version.', 'warning');
            return;
        }
        const course = state.courseOptions.find(item => item.course_version_id === selected.value);
        if (!course) return;
        state.steps.push({
            curriculum_id: course.curriculum_id,
            course_version_id: course.course_version_id,
            curriculum_title: course.curriculum_title,
            course_title: course.course_title,
            version_number: course.version_number,
            step_title: course.course_title
        });
        select.value = '';
        renderSteps();
        setStatus('Added "' + course.course_title + '" as milestone ' + state.steps.length + '. Use the arrow controls to set the learning order.', 'success');
    }

    async function initialize() {
        if (!state.client?.auth) {
            setStatus('BelieversMeet could not connect. Refresh or sign in again.', 'error');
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
            if (window.BelieversMeetBranchContextReady) await window.BelieversMeetBranchContextReady;
            const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.() || null;
            if (!branch?.organization_id || !branch?.branch_id) {
                throw new Error('Choose an active organization branch from the workspace selector first.');
            }
            state.organizationId = branch.organization_id;
            state.branchId = branch.branch_id;
            state.branchName = branch.branch_name || 'Selected branch';
            byId('pathway-admin-branch').textContent = state.branchName;
            await loadWorkspace();
        } catch (error) {
            console.error('Pathway administration could not initialize:', error);
            setStatus(error?.message || 'You do not have pathway administration access to this branch.', 'error');
            byId('pathway-admin-list').replaceChildren(makeNode('div', 'bm-p44-card col-span-full p-6 text-sm text-slate-600', error?.message || 'Pathway administration is unavailable.'));
        }
    }

    byId('pathway-create-form')?.addEventListener('submit', savePathway);
    byId('pathway-add-course')?.addEventListener('click', addSelectedCourse);
    byId('pathway-existing')?.addEventListener('change', () => {
        const selectedId = byId('pathway-existing').value;
        if (!selectedId) return;
        const latest = state.pathwayRows.find(item => item.pathway_id === selectedId);
        if (latest) byId('pathway-title').value = latest.pathway_title || '';
        if (latest) byId('pathway-summary').value = latest.pathway_summary || '';
    });
    byId('pathway-admin-refresh')?.addEventListener('click', async () => {
        if (state.busy) return;
        setBusy(true);
        try {
            await loadWorkspace();
            setStatus('The pathway versions and branch publication state are up to date.', 'success');
        } catch (error) {
            setStatus(error?.message || 'Refresh failed.', 'error');
        } finally {
            state.busy = false;
            setBusy(false);
        }
    });

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        void initialize();
    }

    window.addEventListener('bm:active-branch-changed', () => {
        if (!state.userId) return;
        const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.() || null;
        if (!branch?.organization_id || !branch?.branch_id) return;
        state.organizationId = branch.organization_id;
        state.branchId = branch.branch_id;
        state.branchName = branch.branch_name || 'Selected branch';
        byId('pathway-admin-branch').textContent = state.branchName;
        void loadWorkspace().catch(error => setStatus(error?.message || 'The selected branch could not be loaded.', 'error'));
    });
})();