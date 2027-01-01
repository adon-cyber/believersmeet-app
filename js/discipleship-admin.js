'use strict';

(() => {
    const byId = id => document.getElementById(id);
    const state = {
        client: null,
        user: null,
        profile: null,
        options: { organizations: [], branches: [] },
        organizations: [],
        branches: [],
        curricula: [],
        publications: [],
        cohorts: [],
        selectedOrganizationId: null,
        selectedBranchId: null,
        selectedCurriculumId: null,
        selectedCohortId: null,
        cohortDetail: null,
        cohortCandidates: [],
        facilitatorOnly: false,
        facilitatorContextBranchId: null,
        branchContextName: null,
        busy: false
    };

    const EXAMPLE_CONTENT = {
        modules: [{
            id: 'module-1',
            title: 'Foundations',
            lessons: [{
                id: 'lesson-1',
                title: 'The Gospel',
                summary: 'An introduction to the good news.',
                body: 'Write the lesson teaching here in plain text.',
                scripture_references: ['John 3:16']
            }]
        }],
        learning_objectives: ['Understand the central message of the Gospel.']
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

    function message(text, kind = 'info') {
        const host = byId('admin-message');
        if (!host) return;
        host.textContent = String(text || '');
        host.className = 'mt-5 rounded-2xl border px-4 py-3 text-sm';
        if (kind === 'error') host.classList.add('border-rose-200', 'bg-rose-50', 'text-rose-800');
        else if (kind === 'success') host.classList.add('border-emerald-200', 'bg-emerald-50', 'text-emerald-800');
        else host.classList.add('border-blue-200', 'bg-blue-50', 'text-blue-800');
    }

    function clearMessage() {
        const host = byId('admin-message');
        if (!host) return;
        host.textContent = '';
        host.className = 'hidden mt-5 rounded-2xl border px-4 py-3 text-sm';
    }

    async function rpc(name, args) {
        const { data, error } = await state.client.rpc(name, args);
        if (error) throw error;
        return data;
    }

    function currentBranch() {
        return state.branches.find(item => item.branch_id === state.selectedBranchId) || null;
    }

    function setTab(tab) {
        const tabs = ['curriculum', 'branch', 'cohorts'];
        for (const name of tabs) {
            const active = name === tab;
            const panel = byId('admin-view-' + name);
            const button = byId('admin-tab-' + name);
            if (panel) panel.classList.toggle('hidden', !active);
            if (button) button.setAttribute('aria-selected', String(active));
        }
        if (tab === 'branch' && state.selectedBranchId) void loadBranch();
        if (tab === 'cohorts' && (state.selectedBranchId || state.facilitatorContextBranchId)) void loadCohorts();
    }

    function toggleTabs() {
        const hasOrganizations = state.organizations.length > 0;
        const hasBranches = state.branches.length > 0;
        byId('admin-tab-curriculum').classList.toggle('hidden', !hasOrganizations);
        byId('admin-tab-branch').classList.toggle('hidden', !hasBranches);
        byId('admin-tab-cohorts').classList.toggle('hidden', !hasBranches && !state.facilitatorOnly);
        byId('admin-view-curriculum').classList.toggle('hidden', !hasOrganizations);
        byId('admin-view-branch').classList.toggle('hidden', !hasBranches);
        byId('admin-view-cohorts').classList.toggle('hidden', !hasBranches && !state.facilitatorOnly);
        if (state.facilitatorOnly) {
            byId('admin-tab-curriculum').classList.add('hidden');
            byId('admin-tab-branch').classList.add('hidden');
            byId('admin-view-curriculum').classList.add('hidden');
            byId('admin-view-branch').classList.add('hidden');
            byId('admin-tab-cohorts').classList.remove('hidden');
            byId('admin-view-cohorts').classList.remove('hidden');
            setTab('cohorts');
        } else if (hasOrganizations) {
            setTab('curriculum');
        } else if (hasBranches) {
            setTab('branch');
        }
    }

    function renderOrganizations() {
        const select = byId('admin-organization');
        if (!select) return;
        select.innerHTML = state.organizations.map(org =>
            '<option value="' + escapeHtml(org.organization_id) + '">' + escapeHtml(org.organization_name) + '</option>'
        ).join('');
        if (state.selectedOrganizationId && state.organizations.some(org => org.organization_id === state.selectedOrganizationId)) {
            select.value = state.selectedOrganizationId;
        } else {
            state.selectedOrganizationId = state.organizations[0]?.organization_id || null;
            select.value = state.selectedOrganizationId || '';
        }
        byId('admin-org-label').textContent = state.organizations.length
            ? state.organizations.length + ' curriculum scope' + (state.organizations.length === 1 ? '' : 's')
            : 'Branch-scoped access';
    }

    function renderBranches() {
        const selectIds = ['admin-branch', 'admin-cohort-branch'];
        const label = byId('admin-branch-label');
        for (const id of selectIds) {
            const select = byId(id);
            if (!select) continue;
            select.innerHTML = state.branches.map(branch =>
                '<option value="' + escapeHtml(branch.branch_id) + '">' + escapeHtml(branch.branch_name) + '</option>'
            ).join('');
            if (state.selectedBranchId && state.branches.some(branch => branch.branch_id === state.selectedBranchId)) {
                select.value = state.selectedBranchId;
            } else {
                select.value = state.branches[0]?.branch_id || '';
            }
        }
        if (!state.selectedBranchId && state.branches[0]) state.selectedBranchId = state.branches[0].branch_id;
        if (label) {
            const branch = currentBranch();
            label.textContent = branch?.branch_name || state.branchContextName || 'Assigned cohort access';
        }
        renderBranchOptionLists();
    }

    function renderBranchOptionLists() {
        const branch = currentBranch();
        const curricula = Array.isArray(branch?.curricula) ? branch.curricula : [];
        const publicationCurriculum = byId('admin-publication-curriculum');
        if (publicationCurriculum) {
            publicationCurriculum.innerHTML = curricula.map(curriculum =>
                '<option value="' + escapeHtml(curriculum.curriculum_id) + '">' +
                    escapeHtml(curriculum.title) + ' · ' + escapeHtml(curriculum.versions?.length || 0) + ' versions' +
                '</option>'
            ).join('');
        }
        renderPublicationVersions();

        const group = byId('admin-cohort-group');
        if (group) {
            group.innerHTML = '<option value="">No Small Group link</option>' +
                (branch?.groups || []).map(item =>
                    '<option value="' + escapeHtml(item.id) + '">' + escapeHtml(item.name) + '</option>'
                ).join('');
        }

        const facilitators = byId('admin-facilitator-select');
        if (facilitators) {
            facilitators.innerHTML = (branch?.facilitators || []).map(item =>
                '<option value="' + escapeHtml(item.user_id) + '">' + escapeHtml(item.display_name) + '</option>'
            ).join('');
        }
    }

    function renderPublicationVersions() {
        const curriculumId = byId('admin-publication-curriculum')?.value;
        const branch = currentBranch();
        const curriculum = (branch?.curricula || []).find(item => item.curriculum_id === curriculumId);
        const versions = Array.isArray(curriculum?.versions) ? curriculum.versions : [];
        const select = byId('admin-publication-version');
        if (!select) return;
        select.innerHTML = versions.map(version =>
            '<option value="' + escapeHtml(version.course_version_id) + '">v' +
            escapeHtml(version.version_number) + ' · ' + escapeHtml(version.course_title) + '</option>'
        ).join('');
        if (!versions.length) {
            select.innerHTML = '<option value="">No active curriculum versions available</option>';
        }
    }

    function renderCurricula() {
        const host = byId('admin-curriculum-list');
        const count = byId('admin-curriculum-count');
        if (!host) return;
        count.textContent = state.curricula.length + ' curricula';
        if (!state.curricula.length) {
            host.innerHTML = '<div class="rounded-xl border border-dashed border-slate-300 bg-slate-50 p-6 text-center text-sm text-slate-500">No curriculum templates yet. Create the first one above.</div>';
            return;
        }
        host.innerHTML = state.curricula.map(curriculum => {
            const selected = curriculum.curriculum_id === state.selectedCurriculumId;
            const statusClass = curriculum.status === 'active' ? 'bg-emerald-50 text-emerald-700' :
                curriculum.status === 'archived' ? 'bg-slate-100 text-slate-600' : 'bg-amber-50 text-amber-700';
            return `
                <article class="bm-admin-card p-4 ${selected ? 'border-blue-400 bg-blue-50/40' : ''}">
                    <div class="flex items-start justify-between gap-3">
                        <div class="min-w-0">
                            <h4 class="font-extrabold text-slate-900">${escapeHtml(curriculum.title)}</h4>
                            <p class="mt-1 text-xs leading-5 text-slate-500">${escapeHtml(curriculum.summary || 'No summary provided.')}</p>
                        </div>
                        <span class="bm-admin-badge ${statusClass}">${escapeHtml(curriculum.status)}</span>
                    </div>
                    <div class="mt-3 flex flex-wrap items-center justify-between gap-2 border-t border-slate-100 pt-3">
                        <span class="text-xs font-bold text-slate-500">${Number(curriculum.versions?.length || 0)} immutable version(s)</span>
                        <div class="flex flex-wrap gap-2">
                            <button type="button" data-select-curriculum="${escapeHtml(curriculum.curriculum_id)}" class="bm-admin-btn bm-admin-secondary">${selected ? 'Selected' : 'Manage versions'}</button>
                            ${curriculum.status === 'draft' ? `<button type="button" data-curriculum-status="${escapeHtml(curriculum.curriculum_id)}" data-next-status="active" class="bm-admin-btn bm-admin-primary">Activate</button>` : ''}
                            ${curriculum.status === 'active' ? `<button type="button" data-curriculum-status="${escapeHtml(curriculum.curriculum_id)}" data-next-status="archived" class="bm-admin-btn bm-admin-danger">Archive</button>` : ''}
                        </div>
                    </div>
                    <div class="mt-3 space-y-1">
                        ${(curriculum.versions || []).map(version => `
                            <div class="flex items-center justify-between gap-2 rounded-lg bg-slate-50 px-3 py-2 text-xs">
                                <span class="font-semibold text-slate-700">v${escapeHtml(version.version_number)} · ${escapeHtml(version.course_title)}</span>
                                <span class="text-slate-400">${escapeHtml(new Date(version.created_at).toLocaleDateString())}</span>
                            </div>
                        `).join('')}
                    </div>
                </article>
            `;
        }).join('');
        const selected = state.curricula.find(item => item.curriculum_id === state.selectedCurriculumId);
        byId('admin-selected-curriculum').textContent = selected ? selected.title : 'Select a curriculum';
        byId('admin-create-version-form').querySelector('button[type="submit"]').disabled = !selected || selected.status === 'archived';
    }

    function renderPublications() {
        const host = byId('admin-publication-list');
        if (!host) return;
        byId('admin-publication-count').textContent = state.publications.length + ' publications';
        const published = state.publications.filter(item => item.publication_status === 'published');
        byId('admin-cohort-publication').innerHTML = published.map(item =>
            '<option value="' + escapeHtml(item.publication_id) + '">' +
            escapeHtml(item.course_title) + ' · v' + escapeHtml(item.version_number) +
            '</option>'
        ).join('');
        if (!state.publications.length) {
            host.innerHTML = '<div class="col-span-full rounded-xl border border-dashed border-slate-300 bg-slate-50 p-6 text-center text-sm text-slate-500">No branch publications yet. Choose an active curriculum version above and create a draft.</div>';
            return;
        }
        host.innerHTML = state.publications.map(item => {
            const statusClass = item.publication_status === 'published' ? 'bg-emerald-50 text-emerald-700' :
                item.publication_status === 'archived' ? 'bg-slate-100 text-slate-600' : 'bg-amber-50 text-amber-700';
            return `
                <article class="bm-admin-card p-4">
                    <div class="flex items-start justify-between gap-3">
                        <div><h4 class="font-extrabold text-slate-900">${escapeHtml(item.course_title)}</h4><p class="mt-1 text-xs text-slate-500">${escapeHtml(item.curriculum_title)} · version ${escapeHtml(item.version_number)}</p></div>
                        <span class="bm-admin-badge ${statusClass}">${escapeHtml(item.publication_status)}</span>
                    </div>
                    <p class="mt-2 text-sm leading-6 text-slate-600">${escapeHtml(item.course_summary || 'No course summary provided.')}</p>
                    <div class="mt-3 flex flex-wrap gap-2 border-t border-slate-100 pt-3">
                        ${item.publication_status === 'draft' ? `<button type="button" data-publish-course="${escapeHtml(item.publication_id)}" class="bm-admin-btn bm-admin-primary"><i class="fas fa-upload"></i>Publish</button>` : ''}
                        ${item.publication_status === 'published' ? `<button type="button" data-archive-course="${escapeHtml(item.publication_id)}" class="bm-admin-btn bm-admin-danger">Archive</button>` : ''}
                    </div>
                </article>
            `;
        }).join('');
    }

    function renderCohorts() {
        const host = byId('admin-cohort-list');
        if (!host) return;
        byId('admin-cohort-count').textContent = state.cohorts.length + ' cohorts';
        if (!state.cohorts.length) {
            host.innerHTML = '<div class="rounded-xl border border-dashed border-slate-300 bg-slate-50 p-6 text-center text-sm text-slate-500">No cohorts are available in this branch yet.</div>';
            return;
        }
        host.innerHTML = state.cohorts.map(cohort => {
            const statusClass = cohort.status === 'open' ? 'bg-emerald-50 text-emerald-700' :
                cohort.status === 'archived' ? 'bg-slate-100 text-slate-600' : 'bg-amber-50 text-amber-700';
            return `
                <article class="bm-admin-card p-4">
                    <div class="flex items-start justify-between gap-3">
                        <div><h4 class="font-extrabold text-slate-900">${escapeHtml(cohort.name)}</h4><p class="mt-1 text-xs text-slate-500">${escapeHtml(cohort.course_title)} · ${escapeHtml(cohort.version_number ? 'v' + cohort.version_number : '')}</p></div>
                        <span class="bm-admin-badge ${statusClass}">${escapeHtml(cohort.status)}</span>
                    </div>
                    <div class="mt-3 flex flex-wrap gap-3 text-xs font-semibold text-slate-500">
                        <span><i class="fas fa-users mr-1 text-blue-500"></i>${Number(cohort.active_learner_count || 0)} learners</span>
                        <span><i class="fas fa-user-tie mr-1 text-blue-500"></i>${Number(cohort.active_facilitator_count || 0)} facilitators</span>
                    </div>
                    <div class="mt-3 flex flex-wrap gap-2 border-t border-slate-100 pt-3">
                        <button type="button" data-open-cohort="${escapeHtml(cohort.cohort_id)}" class="bm-admin-btn bm-admin-secondary">Open roster</button>
                        ${canManageBranch() && cohort.status === 'draft' ? `<button type="button" data-cohort-status="${escapeHtml(cohort.cohort_id)}" data-next-status="open" class="bm-admin-btn bm-admin-primary">Open cohort</button>` : ''}
                        ${canManageBranch() && cohort.status === 'open' ? `<button type="button" data-cohort-status="${escapeHtml(cohort.cohort_id)}" data-next-status="closed" class="bm-admin-btn bm-admin-secondary">Close</button>` : ''}
                        ${canManageBranch() && cohort.status === 'closed' ? `<button type="button" data-cohort-status="${escapeHtml(cohort.cohort_id)}" data-next-status="archived" class="bm-admin-btn bm-admin-danger">Archive</button>` : ''}
                    </div>
                </article>
            `;
        }).join('');
    }

    function canManageBranch() {
        return !state.facilitatorOnly && Boolean(currentBranch());
    }

    async function loadCurricula() {
        if (!state.selectedOrganizationId) return;
        byId('admin-curriculum-list').textContent = 'Loading curriculum…';
        try {
            const data = await rpc('list_my_discipleship_curricula', {
                p_organization_id: state.selectedOrganizationId
            });
            state.curricula = Array.isArray(data) ? data : [];
            if (!state.curricula.some(item => item.curriculum_id === state.selectedCurriculumId)) {
                state.selectedCurriculumId = state.curricula[0]?.curriculum_id || null;
            }
            renderCurricula();
            renderBranchOptionLists();
        } catch (error) {
            byId('admin-curriculum-list').textContent = 'This account cannot manage curriculum in the selected organization.';
            message(error.message || 'Curriculum could not be loaded.', 'error');
        }
    }

    async function loadBranch() {
        if (!state.selectedBranchId || !canManageBranch()) return;
        try {
            const data = await rpc('list_my_branch_discipleship_courses', {
                p_church_id: state.selectedBranchId
            });
            state.publications = Array.isArray(data) ? data : [];
            renderPublications();
            await loadCohorts();
        } catch (error) {
            message(error.message || 'Branch courses could not be loaded.', 'error');
        }
    }

    async function loadCohorts() {
        const branchId = state.facilitatorOnly ? state.facilitatorContextBranchId : state.selectedBranchId;
        if (!branchId) return;
        try {
            const data = await rpc('list_my_discipleship_cohorts', { p_church_id: branchId });
            state.cohorts = Array.isArray(data) ? data : [];
            renderCohorts();
            if (state.selectedCohortId && !state.cohorts.some(item => item.cohort_id === state.selectedCohortId)) {
                state.selectedCohortId = null;
                state.cohortDetail = null;
                renderCohortDetail();
            }
        } catch (error) {
            state.cohorts = [];
            renderCohorts();
            message(error.message || 'Assigned cohorts could not be loaded.', 'error');
        }
    }

    async function loadBranchCandidates() {
        const branch = currentBranch();
        const curricula = Array.isArray(branch?.curricula) ? branch.curricula : [];
        const publicationCurriculum = byId('admin-publication-curriculum');
        if (publicationCurriculum) {
            publicationCurriculum.innerHTML = curricula.map(curriculum =>
                '<option value="' + escapeHtml(curriculum.curriculum_id) + '">' + escapeHtml(curriculum.title) + '</option>'
            ).join('');
        }
        renderPublicationVersions();
    }

    async function loadCohortDetail(cohortId) {
        state.selectedCohortId = cohortId;
        byId('admin-cohort-detail').innerHTML = '<p class="text-sm text-slate-500">Loading cohort roster…</p>';
        try {
            state.cohortDetail = await rpc('get_my_discipleship_cohort', { p_cohort_id: cohortId });
            if (canManageBranch()) {
                try {
                    const candidates = await rpc('list_my_branch_discipleship_enrolment_candidates', { p_cohort_id: cohortId });
                    state.cohortCandidates = Array.isArray(candidates) ? candidates : [];
                } catch (_) {
                    state.cohortCandidates = [];
                }
            } else {
                state.cohortCandidates = [];
            }
            renderCohortDetail();
        } catch (error) {
            state.cohortDetail = null;
            byId('admin-cohort-detail').innerHTML = '<div class="rounded-xl border border-rose-200 bg-rose-50 p-5 text-sm text-rose-800">You no longer have access to this cohort, or it is unavailable.</div>';
            message(error.message || 'Cohort details could not be loaded.', 'error');
        }
    }

    function renderCohortDetail() {
        const host = byId('admin-cohort-detail');
        const cohort = state.cohortDetail;
        if (!cohort) {
            host.innerHTML = '<div class="grid min-h-40 place-items-center text-center"><div><i class="fas fa-people-group text-2xl text-slate-300"></i><p class="mt-2 text-sm text-slate-500">Choose a cohort to view its facilitators and learners.</p></div></div>';
            return;
        }
        host.innerHTML = `
            <div class="flex flex-wrap items-start justify-between gap-3">
                <div><p class="text-[10px] font-extrabold uppercase tracking-[.16em] text-blue-700">Cohort roster</p><h3 class="mt-1 text-xl font-black text-slate-900">${escapeHtml(cohort.name)}</h3><p class="mt-1 text-xs text-slate-500">${escapeHtml(cohort.course_title)} · ${escapeHtml(cohort.status)}</p></div>
                <span class="bm-admin-badge">${(cohort.learners || []).length} learners</span>
            </div>
            ${canManageBranch() ? `
                <div class="mt-5 grid grid-cols-1 gap-3 rounded-xl border border-slate-200 bg-slate-50 p-4 md:grid-cols-2">
                    <form id="admin-assign-facilitator-form">
                        <label for="admin-facilitator-select" class="bm-admin-label">Assign branch facilitator</label>
                        <div class="flex gap-2"><select id="admin-facilitator-select" class="bm-admin-input min-w-0 flex-1">${(currentBranch()?.facilitators || []).map(item => `<option value="${escapeHtml(item.user_id)}">${escapeHtml(item.display_name)}</option>`).join('')}</select><button class="bm-admin-btn bm-admin-primary" type="submit">Assign</button></div>
                    </form>
                    <form id="admin-add-learner-form">
                        <label for="admin-cohort-candidate" class="bm-admin-label">Add existing course learner</label>
                        <div class="flex gap-2"><select id="admin-cohort-candidate" class="bm-admin-input min-w-0 flex-1">${state.cohortCandidates.map(item => `<option value="${escapeHtml(item.enrolment_id)}">${escapeHtml(item.display_name)} · ${escapeHtml(item.enrolment_status)}</option>`).join('')}</select><button class="bm-admin-btn bm-admin-primary" type="submit">Add</button></div>
                    </form>
                </div>
            ` : '<p class="mt-4 rounded-xl bg-blue-50 px-4 py-3 text-xs leading-5 text-blue-800">You are viewing this cohort because you are an assigned facilitator. Administrative changes remain with branch coordinators.</p>'}
            <div class="mt-5">
                <h4 class="text-sm font-extrabold text-slate-900">Facilitators</h4>
                <div class="mt-2 space-y-2">
                    ${(cohort.facilitators || []).map(item => `
                        <div class="flex items-center justify-between gap-3 rounded-lg border border-slate-100 px-3 py-2">
                            <span class="text-sm font-semibold text-slate-700">${escapeHtml(item.display_name)}</span>
                            ${canManageBranch() ? `<button type="button" data-revoke-facilitator="${escapeHtml(item.user_id)}" class="text-xs font-bold text-rose-700 hover:underline">Revoke</button>` : ''}
                        </div>
                    `).join('') || '<p class="text-sm text-slate-500">No active facilitators are assigned.</p>'}
                </div>
            </div>
            <div class="mt-5">
                <h4 class="text-sm font-extrabold text-slate-900">Learners and progress</h4>
                <div class="mt-2 space-y-3">
                    ${(cohort.learners || []).map(item => {
                        const percent = Math.max(0, Math.min(100, Number(item.progress_percent || 0)));
                        return `
                            <div class="rounded-xl border border-slate-100 p-3">
                                <div class="flex flex-wrap items-center justify-between gap-2"><div><p class="text-sm font-bold text-slate-800">${escapeHtml(item.display_name)}</p><p class="text-[11px] text-slate-500">${escapeHtml(item.enrolment_status)} · ${Number(item.completed_lesson_count || 0)} of ${Number(item.lesson_count || 0)} lessons</p></div><span class="text-xs font-extrabold text-slate-600">${percent}%</span></div>
                                <div class="bm-admin-progress mt-2"><span style="width:${percent}%"></span></div>
                                ${canManageBranch() ? `<div class="mt-2 text-right"><button type="button" data-remove-learner="${escapeHtml(item.enrolment_id)}" class="text-xs font-bold text-rose-700 hover:underline">Remove from cohort</button></div>` : ''}
                            </div>
                        `;
                    }).join('') || '<p class="text-sm text-slate-500">No learners have been added to this cohort yet.</p>'}
                </div>
            </div>
        `;
    }

    async function createCurriculum(event) {
        event.preventDefault();
        if (!state.selectedOrganizationId || state.busy) return;
        state.busy = true;
        try {
            const result = await rpc('create_my_discipleship_curriculum', {
                p_organization_id: state.selectedOrganizationId,
                p_title: byId('admin-curriculum-title').value.trim(),
                p_summary: byId('admin-curriculum-summary').value.trim() || null
            });
            state.selectedCurriculumId = result.curriculum_id;
            byId('admin-create-curriculum-form').reset();
            await loadCurricula();
            message('Curriculum created as a draft. Add a course version and activate it when ready.', 'success');
        } catch (error) {
            message(error.message || 'Curriculum could not be created.', 'error');
        } finally {
            state.busy = false;
        }
    }

    async function createCourseVersion(event) {
        event.preventDefault();
        if (!state.selectedCurriculumId || state.busy) return;
        state.busy = true;
        try {
            let content;
            try {
                content = JSON.parse(byId('admin-course-content').value);
            } catch (_) {
                throw new Error('Course content must be valid JSON.');
            }
            const result = await rpc('create_my_discipleship_course_version', {
                p_curriculum_id: state.selectedCurriculumId,
                p_course_title: byId('admin-course-title').value.trim(),
                p_course_summary: byId('admin-course-summary').value.trim() || null,
                p_content: content
            });
            byId('admin-course-title').value = '';
            byId('admin-course-summary').value = '';
            await loadCurricula();
            message('Immutable course version v' + result.version_number + ' created.', 'success');
        } catch (error) {
            message(error.message || 'Course version could not be created.', 'error');
        } finally {
            state.busy = false;
        }
    }

    async function createPublication(event) {
        event.preventDefault();
        if (!state.selectedBranchId || state.busy) return;
        state.busy = true;
        try {
            const result = await rpc('create_my_discipleship_branch_publication', {
                p_church_id: state.selectedBranchId,
                p_curriculum_id: byId('admin-publication-curriculum').value,
                p_course_version_id: byId('admin-publication-version').value
            });
            await loadBranch();
            message('Draft course publication created for this branch.', 'success');
        } catch (error) {
            message(error.message || 'Branch publication could not be created.', 'error');
        } finally {
            state.busy = false;
        }
    }

    async function createCohort(event) {
        event.preventDefault();
        if (!state.selectedBranchId || state.busy) return;
        state.busy = true;
        try {
            const result = await rpc('create_my_discipleship_cohort', {
                p_publication_id: byId('admin-cohort-publication').value,
                p_name: byId('admin-cohort-name').value.trim(),
                p_description: byId('admin-cohort-description').value.trim() || null,
                p_group_id: byId('admin-cohort-group').value || null,
                p_starts_at: byId('admin-cohort-start').value ? new Date(byId('admin-cohort-start').value).toISOString() : null,
                p_ends_at: byId('admin-cohort-end').value ? new Date(byId('admin-cohort-end').value).toISOString() : null
            });
            byId('admin-create-cohort-form').reset();
            renderBranchOptionLists();
            await loadCohorts();
            message('Draft cohort created. Assign facilitators before opening it.', 'success');
        } catch (error) {
            message(error.message || 'Cohort could not be created.', 'error');
        } finally {
            state.busy = false;
        }
    }

    async function handleAction(button, action, args, success) {
        if (state.busy) return;
        state.busy = true;
        button.disabled = true;
        try {
            const result = await rpc(action, args);
            if (result?.status === 'already_published') {
                message('This course is already published.', 'info');
            } else if (result?.status === 'already_archived') {
                message('This course is already archived.', 'info');
            } else {
                message(success, 'success');
            }
            await Promise.all([
                loadCurriculaIfVisible(),
                state.selectedBranchId && canManageBranch() ? loadBranch() : loadCohorts()
            ]);
            if (state.selectedCohortId) await loadCohortDetail(state.selectedCohortId);
        } catch (error) {
            message(error.message || 'The requested action could not be completed.', 'error');
            button.disabled = false;
        } finally {
            state.busy = false;
        }
    }

    async function loadCurriculaIfVisible() {
        if (state.selectedOrganizationId && state.organizations.length) await loadCurricula();
    }

    function bindEvents() {
        for (const tab of ['curriculum', 'branch', 'cohorts']) {
            byId('admin-tab-' + tab).addEventListener('click', () => setTab(tab));
        }
        byId('admin-organization').addEventListener('change', async event => {
            state.selectedOrganizationId = event.target.value;
            state.selectedCurriculumId = null;
            await loadCurricula();
        });
        byId('admin-branch').addEventListener('change', async event => {
            state.selectedBranchId = event.target.value;
            byId('admin-branch-label').textContent = currentBranch()?.branch_name || '';
            await loadBranch();
            renderBranchOptionLists();
        });
        byId('admin-cohort-branch').addEventListener('change', async event => {
            state.selectedBranchId = event.target.value;
            await loadCohorts();
        });
        byId('admin-publication-curriculum').addEventListener('change', renderPublicationVersions);
        byId('admin-refresh-curriculum').addEventListener('click', () => void loadCurricula());
        byId('admin-refresh-branch').addEventListener('click', () => void loadBranch());
        byId('admin-refresh-cohorts').addEventListener('click', () => void loadCohorts());
        byId('admin-load-course-template').addEventListener('click', () => {
            byId('admin-course-content').value = JSON.stringify(EXAMPLE_CONTENT, null, 2);
        });
        byId('admin-create-curriculum-form').addEventListener('submit', createCurriculum);
        byId('admin-create-version-form').addEventListener('submit', createCourseVersion);
        byId('admin-create-publication-form').addEventListener('submit', createPublication);
        byId('admin-create-cohort-form').addEventListener('submit', createCohort);

        byId('admin-curriculum-list').addEventListener('click', event => {
            const select = event.target.closest('[data-select-curriculum]');
            if (select) {
                state.selectedCurriculumId = select.getAttribute('data-select-curriculum');
                renderCurricula();
                return;
            }
            const statusButton = event.target.closest('[data-curriculum-status]');
            if (statusButton) {
                const status = statusButton.getAttribute('data-next-status');
                const id = statusButton.getAttribute('data-curriculum-status');
                if (status === 'archived' && !window.confirm('Archive this curriculum? No new cohorts or branch publications can be created from it. Existing learners keep their version history.')) return;
                void handleAction(statusButton, 'set_my_discipleship_curriculum_status', {
                    p_curriculum_id: id,
                    p_curriculum_status: status
                }, 'Curriculum status updated.');
            }
        });

        byId('admin-publication-list').addEventListener('click', event => {
            const publish = event.target.closest('[data-publish-course]');
            if (publish) {
                void handleAction(publish, 'publish_my_discipleship_branch_course', {
                    p_publication_id: publish.getAttribute('data-publish-course')
                }, 'Course published to this branch.');
                return;
            }
            const archive = event.target.closest('[data-archive-course]');
            if (archive) {
                if (!window.confirm('Archive this branch publication? Existing active/completed learners can still review their course version.')) return;
                void handleAction(archive, 'archive_my_discipleship_branch_course', {
                    p_publication_id: archive.getAttribute('data-archive-course')
                }, 'Branch publication archived.');
            }
        });

        byId('admin-cohort-list').addEventListener('click', event => {
            const open = event.target.closest('[data-open-cohort]');
            if (open) {
                void loadCohortDetail(open.getAttribute('data-open-cohort'));
                return;
            }
            const status = event.target.closest('[data-cohort-status]');
            if (status) {
                void handleAction(status, 'set_my_discipleship_cohort_status', {
                    p_cohort_id: status.getAttribute('data-cohort-status'),
                    p_cohort_status: status.getAttribute('data-next-status')
                }, 'Cohort status updated.');
            }
        });

        byId('admin-cohort-detail').addEventListener('submit', async event => {
            event.preventDefault();
            if (event.target.id === 'admin-assign-facilitator-form') {
                const button = event.target.querySelector('button[type="submit"]');
                await handleAction(button, 'assign_my_discipleship_cohort_facilitator', {
                    p_cohort_id: state.selectedCohortId,
                    p_facilitator_user_id: byId('admin-facilitator-select').value
                }, 'Facilitator assigned to this cohort.');
            } else if (event.target.id === 'admin-add-learner-form') {
                const button = event.target.querySelector('button[type="submit"]');
                await handleAction(button, 'add_my_discipleship_cohort_enrolment', {
                    p_cohort_id: state.selectedCohortId,
                    p_enrolment_id: byId('admin-cohort-candidate').value
                }, 'Learner added to the cohort.');
            }
        });
        byId('admin-cohort-detail').addEventListener('click', event => {
            const revoke = event.target.closest('[data-revoke-facilitator]');
            if (revoke) {
                void handleAction(revoke, 'revoke_my_discipleship_cohort_facilitator', {
                    p_cohort_id: state.selectedCohortId,
                    p_facilitator_user_id: revoke.getAttribute('data-revoke-facilitator')
                }, 'Facilitator assignment revoked.');
                return;
            }
            const remove = event.target.closest('[data-remove-learner]');
            if (remove) {
                if (!window.confirm('Remove this learner from the cohort? Their course enrolment and lesson progress will remain unchanged.')) return;
                void handleAction(remove, 'remove_my_discipleship_cohort_enrolment', {
                    p_cohort_id: state.selectedCohortId,
                    p_enrolment_id: remove.getAttribute('data-remove-learner')
                }, 'Learner removed from the cohort.');
            }
        });
    }

    async function initialize() {
        let attempts = 0;
        while (!window.sbClient && attempts < 25) {
            await new Promise(resolve => window.setTimeout(resolve, 160));
            attempts += 1;
        }
        if (!window.sbClient) throw new Error('BelieversMeet connection could not be initialized.');
        state.client = window.sbClient;

        const auth = await state.client.auth.getUser();
        if (auth.error) throw auth.error;
        if (!auth.data?.user) {
            window.location.replace('login.html');
            return;
        }
        state.user = auth.data.user;

        const profileResult = await state.client.from('profiles')
            .select('id, church_id, status, is_blocked')
            .eq('id', state.user.id)
            .maybeSingle();
        if (profileResult.error) throw profileResult.error;
        if (!profileResult.data || profileResult.data.status !== 'active' || profileResult.data.is_blocked === true) {
            throw new Error('Your account is not eligible to use Academy administration.');
        }
        state.profile = profileResult.data;

        const branchContext = await (window.BelieversMeetBranchContextReady || Promise.resolve(null));
        if (branchContext) {
            const selected = branchContext.getSelectedBranch?.();
            state.facilitatorContextBranchId = branchContext.getSelectedBranchId?.() || null;
            state.branchContextName = selected?.branch_name || null;
        } else {
            state.facilitatorContextBranchId = state.profile.church_id || null;
        }

        const options = await rpc('list_my_discipleship_admin_options');
        state.options = options && typeof options === 'object' ? options : { organizations: [], branches: [] };
        state.organizations = Array.isArray(state.options.organizations) ? state.options.organizations : [];
        state.branches = Array.isArray(state.options.branches) ? state.options.branches : [];
        state.selectedOrganizationId = state.organizations[0]?.organization_id || null;
        state.selectedBranchId = state.branches.find(item => item.branch_id === state.facilitatorContextBranchId)?.branch_id
            || state.branches[0]?.branch_id || null;

        if (state.organizations.length) {
            renderOrganizations();
            await loadCurricula();
        }
        if (state.branches.length) {
            renderBranches();
            await loadBranch();
        } else if (state.facilitatorContextBranchId) {
            try {
                state.cohorts = await rpc('list_my_discipleship_cohorts', {
                    p_church_id: state.facilitatorContextBranchId
                });
                state.cohorts = Array.isArray(state.cohorts) ? state.cohorts : [];
                state.facilitatorOnly = true;
            } catch (_) {
                state.cohorts = [];
            }
        }

        const hasAccess = state.organizations.length > 0 || state.branches.length > 0 || state.facilitatorOnly;
        byId('admin-workspace').classList.toggle('hidden', !hasAccess);
        byId('admin-no-access').classList.toggle('hidden', hasAccess);
        if (!hasAccess) return;

        if (state.facilitatorOnly) {
            byId('admin-branch-label').textContent = state.branchContextName || 'Assigned branch';
            renderCohorts();
            toggleTabs();
        } else {
            bindEvents();
            toggleTabs();
        }
    }

    document.addEventListener('DOMContentLoaded', () => {
        initialize().then(() => {
            if (!state.facilitatorOnly) bindEvents();
        }).catch(error => {
            console.error('Discipleship administration initialization failed:', error);
            message(error.message || 'Discipleship administration could not be opened.', 'error');
            byId('admin-no-access').classList.remove('hidden');
        });
    });
})();
