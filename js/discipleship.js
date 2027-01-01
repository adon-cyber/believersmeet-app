/* Discipleship & Spiritual Growth — private personal progress and branch-published curriculum. */
(function () {
    'use strict';

    const state = {
        client: null,
        profile: null,
        churchId: null,
        pathways: [],
        managedPathways: [],
        selectedManagedPathwayId: null,
        activeEnrollmentId: null,
        progress: []
    };

    const byId = id => document.getElementById(id);

    function showFeedback(message, kind = 'info') {
        const element = byId('discipleship-feedback');
        element.textContent = String(message || '');
        element.className = 'rounded-xl border px-4 py-3 text-sm';
        element.classList.add(...(kind === 'error'
            ? ['border-rose-200', 'bg-rose-50', 'text-rose-800']
            : kind === 'success'
                ? ['border-emerald-200', 'bg-emerald-50', 'text-emerald-800']
                : ['border-blue-200', 'bg-blue-50', 'text-blue-800']));
        element.classList.remove('hidden');
    }

    function element(tag, className, text) {
        const node = document.createElement(tag);
        if (className) node.className = className;
        if (text !== undefined && text !== null) node.textContent = String(text);
        return node;
    }

    function actionButton(text, className, onClick, disabled = false) {
        const button = element('button', className, text);
        button.type = 'button';
        button.disabled = disabled;
        button.addEventListener('click', onClick);
        return button;
    }

    async function waitForClient() {
        for (let attempt = 0; attempt < 40; attempt += 1) {
            const client = window.sbClient || window.supabaseClient;
            if (client) return client;
            await new Promise(resolve => setTimeout(resolve, 100));
        }
        throw new Error('BelieversMeet could not connect to the database. Refresh and try again.');
    }

    async function rpc(name, args = {}) {
        const { data, error } = await state.client.rpc(name, args);
        if (error) throw error;
        return data;
    }

    function renderPathways() {
        const host = byId('discipleship-pathway-list');
        host.replaceChildren();

        if (!state.pathways.length) {
            host.appendChild(element('div', 'col-span-full rounded-2xl border border-dashed border-slate-300 bg-white p-8 text-center text-sm text-slate-500',
                'No published pathways are available for this branch yet. Check back when your church publishes its first learning journey.'));
            return;
        }

        state.pathways.forEach(pathway => {
            const card = element('article', 'flex h-full flex-col gap-4 rounded-2xl border border-slate-200 bg-white p-5 shadow-sm');
            const top = element('div', 'flex items-start justify-between gap-3');
            const icon = element('span', 'flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-blue-50 text-lg text-blue-700');
            const glyph = element('i', 'fas fa-seedling');
            glyph.setAttribute('aria-hidden', 'true');
            icon.appendChild(glyph);
            top.appendChild(icon);
            top.appendChild(element('span', 'rounded-full bg-slate-100 px-3 py-1 text-[10px] font-extrabold uppercase tracking-wide text-slate-600',
                Number(pathway.step_count || 0) + ' steps'));
            const title = element('h3', 'text-lg font-extrabold text-slate-950', pathway.title);
            const description = element('p', 'text-sm leading-6 text-slate-600 whitespace-pre-line', pathway.description || 'A church learning pathway.');
            const status = pathway.enrollment_status;
            const stateText = status === 'completed' ? 'Journey completed'
                : status === 'active' ? 'In progress'
                    : status === 'withdrawn' ? 'Previously withdrawn' : 'Not started';
            const badge = element('span', 'text-xs font-bold ' + (status === 'completed' ? 'text-emerald-700' : status === 'active' ? 'text-blue-700' : 'text-slate-500'), stateText);
            const footer = element('div', 'mt-auto flex flex-wrap items-center justify-between gap-3 border-t border-slate-100 pt-4');
            footer.appendChild(badge);

            if (status === 'active' || status === 'completed') {
                footer.appendChild(actionButton(status === 'completed' ? 'Review journey' : 'Continue journey',
                    'rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-bold text-white hover:bg-blue-800',
                    () => openEnrollment(pathway.enrollment_id)));
            } else if (status === 'withdrawn') {
                footer.appendChild(element('span', 'text-xs text-slate-500', 'This enrollment cannot be restarted automatically.'));
            } else {
                footer.appendChild(actionButton('Start journey',
                    'rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-bold text-white hover:bg-blue-800',
                    () => joinPathway(pathway.pathway_id)));
            }

            card.append(top, title, description, footer);
            host.appendChild(card);
        });
    }

    async function loadPathways() {
        state.pathways = await rpc('discipleship_list_pathways', { p_church_id: state.churchId }) || [];
        renderPathways();
    }

    async function loadManagedPathways() {
        const manager = byId('discipleship-manager');
        try {
            state.managedPathways = await rpc('discipleship_list_managed_pathways', {
                p_church_id: state.churchId
            }) || [];
            manager.classList.remove('hidden');
            renderManagedPathways();
        } catch (error) {
            // A normal member has no management RPC access. The server remains authoritative.
            manager.classList.add('hidden');
            state.managedPathways = [];
            if (!['42501', 'PGRST301'].includes(String(error?.code || ''))) {
                console.warn('Discipleship management workspace is unavailable:', error?.message || error);
            }
        }
    }

    function renderManagedPathways() {
        const host = byId('discipleship-managed-list');
        host.replaceChildren();

        if (!state.managedPathways.length) {
            host.appendChild(element('p', 'rounded-xl border border-dashed border-slate-300 bg-slate-50 p-4 text-sm text-slate-500',
                'No pathways have been created for this branch yet.'));
        }

        state.managedPathways.forEach(pathway => {
            const row = element('div', 'flex items-start justify-between gap-3 rounded-xl border border-slate-200 bg-white p-3');
            const copy = element('div', 'min-w-0');
            copy.appendChild(element('p', 'break-words text-sm font-bold text-slate-900', pathway.title));
            copy.appendChild(element('p', 'mt-1 text-xs text-slate-500',
                pathway.pathway_status + ' · ' + Number(pathway.step_count || 0) + ' steps'));
            row.appendChild(copy);
            row.appendChild(actionButton('Manage', 'shrink-0 rounded-lg border border-blue-200 bg-blue-50 px-3 py-2 text-xs font-bold text-blue-800 hover:bg-blue-100',
                () => selectManagedPathway(pathway.pathway_id)));
            host.appendChild(row);
        });

        if (state.selectedManagedPathwayId) {
            const selected = state.managedPathways.find(item => item.pathway_id === state.selectedManagedPathwayId);
            if (selected) renderManagedEditor(selected);
            else {
                state.selectedManagedPathwayId = null;
                byId('discipleship-editor').classList.add('hidden');
            }
        }
    }

    function renderManagedEditor(pathway) {
        const editor = byId('discipleship-editor');
        const heading = byId('discipleship-editor-heading');
        heading.replaceChildren();
        heading.appendChild(element('h3', 'text-base font-extrabold text-slate-900', pathway.title));
        heading.appendChild(element('p', 'mt-1 text-xs font-semibold uppercase tracking-wide text-slate-500',
            pathway.pathway_status + ' · ' + Number(pathway.step_count || 0) + ' steps'));
        editor.classList.remove('hidden');

        const isDraft = pathway.pathway_status === 'draft';
        ['discipleship-step-order', 'discipleship-step-type', 'discipleship-step-title',
            'discipleship-step-scripture', 'discipleship-step-description', 'discipleship-add-step']
            .forEach(id => { byId(id).disabled = !isDraft; });
        byId('discipleship-publish').disabled = !isDraft || Number(pathway.step_count || 0) < 1;
        byId('discipleship-publish').title = Number(pathway.step_count || 0) < 1
            ? 'Add at least one step before publishing.' : '';
        byId('discipleship-step-order').value = String(Number(pathway.step_count || 0) + 1);
    }

    function selectManagedPathway(pathwayId) {
        state.selectedManagedPathwayId = pathwayId;
        const pathway = state.managedPathways.find(item => item.pathway_id === pathwayId);
        if (pathway) renderManagedEditor(pathway);
    }

    async function refreshWorkspace() {
        await loadPathways();
        await loadManagedPathways();
    }

    async function createPathway(event) {
        event.preventDefault();
        const title = byId('discipleship-pathway-title').value.trim();
        const description = byId('discipleship-pathway-description').value.trim();
        const button = byId('discipleship-create-form').querySelector('button[type="submit"]');
        button.disabled = true;
        try {
            const pathwayId = await rpc('discipleship_create_pathway', {
                p_church_id: state.churchId,
                p_title: title,
                p_description: description
            });
            byId('discipleship-create-form').reset();
            state.selectedManagedPathwayId = pathwayId;
            showFeedback('Draft pathway created. Add its steps and publish when it is ready.', 'success');
            await refreshWorkspace();
        } catch (error) {
            showFeedback(error?.message || 'The pathway could not be created.', 'error');
        } finally {
            button.disabled = false;
        }
    }

    async function addPathwayStep(event) {
        event.preventDefault();
        if (!state.selectedManagedPathwayId) return;
        const button = byId('discipleship-add-step');
        button.disabled = true;
        try {
            await rpc('discipleship_add_pathway_step', {
                p_pathway_id: state.selectedManagedPathwayId,
                p_step_order: Number(byId('discipleship-step-order').value),
                p_step_type: byId('discipleship-step-type').value,
                p_title: byId('discipleship-step-title').value.trim(),
                p_description: byId('discipleship-step-description').value.trim(),
                p_scripture_reference: byId('discipleship-step-scripture').value.trim() || null
            });
            byId('discipleship-step-form').reset();
            showFeedback('Learning step added to the draft.', 'success');
            await loadManagedPathways();
        } catch (error) {
            showFeedback(error?.message || 'The learning step could not be added.', 'error');
        } finally {
            button.disabled = false;
        }
    }

    async function publishPathway() {
        if (!state.selectedManagedPathwayId) return;
        const selected = state.managedPathways.find(item => item.pathway_id === state.selectedManagedPathwayId);
        if (!selected || selected.pathway_status !== 'draft' || Number(selected.step_count || 0) < 1) return;
        const confirmed = window.confirm('Publish this pathway for active members of the selected branch? Published curriculum cannot currently be edited.');
        if (!confirmed) return;
        const button = byId('discipleship-publish');
        button.disabled = true;
        try {
            await rpc('discipleship_publish_pathway', { p_pathway_id: state.selectedManagedPathwayId });
            showFeedback('Pathway published for active members of this branch.', 'success');
            await refreshWorkspace();
        } catch (error) {
            showFeedback(error?.message || 'The pathway could not be published.', 'error');
        } finally {
            button.disabled = false;
        }
    }

    async function joinPathway(pathwayId) {
        try {
            const enrollmentId = await rpc('discipleship_join_pathway', { p_pathway_id: pathwayId });
            showFeedback('You have joined this discipleship pathway. Your progress is visible only to your account.', 'success');
            await refreshWorkspace();
            await openEnrollment(enrollmentId);
        } catch (error) {
            showFeedback(error?.message || 'You could not join this pathway.', 'error');
        }
    }

    async function openEnrollment(enrollmentId) {
        try {
            state.activeEnrollmentId = enrollmentId;
            state.progress = await rpc('discipleship_get_my_pathway_progress', {
                p_enrollment_id: enrollmentId
            }) || [];
            renderProgress();
            byId('discipleship-my-journey').classList.remove('hidden');
            byId('discipleship-my-journey').scrollIntoView({ behavior: 'smooth', block: 'start' });
        } catch (error) {
            state.activeEnrollmentId = null;
            showFeedback(error?.message || 'Your personal progress could not be loaded.', 'error');
        }
    }

    function renderProgress() {
        const host = byId('discipleship-progress-panel');
        host.replaceChildren();

        if (!state.progress.length) {
            host.appendChild(element('p', 'text-sm text-slate-500', 'This pathway has no visible steps yet.'));
            return;
        }

        const first = state.progress[0];
        const completed = state.progress.filter(step => step.is_completed).length;
        const total = state.progress.length;
        const header = element('div', 'mb-5 flex flex-wrap items-start justify-between gap-3');
        const title = element('div', 'min-w-0');
        title.appendChild(element('h3', 'text-lg font-extrabold text-slate-950', first.pathway_title));
        title.appendChild(element('p', 'mt-1 text-xs font-semibold text-slate-500',
            completed + ' of ' + total + ' steps completed · ' + first.enrollment_status));
        header.append(title,
            element('span', 'rounded-full bg-blue-50 px-3 py-1 text-xs font-bold text-blue-800',
                Math.round(completed / total * 100) + '%'));
        host.appendChild(header);

        const progressTrack = element('div', 'mb-6 h-2 overflow-hidden rounded-full bg-slate-100');
        const progressFill = element('div', 'h-full rounded-full bg-gradient-to-r from-blue-600 to-indigo-600');
        progressFill.style.width = (completed / total * 100) + '%';
        progressTrack.appendChild(progressFill);
        host.appendChild(progressTrack);

        const list = element('ol', 'space-y-3');
        state.progress.forEach(step => {
            const row = element('li', 'flex flex-col justify-between gap-3 rounded-xl border border-slate-200 p-4 sm:flex-row sm:items-start');
            const copy = element('div', 'min-w-0 flex-1');
            copy.appendChild(element('p', 'text-[10px] font-extrabold uppercase tracking-wide text-blue-700',
                'Step ' + step.step_order + ' · ' + step.step_type));
            copy.appendChild(element('h4', 'mt-1 font-bold text-slate-900', step.step_title));
            if (step.scripture_reference) {
                copy.appendChild(element('p', 'mt-1 text-xs font-semibold text-indigo-700', step.scripture_reference));
            }
            if (step.step_description) {
                copy.appendChild(element('p', 'mt-2 whitespace-pre-line text-sm leading-6 text-slate-600', step.step_description));
            }
            const action = actionButton(step.is_completed ? 'Reopen step' : 'Mark complete',
                step.is_completed
                    ? 'shrink-0 rounded-xl border border-slate-200 bg-white px-4 py-2.5 text-xs font-bold text-slate-700 hover:border-blue-300'
                    : 'shrink-0 rounded-xl bg-emerald-700 px-4 py-2.5 text-xs font-bold text-white hover:bg-emerald-800',
                () => updateStepProgress(step.step_id, !step.is_completed));
            row.append(copy, action);
            list.appendChild(row);
        });
        host.appendChild(list);
        host.appendChild(element('p', 'mt-4 border-t border-slate-100 pt-4 text-xs leading-5 text-slate-500',
            'Your individual learning progress is private to your account. Branch leaders can publish curriculum but cannot view your step-by-step progress.'));
    }

    async function updateStepProgress(stepId, completed) {
        try {
            await rpc('discipleship_set_my_step_progress', {
                p_enrollment_id: state.activeEnrollmentId,
                p_step_id: stepId,
                p_is_completed: completed
            });
            await openEnrollment(state.activeEnrollmentId);
            await loadPathways();
            showFeedback(completed ? 'Step marked complete.' : 'Step reopened.', 'success');
        } catch (error) {
            showFeedback(error?.message || 'Your progress could not be saved.', 'error');
        }
    }

    async function initialize() {
        try {
            state.client = await waitForClient();
            const { data: authData, error: authError } = await state.client.auth.getUser();
            if (authError) throw authError;
            if (!authData?.user) {
                window.location.replace('login.html?redirect=discipleship.html');
                return;
            }

            const { data: profile, error: profileError } = await state.client
                .from('profiles')
                .select('id,church_id,role,status,is_blocked')
                .eq('id', authData.user.id)
                .maybeSingle();
            if (profileError) throw profileError;
            if (!profile || profile.status !== 'active' || profile.is_blocked === true) {
                throw new Error('An active, unblocked account is required to access discipleship.');
            }

            state.profile = profile;
            const branchContext = await (window.BelieversMeetBranchContextReady || Promise.resolve(null));
            state.churchId = branchContext
                ? (branchContext.getSelectedBranchId?.() || null)
                : (profile.church_id || null);
            if (!state.churchId) {
                throw new Error('Select an active, approved church branch before opening discipleship.');
            }

            byId('discipleship-refresh').addEventListener('click', () => {
                refreshWorkspace().catch(error => showFeedback(error?.message || 'Refresh failed.', 'error'));
            });
            byId('discipleship-create-form').addEventListener('submit', createPathway);
            byId('discipleship-step-form').addEventListener('submit', addPathwayStep);
            byId('discipleship-publish').addEventListener('click', publishPathway);

            await refreshWorkspace();
        } catch (error) {
            showFeedback(error?.message || 'Discipleship could not be loaded.', 'error');
            byId('discipleship-pathway-list').replaceChildren(
                element('div', 'col-span-full rounded-2xl border border-rose-200 bg-rose-50 p-6 text-sm text-rose-800',
                    error?.message || 'Discipleship could not be loaded.')
            );
        }
    }

    document.addEventListener('DOMContentLoaded', initialize);
})();
