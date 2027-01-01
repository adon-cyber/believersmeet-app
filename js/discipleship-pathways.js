'use strict';

(function () {
    const state = {
        client: window.sbClient || window.supabaseClient,
        userId: null,
        organizationId: null,
        branchId: null,
        branchName: 'Selected branch',
        pathways: [],
        busy: false
    };

    const byId = id => document.getElementById(id);

    function makeNode(tag, className, value) {
        const element = document.createElement(tag);
        if (className) element.className = className;
        if (value !== undefined && value !== null) element.textContent = String(value);
        return element;
    }

    function makeButton(label, className, onClick) {
        const button = makeNode('button', className, label);
        button.type = 'button';
        button.addEventListener('click', onClick);
        return button;
    }

    function setStatus(message, kind = 'info') {
        const host = byId('pathways-status');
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

    function formatDate(value) {
        if (!value) return '—';
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return '—';
        return new Intl.DateTimeFormat(undefined, { year: 'numeric', month: 'short', day: 'numeric' }).format(date);
    }

    function setBusy(busy) {
        state.busy = busy;
        const button = byId('pathways-refresh');
        if (button) {
            button.disabled = busy;
            button.classList.toggle('opacity-60', busy);
        }
    }

    function progressPercent(done, total) {
        const count = Math.max(0, Number(total) || 0);
        return count ? Math.min(100, Math.round((Math.max(0, Number(done) || 0) / count) * 100)) : 0;
    }

    function updateStats() {
        byId('pathways-stat-available').textContent = String(state.pathways.filter(item => item.publication_status === 'published').length);
        byId('pathways-stat-active').textContent = String(state.pathways.filter(item => item.pathway_enrolment_status === 'active').length);
        byId('pathways-stat-completed').textContent = String(state.pathways.filter(item => item.pathway_enrolment_status === 'completed').length);
    }

    function renderAchievements() {
        const host = byId('pathways-achievements');
        host.replaceChildren();
        const completed = state.pathways.filter(item => item.pathway_enrolment_status === 'completed');
        if (!completed.length) {
            host.appendChild(makeNode('div', 'bm-p44-card col-span-full p-6 text-sm text-slate-600',
                'Your completed pathway achievements will appear here when you finish every required milestone.'));
            return;
        }

        completed.forEach(pathway => {
            const card = makeNode('article', 'bm-p44-card flex items-start gap-4 p-5');
            const icon = makeNode('div', 'flex h-12 w-12 shrink-0 items-center justify-center rounded-2xl bg-emerald-50 text-xl text-emerald-700');
            const mark = makeNode('i', 'fa-solid fa-award');
            mark.setAttribute('aria-hidden', 'true');
            icon.appendChild(mark);
            card.appendChild(icon);
            const body = makeNode('div', 'min-w-0');
            body.appendChild(makeNode('h3', 'font-extrabold text-slate-900', pathway.pathway_title || 'Completed pathway'));
            body.appendChild(makeNode('p', 'mt-1 text-sm text-slate-600', 'Version ' + (pathway.version_number || 1) + ' · Completed ' + formatDate(pathway.completed_at)));
            body.appendChild(makeNode('p', 'mt-2 text-xs font-semibold text-emerald-700',
                (pathway.total_milestones || 0) + ' of ' + (pathway.total_milestones || 0) + ' milestones completed'));
            card.appendChild(body);
            host.appendChild(card);
        });
    }

    function renderPathway(pathway) {
        const card = makeNode('article', 'bm-p44-card flex min-w-0 flex-col overflow-hidden');
        const header = makeNode('div', 'border-b border-slate-200 bg-slate-50 p-5');
        const top = makeNode('div', 'flex flex-wrap items-start justify-between gap-3');
        const titleArea = makeNode('div', 'min-w-0');
        titleArea.appendChild(makeNode('p', 'text-xs font-bold uppercase tracking-wide text-blue-700', 'Guided learning journey'));
        titleArea.appendChild(makeNode('h3', 'mt-1 text-xl font-extrabold text-slate-900', pathway.pathway_title || 'Discipleship pathway'));
        titleArea.appendChild(makeNode('p', 'mt-2 text-sm leading-6 text-slate-600', pathway.pathway_summary || 'A sequence of courses prepared by your church.'));
        top.appendChild(titleArea);

        const status = pathway.pathway_enrolment_status || 'not_enrolled';
        const badge = makeNode('span', 'shrink-0 rounded-full px-3 py-1 text-xs font-bold');
        badge.textContent = status === 'completed' ? 'Completed'
            : status === 'active' ? 'In progress'
                : pathway.publication_status === 'archived' ? 'Archived'
                    : 'Available';
        badge.classList.add(...(status === 'completed'
            ? ['bg-emerald-100', 'text-emerald-800']
            : status === 'active' ? ['bg-blue-100', 'text-blue-800']
                : pathway.publication_status === 'archived' ? ['bg-slate-200', 'text-slate-700']
                    : ['bg-indigo-100', 'text-indigo-800']));
        top.appendChild(badge);
        header.appendChild(top);

        const done = Number(pathway.completed_milestones) || 0;
        const total = Number(pathway.total_milestones) || 0;
        const progress = makeNode('div', 'mt-4');
        const progressLabel = makeNode('div', 'mb-2 flex flex-wrap justify-between gap-2 text-xs font-semibold text-slate-600');
        progressLabel.appendChild(makeNode('span', '', done + ' of ' + total + ' milestones completed'));
        progressLabel.appendChild(makeNode('span', '', 'Version ' + (pathway.version_number || 1)));
        progress.appendChild(progressLabel);
        const track = makeNode('div', 'bm-p44-progress');
        const bar = makeNode('span');
        bar.style.width = progressPercent(done, total) + '%';
        track.appendChild(bar);
        progress.appendChild(track);
        header.appendChild(progress);
        card.appendChild(header);

        const content = makeNode('div', 'flex flex-1 flex-col p-5');
        const steps = Array.isArray(pathway.steps) ? pathway.steps : [];
        const stepList = makeNode('ol', 'space-y-3');
        steps.forEach(step => {
            const item = makeNode('li', 'rounded-xl border border-slate-200 p-4');
            const row = makeNode('div', 'flex items-start gap-3');
            const number = makeNode('span', 'flex h-8 w-8 shrink-0 items-center justify-center rounded-full text-xs font-extrabold');
            const complete = step.milestone_completed === true;
            const ready = step.prerequisites_met === true;
            number.textContent = complete ? '✓' : String(step.step_number || '');
            number.classList.add(...(complete ? ['bg-emerald-100', 'text-emerald-800']
                : ready ? ['bg-blue-100', 'text-blue-800'] : ['bg-slate-100', 'text-slate-500']));
            row.appendChild(number);

            const body = makeNode('div', 'min-w-0 flex-1');
            body.appendChild(makeNode('h4', 'font-bold text-slate-900', step.milestone_title || step.course_title || 'Milestone'));
            body.appendChild(makeNode('p', 'mt-1 text-sm text-slate-600', (step.course_title || 'Course') + ' · Version ' + (step.course_version_number || 1)));
            const stepStatus = complete ? 'Milestone completed'
                : step.course_enrolment_status === 'active' ? 'Course in progress'
                    : ready ? 'Ready to start'
                        : 'Complete earlier milestones to unlock';
            body.appendChild(makeNode('p', 'mt-2 text-xs font-semibold ' + (complete ? 'text-emerald-700' : ready ? 'text-blue-700' : 'text-slate-500'), stepStatus));

            if (!complete && status === 'active' && ready) {
                const button = makeButton(
                    step.course_enrolment_status === 'active' ? 'Continue course' : 'Start milestone',
                    'bm-p44-focus mt-3 inline-flex items-center justify-center rounded-lg bg-blue-700 px-3 py-2 text-xs font-bold text-white hover:bg-blue-800 disabled:opacity-60',
                    () => startStep(pathway, step)
                );
                body.appendChild(button);
            } else if (!complete && status === 'active' && !ready) {
                body.appendChild(makeNode('p', 'mt-3 text-xs text-slate-500', 'This step unlocks after the earlier courses and their required assessments are complete.'));
            }
            row.appendChild(body);
            item.appendChild(row);
            stepList.appendChild(item);
        });
        content.appendChild(stepList);

        if (!pathway.pathway_enrolment_id && pathway.publication_status === 'published') {
            content.appendChild(makeButton('Enrol in this pathway',
                'bm-p44-focus mt-5 inline-flex w-full items-center justify-center gap-2 rounded-xl bg-indigo-700 px-4 py-3 text-sm font-extrabold text-white hover:bg-indigo-800 disabled:opacity-60',
                () => enrolPathway(pathway)));
        } else if (status === 'active') {
            content.appendChild(makeNode('p', 'mt-5 rounded-xl bg-blue-50 px-4 py-3 text-xs leading-5 text-blue-900',
                'Your next milestone opens when every earlier course is complete, including any required knowledge assessment. Course work continues in the Academy.'));
        } else if (status === 'completed') {
            content.appendChild(makeNode('p', 'mt-5 rounded-xl bg-emerald-50 px-4 py-3 text-xs leading-5 text-emerald-900',
                'You completed this pathway. Your achievement is recorded separately from individual course certificates.'));
        } else if (pathway.publication_status === 'archived') {
            content.appendChild(makeNode('p', 'mt-5 text-xs text-slate-500',
                'This pathway publication has been archived. Existing learners can retain their history; new enrolment is closed.'));
        }

        card.appendChild(content);
        return card;
    }

    function renderPathways() {
        const host = byId('pathways-list');
        host.replaceChildren();
        if (!state.pathways.length) {
            host.appendChild(makeNode('div', 'bm-p44-card col-span-full p-7 text-sm text-slate-600',
                'There are no pathways published to this branch yet. Your church can publish a guided course journey when it is ready.'));
            renderAchievements();
            return;
        }
        state.pathways.forEach(pathway => host.appendChild(renderPathway(pathway)));
        renderAchievements();
    }

    async function enrolPathway(pathway) {
        if (state.busy) return;
        setBusy(true);
        try {
            const { data, error } = await state.client.rpc('enrol_myself_in_discipleship_pathway', {
                p_pathway_publication_id: pathway.pathway_publication_id
            });
            if (error) throw error;
            setStatus(data?.status === 'already_completed'
                ? 'You have already completed this pathway.'
                : data?.status === 'already_enrolled'
                    ? 'You are already enrolled in this pathway.'
                    : 'You are enrolled. Your first available milestone is ready.', 'success');
            await loadPathways(false);
        } catch (error) {
            console.error('Pathway enrolment failed:', error);
            setStatus(error?.message || 'We could not enrol you in this pathway. Refresh and try again.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function startStep(pathway, step) {
        if (state.busy || !pathway.pathway_enrolment_id) return;
        setBusy(true);
        try {
            const { data, error } = await state.client.rpc('start_my_discipleship_pathway_step', {
                p_pathway_enrolment_id: pathway.pathway_enrolment_id,
                p_step_number: step.step_number
            });
            if (error) throw error;
            setStatus('Milestone opened: ' + (data?.milestone_title || step.milestone_title) + '. Continue the course in the Academy.', 'success');
            await loadPathways(false);
        } catch (error) {
            console.error('Pathway milestone could not start:', error);
            setStatus(error?.message || 'This milestone is not ready yet. Complete its prerequisites and refresh.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function loadPathways(showLoading = true) {
        if (!state.client || !state.userId || !state.branchId) {
            throw new Error('Your active branch context is unavailable. Choose an active branch and refresh.');
        }
        if (showLoading) {
            setStatus('Loading pathways for your selected branch…', 'info');
            byId('pathways-list').setAttribute('aria-busy', 'true');
        }
        const { data, error } = await state.client.rpc('list_my_discipleship_pathways', {
            p_church_id: state.branchId
        });
        if (error) throw error;
        state.pathways = Array.isArray(data) ? data : [];
        updateStats();
        renderPathways();
        byId('pathways-list').removeAttribute('aria-busy');
        if (showLoading) setStatus('', 'info');
    }

    async function updateAdminLink() {
        const link = byId('pathway-admin-link');
        if (!link || !state.organizationId || !state.branchId) {
            link?.classList.add('hidden');
            return;
        }
        try {
            const { data, error } = await state.client.rpc('can_manage_my_discipleship_workspace', {
                p_organization_id: state.organizationId,
                p_church_id: state.branchId
            });
            link.classList.toggle('hidden', !!error || data?.can_manage !== true);
            link.classList.toggle('inline-flex', !error && data?.can_manage === true);
        } catch (_) {
            link.classList.add('hidden');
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
            if (window.BelieversMeetBranchContextReady) await window.BelieversMeetBranchContextReady;
            const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.() || null;
            state.organizationId = branch?.organization_id || null;
            state.branchId = branch?.branch_id || window.BelieversMeetBranchContext?.getSelectedBranchId?.() || null;
            state.branchName = branch?.branch_name || 'Selected branch';
            if (!state.branchId) {
                const { data: profile, error } = await state.client.from('profiles')
                    .select('church_id,status,is_blocked').eq('id', state.userId).maybeSingle();
                if (error) throw error;
                if (!profile || profile.status !== 'active' || profile.is_blocked === true || !profile.church_id) {
                    throw new Error('Your account does not currently have an eligible active church branch.');
                }
                state.branchId = profile.church_id;
            }
            byId('pathways-branch-label').textContent = state.branchName;
            await updateAdminLink();
            await loadPathways(true);
        } catch (error) {
            console.error('Discipleship Pathways could not initialize:', error);
            const message = /PGRST202|function .* does not exist|schema cache/i.test(String(error?.message || ''))
                ? 'Pathways are not enabled in this environment yet. The P4.4 release migration is required.'
                : error?.message || 'Your pathways could not be loaded.';
            setStatus(message, 'warning');
            byId('pathways-list').replaceChildren(makeNode('div', 'bm-p44-card col-span-full p-6 text-sm text-slate-600', message));
        }
    }

    byId('pathways-refresh')?.addEventListener('click', async () => {
        if (state.busy) return;
        setBusy(true);
        try {
            await updateAdminLink();
            await loadPathways(true);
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
        if (!state.userId) return;
        const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.() || null;
        state.organizationId = branch?.organization_id || null;
        state.branchId = branch?.branch_id || null;
        state.branchName = branch?.branch_name || 'Selected branch';
        byId('pathways-branch-label').textContent = state.branchName;
        void updateAdminLink().then(() => loadPathways(true)).catch(error =>
            setStatus(error?.message || 'The selected branch pathways could not be loaded.', 'error')
        );
    });
})();