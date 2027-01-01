'use strict';

(function () {
    const client = window.sbClient || window.supabaseClient;
    const state = { client, userId: null, organizationId: null, branchId: null, branchName: '', members: [], busy: false };
    const byId = id => document.getElementById(id);

    function node(tag, className, value) {
        const el = document.createElement(tag);
        if (className) el.className = className;
        if (value !== undefined && value !== null) el.textContent = String(value);
        return el;
    }

    function button(label, className, handler) {
        const el = node('button', className, label);
        el.type = 'button';
        el.addEventListener('click', handler);
        return el;
    }

    function message(value, type = 'info') {
        const host = byId('safeguarding-status');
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

    function date(value) {
        if (!value) return 'Not recorded';
        const parsed = new Date(value);
        return Number.isNaN(parsed.getTime())
            ? 'Not recorded'
            : new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(parsed);
    }

    function statusPill(status) {
        const classes = {
            verified: 'bg-emerald-100 text-emerald-800',
            pending: 'bg-amber-100 text-amber-800',
            revoked: 'bg-rose-100 text-rose-800',
            not_verified: 'bg-slate-100 text-slate-700'
        };
        const label = ({ not_verified: 'Not verified', pending: 'Awaiting second attestation' })[status] || status;
        return node('span', 'inline-flex w-fit rounded-full px-3 py-1 text-xs font-extrabold ' + (classes[status] || classes.not_verified), label);
    }

    function render() {
        const host = byId('safeguarding-members');
        host.replaceChildren();
        if (!state.members.length) {
            host.appendChild(node('div', 'bm-safeguarding-card col-span-full p-6 text-sm text-slate-600',
                'No active branch members are available in this register.'));
            return;
        }

        state.members.forEach(member => {
            const card = node('article', 'bm-safeguarding-card flex min-w-0 flex-col p-5');
            const heading = node('div', 'flex items-start justify-between gap-3');
            heading.appendChild(node('h3', 'min-w-0 break-words font-extrabold text-slate-900', member.display_name || 'Branch member'));
            heading.appendChild(statusPill(member.verification_status));
            card.appendChild(heading);

            const audit = node('div', 'mt-4 space-y-2 text-xs leading-5 text-slate-600');
            audit.appendChild(node('p', '', 'First attestation: ' + (member.first_attestor_name || 'Not recorded') + ' · ' + date(member.first_attested_at)));
            if (member.second_attestor_name) {
                audit.appendChild(node('p', '', 'Second attestation: ' + member.second_attestor_name + ' · ' + date(member.second_attested_at)));
            }
            if (member.verified_at) audit.appendChild(node('p', '', 'Verified: ' + date(member.verified_at)));
            if (member.revoked_at) audit.appendChild(node('p', '', 'Revoked: ' + date(member.revoked_at)));
            card.appendChild(audit);

            if (member.verification_status === 'pending') {
                if (member.first_attestor_active === false) {
                    card.appendChild(node('p', 'mt-4 rounded-xl bg-amber-50 p-3 text-xs leading-5 text-amber-900',
                        'The first reviewer no longer has an active Branch Admin assignment. Cancel this pending review and restart with a current reviewer.'));
                } else if (member.first_attestor_user_id === state.userId) {
                    card.appendChild(node('p', 'mt-4 rounded-xl bg-amber-50 p-3 text-xs leading-5 text-amber-900',
                        'You recorded the first attestation. A different active Branch Admin must complete the independent review.'));
                } else {
                    card.appendChild(button('Confirm adult eligibility',
                        'bm-safeguarding-button mt-4 rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-bold text-white hover:bg-blue-800',
                        () => attest(member.user_id, member.display_name, true)));
                }
                card.appendChild(button('Cancel pending review',
                    'bm-safeguarding-button mt-2 rounded-xl border border-amber-300 bg-amber-50 px-4 py-2.5 text-sm font-bold text-amber-900 hover:bg-amber-100',
                    () => cancelPending(member.user_id, member.display_name)));
            } else if (member.verification_status === 'not_verified' || member.verification_status === 'revoked') {
                card.appendChild(button(member.verification_status === 'revoked' ? 'Start re-verification' : 'Record first attestation',
                    'bm-safeguarding-button mt-4 rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-bold text-white hover:bg-blue-800',
                    () => attest(member.user_id, member.display_name, false)));
            } else if (member.verification_status === 'verified') {
                const select = node('select', 'mt-4 w-full rounded-xl border border-slate-300 bg-white px-3 py-2 text-sm text-slate-700');
                select.setAttribute('aria-label', 'Select revocation reason for ' + (member.display_name || 'member'));
                [
                    ['', 'Select a revocation reason'],
                    ['incorrect_attestation', 'Incorrect attestation'],
                    ['member_ineligible', 'Member no longer meets the eligibility requirement'],
                    ['administrative_correction', 'Administrative correction']
                ].forEach(([value, label]) => {
                    const option = node('option', '', label);
                    option.value = value;
                    select.appendChild(option);
                });
                card.appendChild(select);
                card.appendChild(button('Revoke adult verification',
                    'bm-safeguarding-button mt-2 rounded-xl border border-rose-200 bg-rose-50 px-4 py-2.5 text-sm font-bold text-rose-800 hover:bg-rose-100',
                    () => revoke(member.user_id, member.display_name, select.value)));
            }

            host.appendChild(card);
        });
    }

    async function load() {
        if (!state.branchId) return;
        const result = await rpc('list_my_discipleship_adult_verification_workspace', {
            p_church_id: state.branchId
        });
        state.members = Array.isArray(result?.members) ? result.members : [];
        render();
    }

    async function attest(userId, displayName, isSecond) {
        if (state.busy) return;
        const wording = isSecond
            ? 'Confirm that you have independently reviewed this member under the church safeguarding process and attest that the member is at least 18.'
            : 'Record that you have verified this member is at least 18 under the church safeguarding process.';
        if (!window.confirm(wording + '\n\nNo date of birth or identity-document details will be stored.')) return;

        state.busy = true;
        try {
            const result = await rpc('record_my_discipleship_adult_attestation', {
                p_church_id: state.branchId,
                p_user_id: userId
            });
            await load();
            message(
                result?.status === 'verified'
                    ? displayName + ' now has verified adult eligibility after two different Branch Admin attestations.'
                    : result?.status === 'already_verified'
                        ? displayName + ' is already verified.'
                        : 'Your attestation was recorded. A different active Branch Admin must complete the second attestation.',
                'success'
            );
        } catch (error) {
            message(error?.message || 'The attestation could not be recorded.', 'error');
        } finally {
            state.busy = false;
        }
    }

    async function cancelPending(userId, displayName) {
        if (state.busy) return;
        if (!window.confirm('Cancel the pending adult eligibility review for ' + displayName + '? A fresh first attestation will be required.')) return;
        state.busy = true;
        try {
            await rpc('revoke_my_discipleship_adult_verification', {
                p_church_id: state.branchId,
                p_user_id: userId,
                p_revocation_code: 'administrative_correction'
            });
            await load();
            message('The pending review was cancelled. Start a fresh two-admin review with currently active Branch Admins.', 'success');
        } catch (error) {
            message(error?.message || 'The pending review could not be cancelled.', 'error');
        } finally {
            state.busy = false;
        }
    }

    async function revoke(userId, displayName, reason) {
        if (state.busy) return;
        if (!reason) return message('Select a revocation reason first.', 'warning');
        if (!window.confirm('Revoke adult eligibility for ' + displayName + '? This immediately blocks new P4.3 mentorship, assessment and certificate actions in this branch.')) return;
        state.busy = true;
        try {
            await rpc('revoke_my_discipleship_adult_verification', {
                p_church_id: state.branchId,
                p_user_id: userId,
                p_revocation_code: reason
            });
            await load();
            message('Adult eligibility was revoked. P4.3 participation is blocked immediately in this branch.', 'success');
        } catch (error) {
            message(error?.message || 'The verification could not be revoked.', 'error');
        } finally {
            state.busy = false;
        }
    }

    async function initialize() {
        if (!state.client?.auth) {
            message('BelieversMeet could not connect. Refresh or sign in again.', 'error');
            return;
        }
        try {
            const { data, error } = await state.client.auth.getUser();
            if (error) throw error;
            if (!data?.user) {
                window.location.replace('login.html');
                return;
            }
            state.userId = data.user.id;
            if (window.BelieversMeetBranchContextReady) await window.BelieversMeetBranchContextReady;
            const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
            if (!branch?.organization_id || !branch?.branch_id) {
                throw new Error('Select an active organization branch before opening the safeguarding workspace.');
            }
            state.organizationId = branch.organization_id;
            state.branchId = branch.branch_id;
            state.branchName = branch.branch_name || 'Selected branch';
            byId('safeguarding-branch').textContent = state.branchName;
            await load();
        } catch (error) {
            console.error('Discipleship safeguarding workspace could not initialize:', error);
            message(error?.message || 'Only an active Branch Admin can view this safeguarding workspace.', 'error');
            byId('safeguarding-members').replaceChildren(
                node('div', 'bm-safeguarding-card col-span-full p-6 text-sm text-slate-600',
                    'The selected account does not have permission to view this branch register.')
            );
        }
    }

    byId('safeguarding-refresh').addEventListener('click', async () => {
        try {
            await load();
            message('The branch verification register is up to date.', 'success');
        } catch (error) {
            message(error?.message || 'Refresh failed.', 'error');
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
        byId('safeguarding-branch').textContent = state.branchName;
        void load().catch(error => message(error?.message || 'Could not load the selected branch register.', 'error'));
    });
})();
