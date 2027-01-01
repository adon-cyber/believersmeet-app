'use strict';

(function () {
    const state = {
        client: window.sbClient || window.supabaseClient,
        userId: null,
        organizationId: null,
        branchId: null,
        branchName: 'Selected branch',
        report: null,
        busy: false
    };

    const byId = id => document.getElementById(id);

    function makeNode(tag, className, value) {
        const element = document.createElement(tag);
        if (className) element.className = className;
        if (value !== undefined && value !== null) element.textContent = String(value);
        return element;
    }

    function setStatus(message, kind = 'info') {
        const host = byId('progress-report-status');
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
        return new Intl.DateTimeFormat(undefined, {
            year: 'numeric', month: 'short', day: 'numeric',
            hour: '2-digit', minute: '2-digit'
        }).format(date);
    }

    function percent(value) {
        const number = Number(value);
        return Number.isFinite(number) ? Math.max(0, Math.min(100, number)) : 0;
    }

    function setBusy(busy) {
        state.busy = busy;
        const button = byId('progress-report-refresh');
        button.disabled = busy;
        button.classList.toggle('opacity-60', busy);
    }

    function renderMilestones(milestones) {
        const host = makeNode('div', 'mt-5 space-y-4');
        host.appendChild(makeNode('h4', 'text-sm font-extrabold text-slate-900', 'Milestone progression'));
        (Array.isArray(milestones) ? milestones : []).forEach(step => {
            const wrapper = makeNode('div', 'rounded-xl border border-slate-200 bg-slate-50 p-4');
            const heading = makeNode('div', 'flex flex-wrap items-start justify-between gap-2');
            heading.appendChild(makeNode('p', 'font-bold text-slate-900',
                (step.step_number || '') + '. ' + (step.milestone_title || 'Milestone')));
            heading.appendChild(makeNode('p', 'text-xs font-semibold text-slate-600',
                (step.completed_learners || 0) + ' completed'));
            wrapper.appendChild(heading);
            wrapper.appendChild(makeNode('p', 'mt-1 text-xs text-slate-500',
                (step.started_learners || 0) + ' started · ' +
                (step.eligible_learners || 0) + ' eligible learners'));
            const track = makeNode('div', 'bm-p45-progress mt-3');
            const bar = makeNode('span');
            bar.style.width = percent(step.completion_rate_percentage) + '%';
            track.appendChild(bar);
            wrapper.appendChild(track);
            wrapper.appendChild(makeNode('p', 'mt-2 text-right text-xs font-bold text-indigo-800',
                Number(step.completion_rate_percentage || 0).toFixed(1) + '% complete'));
            host.appendChild(wrapper);
        });
        return host;
    }

    function renderPathway(pathway) {
        const card = makeNode('article', 'bm-p45-card flex flex-col overflow-hidden');
        const header = makeNode('div', 'border-b border-slate-200 bg-slate-50 p-5');
        const top = makeNode('div', 'flex flex-wrap items-start justify-between gap-3');
        const title = makeNode('div', 'min-w-0');
        title.appendChild(makeNode('p', 'text-xs font-bold uppercase tracking-wide text-blue-700', 'Published learning pathway'));
        title.appendChild(makeNode('h3', 'mt-1 text-xl font-extrabold text-slate-900', pathway.pathway_title || 'Discipleship pathway'));
        title.appendChild(makeNode('p', 'mt-1 text-xs text-slate-500', 'Pathway version ' + (pathway.version_number || 1)));
        top.appendChild(title);

        const badge = makeNode('span', 'rounded-full px-3 py-1 text-xs font-bold');
        if (pathway.suppressed === true) {
            badge.textContent = 'Insights withheld';
            badge.classList.add('bg-amber-100', 'text-amber-900');
        } else {
            badge.textContent = 'Aggregate report';
            badge.classList.add('bg-emerald-100', 'text-emerald-900');
        }
        top.appendChild(badge);
        header.appendChild(top);
        card.appendChild(header);

        const body = makeNode('div', 'flex flex-1 flex-col p-5');
        if (pathway.suppressed === true) {
            body.appendChild(makeNode('p', 'rounded-xl border border-amber-200 bg-amber-50 p-4 text-sm leading-6 text-amber-950',
                'This pathway has fewer than ' + (pathway.minimum_eligible_learners || 10) +
                ' currently eligible learners in the reporting window. Counts and milestone details are withheld to protect privacy.'));
            card.appendChild(body);
            return card;
        }

        const stats = makeNode('div', 'grid gap-3 sm:grid-cols-3');
        [
            ['Eligible learners', pathway.eligible_learners],
            ['In progress', pathway.active_learners],
            ['Completed', pathway.completed_learners]
        ].forEach(([label, value]) => {
            const tile = makeNode('div', 'rounded-xl bg-slate-50 p-3');
            tile.appendChild(makeNode('p', 'text-xs font-semibold text-slate-500', label));
            tile.appendChild(makeNode('p', 'mt-1 text-2xl font-extrabold text-slate-900', value));
            stats.appendChild(tile);
        });
        body.appendChild(stats);

        const rate = percent(pathway.completion_rate_percentage);
        const ratePanel = makeNode('div', 'mt-5');
        const rateLabel = makeNode('div', 'mb-2 flex items-center justify-between gap-2');
        rateLabel.appendChild(makeNode('p', 'text-sm font-bold text-slate-700', 'Overall pathway completion'));
        rateLabel.appendChild(makeNode('p', 'text-sm font-extrabold text-indigo-800', rate.toFixed(1) + '%'));
        ratePanel.appendChild(rateLabel);
        const track = makeNode('div', 'bm-p45-progress');
        const bar = makeNode('span');
        bar.style.width = rate + '%';
        track.appendChild(bar);
        ratePanel.appendChild(track);
        body.appendChild(ratePanel);

        body.appendChild(renderMilestones(pathway.milestones));
        card.appendChild(body);
        return card;
    }

    function renderReport() {
        const pathways = Array.isArray(state.report?.pathways) ? state.report.pathways : [];
        const visible = pathways.filter(item => item.suppressed !== true);
        const suppressed = pathways.length - visible.length;
        byId('progress-stat-pathways').textContent = String(pathways.length);
        byId('progress-stat-visible').textContent = String(visible.length);
        byId('progress-stat-suppressed').textContent = String(suppressed);
        byId('progress-report-generated').textContent = 'Generated ' + formatDate(state.report?.generated_at);

        const host = byId('progress-report-pathways');
        host.replaceChildren();
        if (!pathways.length) {
            host.appendChild(makeNode('div', 'bm-p45-card col-span-full p-7 text-sm text-slate-600',
                'There is no eligible pathway enrolment activity in this branch during the last 90 days.'));
            return;
        }
        pathways.forEach(pathway => host.appendChild(renderPathway(pathway)));
    }

    async function loadReport(showLoading = true) {
        if (!state.client || !state.userId || !state.branchId) {
            throw new Error('Choose an active branch before opening progress intelligence.');
        }
        if (showLoading) setStatus('Preparing the branch pathway progress report…', 'info');
        const { data, error } = await state.client.rpc('get_my_discipleship_pathway_progress_report', {
            p_church_id: state.branchId
        });
        if (error) throw error;
        state.report = data || {};
        renderReport();
        if (showLoading) setStatus('', 'info');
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
            byId('progress-report-branch').textContent = state.branchName;
            await loadReport(true);
        } catch (error) {
            console.error('Discipleship progress report could not initialize:', error);
            const message = /PGRST202|function .* does not exist|schema cache/i.test(String(error?.message || ''))
                ? 'Progress intelligence is not enabled in this environment yet. The P4.5 release migration is required.'
                : error?.message || 'You do not have permission to view progress intelligence in this branch.';
            setStatus(message, 'warning');
            byId('progress-report-pathways').replaceChildren(
                makeNode('div', 'bm-p45-card col-span-full p-6 text-sm text-slate-600', message)
            );
        }
    }

    byId('progress-report-refresh')?.addEventListener('click', async () => {
        if (state.busy) return;
        setBusy(true);
        try {
            await loadReport(true);
            setStatus('The selected branch progress report is up to date.', 'success');
        } catch (error) {
            setStatus(error?.message || 'The report could not be refreshed.', 'error');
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
        byId('progress-report-branch').textContent = state.branchName;
        byId('progress-report-pathways').replaceChildren(
            makeNode('div', 'bm-p45-card col-span-full p-6 text-sm text-slate-500', 'Loading the selected branch report…')
        );
        void loadReport(true).catch(error => setStatus(error?.message || 'The selected branch report could not be loaded.', 'error'));
    });
})();