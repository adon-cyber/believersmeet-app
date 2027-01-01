'use strict';

(function () {
    const client = window.sbClient || window.supabaseClient;
    const state = { client, organizationId: null, branchId: null, branchName: '', busy: false, status: null, requests: [] };
    const byId = id => document.getElementById(id);
    const make = (tag, cls, value) => {
        const el = document.createElement(tag);
        if (cls) el.className = cls;
        if (value !== undefined && value !== null) el.textContent = String(value);
        return el;
    };
    const button = (label, cls, handler) => {
        const el = make('button', cls, label);
        el.type = 'button';
        el.addEventListener('click', handler);
        return el;
    };

    function message(value, type = 'info') {
        const host = byId('safeguarding-status-message');
        host.textContent = value || '';
        host.className = 'mt-6 rounded-2xl border px-4 py-3 text-sm';
        if (!value) return host.classList.add('hidden');
        const palette = {
            info: ['border-blue-200', 'bg-blue-50', 'text-blue-900'],
            success: ['border-emerald-200', 'bg-emerald-50', 'text-emerald-900'],
            warning: ['border-amber-200', 'bg-amber-50', 'text-amber-900'],
            error: ['border-rose-200', 'bg-rose-50', 'text-rose-900']
        };
        host.classList.add(...(palette[type] || palette.info));
        host.classList.remove('hidden');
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

    function renderMember() {
        const host = byId('safeguarding-member-state');
        host.replaceChildren();
        const status = state.status?.status || 'not_requested';
        const labels = {
            not_requested: ['Not requested', 'No adult-verification request has been submitted for this branch.'],
            pending_first_review: ['Awaiting first review', 'A Branch Admin must make the first attestation.'],
            pending_second_review: ['Awaiting second review', 'The first attestation is recorded. A different Branch Admin must independently confirm.'],
            verified: ['Verified for this branch', 'Two different Branch Admins have confirmed adult eligibility for this branch.'],
            rejected: ['Not verified', 'The request was not approved. You may submit a new request if appropriate.'],
            revoked: ['Verification revoked', 'The previous verification is no longer active. You may submit a new request for a fresh review.']
        };
        const copy = labels[status] || labels.not_requested;
        host.appendChild(make('p', 'font-extrabold text-slate-900', copy[0]));
        host.appendChild(make('p', 'mt-1 text-sm leading-6 text-slate-600', copy[1]));
        if (state.status?.verified_at) host.appendChild(make('p', 'mt-2 text-xs text-slate-500', 'Verified ' + fmt(state.status.verified_at)));
        const canRequest = ['not_requested', 'rejected', 'revoked'].includes(status);
        byId('safeguarding-request').classList.toggle('hidden', !canRequest);
        byId('safeguarding-request').disabled = state.busy;
    }

    function renderQueue() {
        const section = byId('safeguarding-admin-section');
        const host = byId('safeguarding-review-queue');
        host.replaceChildren();
        if (!state.requests.length) {
            section.classList.remove('hidden');
            host.appendChild(make('div', 'bm-safe-card p-5 text-sm text-slate-600', 'There are no pending or active adult-verification records in this branch.'));
            return;
        }
        section.classList.remove('hidden');
        state.requests.forEach(item => {
            const card = make('article', 'bm-safe-card flex flex-wrap items-center justify-between gap-4 p-5');
            const details = make('div', 'min-w-0');
            details.appendChild(make('h3', 'font-extrabold text-slate-900', item.display_name || 'Branch member'));
            details.appendChild(make('p', 'mt-1 text-xs capitalize text-slate-500',
                String(item.status || '').replace(/_/g, ' ') + ' · Requested ' + fmt(item.requested_at)));
            if (item.status === 'pending_second_review') {
                details.appendChild(make('p', 'mt-1 text-xs text-amber-800', 'A second, different Branch Admin must make the final decision.'));
            }
            card.appendChild(details);
            const actions = make('div', 'flex flex-wrap gap-2');
            if (['pending_first_review', 'pending_second_review'].includes(item.status)) {
                actions.appendChild(button(item.status === 'pending_first_review' ? 'Confirm adult — first review' : 'Confirm adult — final review',
                    'bm-safe-button rounded-xl bg-blue-700 px-3 py-2 text-xs font-extrabold text-white hover:bg-blue-800',
                    () => review(item.request_id, true)));
                actions.appendChild(button('Reject',
                    'bm-safe-button rounded-xl border border-rose-200 bg-rose-50 px-3 py-2 text-xs font-bold text-rose-800 hover:bg-rose-100',
                    () => review(item.request_id, false)));
            } else if (item.status === 'verified') {
                actions.appendChild(button('Revoke verification',
                    'bm-safe-button rounded-xl border border-rose-200 bg-rose-50 px-3 py-2 text-xs font-bold text-rose-800 hover:bg-rose-100',
                    () => revoke(item.request_id)));
            }
            card.appendChild(actions);
            host.appendChild(card);
        });
    }

    async function load() {
        state.status = await rpc('get_my_discipleship_adult_verification_status', { p_church_id: state.branchId });
        renderMember();

        try {
            const requests = await rpc('list_my_discipleship_adult_verification_requests', { p_church_id: state.branchId });
            state.requests = Array.isArray(requests) ? requests : [];
            renderQueue();
        } catch (error) {
            state.requests = [];
            byId('safeguarding-admin-section').classList.add('hidden');
            if (!/Branch Admin|authorized|permission|privilege/i.test(error?.message || '')) {
                console.error('Safeguarding queue load failed:', error);
            }
        }
    }

    async function runAction(successText, callback) {
        if (state.busy) return;
        state.busy = true;
        byId('safeguarding-request').disabled = true;
        try {
            await callback();
            await load();
            message(successText, 'success');
        } catch (error) {
            console.error('Safeguarding action failed:', error);
            message(error?.message || 'The safeguarding action could not be completed.', 'error');
        } finally {
            state.busy = false;
            renderMember();
        }
    }

    function request() {
        return runAction('Your request is recorded for this branch. Two different Branch Admins must independently review it.',
            () => rpc('request_my_discipleship_adult_verification', { p_church_id: state.branchId }));
    }

    function review(id, confirmed) {
        const question = confirmed
            ? 'Confirm that you have independently checked adult eligibility using the church-approved process. No identity document or date of birth will be stored. Continue?'
            : 'Reject this adult-verification request?';
        if (!window.confirm(question)) return;
        return runAction(confirmed
            ? 'Your attestation is recorded. A different Branch Admin must complete the second review.'
            : 'The request was rejected.',
            () => rpc('review_my_discipleship_adult_verification', {
                p_request_id: id,
                p_confirmed_adult: confirmed
            }));
    }

    function revoke(id) {
        if (!window.confirm('Revoke this branch-specific adult verification? New P4.3 mentorship, assessment and certificate actions will be denied.')) return;
        return runAction('Adult verification was revoked for this branch.',
            () => rpc('revoke_my_discipleship_adult_verification', { p_request_id: id }));
    }

    async function initialize() {
        if (!state.client?.auth) return message('BelieversMeet could not connect. Refresh or sign in again.', 'error');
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
            byId('safeguarding-branch').textContent = state.branchName;
            await load();
        } catch (error) {
            console.error('Safeguarding workspace initialization failed:', error);
            message(error?.message || 'The adult-verification workspace could not be loaded.', 'error');
        }
    }

    byId('safeguarding-request').addEventListener('click', request);
    window.addEventListener('bm:active-branch-changed', () => {
        const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
        if (!branch?.organization_id || !branch?.branch_id) return message('Choose an approved branch to continue.', 'warning');
        state.organizationId = branch.organization_id;
        state.branchId = branch.branch_id;
        state.branchName = branch.branch_name || 'Selected branch';
        byId('safeguarding-branch').textContent = state.branchName;
        if (!state.busy) void load().catch(error => message(error?.message || 'Could not load this branch.', 'error'));
    });

    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', initialize, { once: true });
    else void initialize();
})();
