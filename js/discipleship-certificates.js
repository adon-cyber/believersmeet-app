'use strict';

(function () {
    const client = window.sbClient || window.supabaseClient;
    const state = {
        client,
        organizationId: null,
        branchId: null,
        branchName: '',
        eligibility: [],
        certificates: [],
        adminWorkspace: null,
        busy: false
    };

    const byId = id => document.getElementById(id);

    function node(tag, className, value) {
        const element = document.createElement(tag);
        if (className) element.className = className;
        if (value !== undefined && value !== null) element.textContent = String(value);
        return element;
    }

    function button(label, className, handler) {
        const element = node('button', className, label);
        element.type = 'button';
        element.addEventListener('click', handler);
        return element;
    }

    function setStatus(message, kind = 'info') {
        const host = byId('certificate-page-status');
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

    function setBusy(value) {
        state.busy = value;
        document.querySelectorAll('#certificate-refresh, #certificate-print-all')
            .forEach(control => { control.disabled = value; });
        document.querySelectorAll('#certificate-eligibility-list button, #certificate-wallet-list button, #certificate-admin-section button')
            .forEach(control => { control.disabled = value; });
    }

    async function rpc(name, args) {
        const { data, error } = await state.client.rpc(name, args || {});
        if (error) throw error;
        return data;
    }

    function formatDate(value) {
        if (!value) return 'Not recorded';
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return 'Not recorded';
        return new Intl.DateTimeFormat(undefined, { dateStyle: 'long' }).format(date);
    }

    function tokenUrl(token) {
        return 'certificate-verify.html?token=' + encodeURIComponent(token);
    }

    function renderEligibility() {
        const host = byId('certificate-eligibility-list');
        host.replaceChildren();

        if (!state.eligibility.length) {
            host.appendChild(node('div', 'bm-p43c-card col-span-full p-6 text-sm leading-6 text-slate-600',
                'There are no completed Academy courses in this branch yet. Complete an enrolled course to check certificate eligibility.'));
            return;
        }

        state.eligibility.forEach(item => {
            const card = node('article', 'bm-p43c-card flex min-w-0 flex-col p-5');
            card.appendChild(node('p', 'text-xs font-bold uppercase tracking-wide text-amber-700', 'Completed course'));
            card.appendChild(node('h3', 'mt-1 text-lg font-extrabold text-slate-900', item.course_title || 'Academy course'));
            card.appendChild(node('p', 'mt-1 text-xs text-slate-500', 'Course version ' + item.version_number));

            const progress = Number(item.completed_lessons) || 0;
            const total = Number(item.total_lessons) || 0;
            card.appendChild(node('p', 'mt-4 text-sm font-semibold text-slate-700',
                progress + ' of ' + total + ' required lessons completed'));

            const requirements = node('div', 'mt-3 space-y-2');
            const lessonsDone = total > 0 && progress === total;
            const lessonLine = node('p', 'text-xs leading-5 ' + (lessonsDone ? 'text-emerald-800' : 'text-amber-800'),
                (lessonsDone ? '✓ ' : '• ') + 'All required lessons completed');
            requirements.appendChild(lessonLine);

            if (item.assessment_required) {
                requirements.appendChild(node('p', 'text-xs leading-5 ' +
                    (item.latest_assessment_passed === true ? 'text-emerald-800' : 'text-amber-800'),
                    (item.latest_assessment_passed === true ? '✓ ' : '• ') +
                    'Latest knowledge assessment ' +
                    (item.latest_assessment_passed === true ? 'passed' : 'not yet passed')));
            } else {
                requirements.appendChild(node('p', 'text-xs leading-5 text-slate-500',
                    'No separate knowledge assessment is required for this course version.'));
            }
            card.appendChild(requirements);

            if (item.certificate_status === 'issued') {
                card.appendChild(node('p', 'mt-4 w-fit rounded-full bg-emerald-50 px-3 py-1 text-xs font-bold text-emerald-800',
                    'Certificate issued'));
            } else if (item.certificate_status === 'revoked' || item.certificate_status === 'replaced') {
                card.appendChild(node('p', 'mt-4 w-fit rounded-full bg-slate-100 px-3 py-1 text-xs font-bold capitalize text-slate-700',
                    'Certificate ' + item.certificate_status));
                card.appendChild(node('p', 'mt-2 text-xs leading-5 text-slate-500',
                    'A closed certificate cannot be directly reissued. A replacement request must be reviewed by the church.'));
            } else if (item.eligible === true) {
                card.appendChild(button('Issue my certificate',
                    'bm-p43c-button mt-5 w-full rounded-xl bg-amber-700 px-4 py-2.5 text-sm font-extrabold text-white hover:bg-amber-800',
                    () => issueCertificate(item.enrolment_id)));
            } else {
                card.appendChild(node('p', 'mt-4 rounded-xl bg-amber-50 px-3 py-2 text-xs leading-5 text-amber-900',
                    'Certificate eligibility requirements are not yet complete.'));
            }
            host.appendChild(card);
        });
    }

    function renderWallet() {
        const host = byId('certificate-wallet-list');
        host.replaceChildren();

        if (!state.certificates.length) {
            host.appendChild(node('div', 'bm-p43c-card col-span-full p-6 text-sm leading-6 text-slate-600',
                'Your certificate wallet is empty. Completed eligible courses will appear here after you issue a certificate.'));
            return;
        }

        state.certificates.forEach(certificate => {
            const card = node('article', 'bm-p43c-card flex min-w-0 flex-col overflow-hidden');
            const banner = node('div', 'border-b border-amber-200 bg-gradient-to-r from-amber-50 via-white to-yellow-50 p-5 text-center');
            banner.appendChild(node('p', 'text-[11px] font-extrabold uppercase tracking-[.22em] text-amber-700', 'BelieversMeet Discipleship Academy'));
            banner.appendChild(node('div', 'my-3 text-3xl text-amber-700', '✦'));
            banner.appendChild(node('h3', 'text-xl font-extrabold tracking-tight text-slate-900', 'Certificate of Completion'));
            card.appendChild(banner);

            const body = node('div', 'flex flex-1 flex-col p-5');
            body.appendChild(node('p', 'text-center text-xs text-slate-500', 'This certifies that'));
            body.appendChild(node('p', 'mt-1 text-center text-xl font-extrabold text-slate-900', certificate.learner_display_name || 'Learner'));
            body.appendChild(node('p', 'mt-3 text-center text-xs text-slate-500', 'has completed the course'));
            body.appendChild(node('p', 'mt-1 text-center text-lg font-extrabold text-amber-900', certificate.course_title || 'Academy course'));
            body.appendChild(node('p', 'mt-1 text-center text-xs text-slate-500',
                'Course version ' + certificate.course_version_number));
            body.appendChild(node('p', 'mt-4 text-center text-sm font-semibold text-slate-700', certificate.issuing_church_name || 'Issuing church'));
            body.appendChild(node('p', 'mt-1 text-center text-xs text-slate-500', 'Issued ' + formatDate(certificate.issued_at)));

            const statusClass = certificate.certificate_status === 'issued'
                ? 'mt-5 mx-auto w-fit rounded-full bg-emerald-50 px-3 py-1 text-xs font-bold uppercase text-emerald-800'
                : 'mt-5 mx-auto w-fit rounded-full bg-slate-100 px-3 py-1 text-xs font-bold uppercase text-slate-700';
            body.appendChild(node('span', statusClass, certificate.certificate_status || 'unknown'));

            const actions = node('div', 'mt-auto pt-5');
            if (certificate.certificate_status === 'issued' && certificate.verification_token) {
                const link = node('a', 'bm-p43c-button block rounded-xl bg-amber-700 px-4 py-2.5 text-center text-sm font-extrabold text-white hover:bg-amber-800',
                    'Open public verification');
                link.href = tokenUrl(certificate.verification_token);
                link.target = '_blank';
                link.rel = 'noopener noreferrer';
                actions.appendChild(link);

                actions.appendChild(button('Copy verification link',
                    'bm-p43c-button mt-2 w-full rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-bold text-slate-700 hover:bg-slate-50 bm-p43c-no-print',
                    async () => {
                        try {
                            await navigator.clipboard.writeText(new URL(tokenUrl(certificate.verification_token), window.location.href).href);
                            setStatus('Your certificate verification link has been copied.', 'success');
                        } catch {
                            setStatus('The browser could not copy the link. Open the verification page and copy its address.', 'warning');
                        }
                    }));

                actions.appendChild(button('Request replacement',
                    'bm-p43c-button mt-2 w-full rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-bold text-slate-700 hover:bg-slate-50 bm-p43c-no-print',
                    () => requestReplacement(certificate.certificate_id)));
            } else {
                actions.appendChild(node('p', 'text-center text-xs leading-5 text-slate-500',
                    'This certificate remains in your private history, but its former verification link is closed.'));
            }

            actions.appendChild(button('Print certificate',
                'bm-p43c-button mt-2 w-full rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-bold text-slate-700 hover:bg-slate-50 bm-p43c-no-print',
                () => window.print()));
            body.appendChild(actions);
            card.appendChild(body);
            host.appendChild(card);
        });
    }

    function renderAdminWorkspace() {
        const section = byId('certificate-admin-section');
        const requestHost = byId('certificate-admin-requests');
        const issuedHost = byId('certificate-admin-issued');
        requestHost.replaceChildren();
        issuedHost.replaceChildren();

        if (!state.adminWorkspace) {
            section.classList.add('hidden');
            return;
        }

        section.classList.remove('hidden');
        const requests = Array.isArray(state.adminWorkspace.pending_replacement_requests)
            ? state.adminWorkspace.pending_replacement_requests : [];
        const issued = Array.isArray(state.adminWorkspace.certificates)
            ? state.adminWorkspace.certificates : [];

        if (!requests.length) {
            requestHost.appendChild(node('div', 'bm-p43c-card p-5 text-sm text-slate-600',
                'There are no pending replacement requests for this branch.'));
        } else {
            requests.forEach(request => {
                const card = node('article', 'bm-p43c-card p-5');
                card.appendChild(node('p', 'text-xs font-bold uppercase tracking-wide text-indigo-700', request.course_title || 'Academy course'));
                card.appendChild(node('h4', 'mt-1 text-base font-extrabold text-slate-900', request.learner_display_name || 'Learner'));
                card.appendChild(node('p', 'mt-2 text-sm leading-6 text-slate-600', request.request_reason || 'No reason supplied.'));
                card.appendChild(node('p', 'mt-2 text-xs text-slate-500', 'Requested ' + formatDate(request.requested_at)));

                const actions = node('div', 'mt-4 flex flex-wrap gap-2');
                actions.appendChild(button('Approve replacement',
                    'bm-p43c-button rounded-xl bg-indigo-700 px-4 py-2 text-sm font-bold text-white hover:bg-indigo-800',
                    () => reviewReplacement(request.request_id, 'approve')));
                actions.appendChild(button('Decline request',
                    'bm-p43c-button rounded-xl border border-slate-300 bg-white px-4 py-2 text-sm font-bold text-slate-700 hover:bg-slate-50',
                    () => reviewReplacement(request.request_id, 'decline')));
                card.appendChild(actions);
                requestHost.appendChild(card);
            });
        }

        if (!issued.length) {
            issuedHost.appendChild(node('div', 'bm-p43c-card p-5 text-sm text-slate-600',
                'There are no currently issued certificates in this branch.'));
        } else {
            issued.forEach(certificate => {
                const card = node('article', 'bm-p43c-card flex flex-wrap items-center justify-between gap-4 p-5');
                const details = node('div', 'min-w-0');
                details.appendChild(node('h4', 'text-sm font-extrabold text-slate-900', certificate.learner_display_name || 'Learner'));
                details.appendChild(node('p', 'mt-1 text-sm text-slate-700', certificate.course_title || 'Academy course'));
                details.appendChild(node('p', 'mt-1 text-xs text-slate-500',
                    'Version ' + certificate.course_version_number + ' · Issued ' + formatDate(certificate.issued_at)));
                card.appendChild(details);
                card.appendChild(button('Revoke certificate',
                    'bm-p43c-button rounded-xl border border-rose-200 bg-rose-50 px-3 py-2 text-xs font-bold text-rose-800 hover:bg-rose-100',
                    () => revokeCertificate(certificate.certificate_id)));
                issuedHost.appendChild(card);
            });
        }
    }

    async function loadPage() {
        const [eligibility, certificates] = await Promise.all([
            rpc('list_my_discipleship_certificate_eligibility', {
                p_church_id: state.branchId
            }),
            rpc('list_my_discipleship_certificates')
        ]);

        state.eligibility = Array.isArray(eligibility) ? eligibility : [];
        state.certificates = Array.isArray(certificates) ? certificates : [];
        renderEligibility();
        renderWallet();

        try {
            const workspace = await rpc('list_my_discipleship_certificate_admin_workspace', {
                p_church_id: state.branchId
            });
            state.adminWorkspace = workspace;
        } catch (error) {
            state.adminWorkspace = null;
            if (error?.code && error.code !== '42501') {
                console.warn('Certificate administration workspace is unavailable:', error.message);
            }
        }
        renderAdminWorkspace();
    }

    async function refresh() {
        if (state.busy) return;
        setBusy(true);
        try {
            await loadPage();
            setStatus('', 'info');
        } catch (error) {
            console.error('Certificate wallet could not refresh:', error);
            setStatus(error?.message || 'Your certificate wallet could not be refreshed.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function issueCertificate(enrolmentId) {
        if (state.busy || !enrolmentId) return;
        if (!window.confirm('Issue your certificate for this completed course? The certificate will include your name, course version, issuing church and issue date.')) return;
        setBusy(true);
        try {
            const result = await rpc('issue_my_discipleship_certificate', {
                p_enrolment_id: enrolmentId
            });
            if (!['issued', 'already_issued'].includes(result?.status)) {
                throw new Error('The certificate issuance response was incomplete.');
            }
            setStatus(result.status === 'issued'
                ? 'Your certificate has been issued. You can open its public verification link from your wallet.'
                : 'Your certificate is already issued and remains available in your wallet.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Certificate issuance failed:', error);
            setStatus(error?.message || 'The certificate could not be issued.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function requestReplacement(certificateId) {
        if (state.busy || !certificateId) return;
        const reason = window.prompt('Why do you need a replacement certificate? Do not include private pastoral or counselling information.');
        if (reason === null) return;
        if (reason.trim().length < 5) {
            setStatus('Enter a replacement request reason of at least five characters.', 'warning');
            return;
        }
        setBusy(true);
        try {
            const result = await rpc('request_my_discipleship_certificate_replacement', {
                p_certificate_id: certificateId,
                p_reason: reason.trim()
            });
            setStatus(result?.status === 'already_requested'
                ? 'A replacement request for this certificate is already pending review.'
                : 'Your replacement request has been sent to the authorized branch team.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Certificate replacement request failed:', error);
            setStatus(error?.message || 'Your replacement request could not be submitted.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function reviewReplacement(requestId, decision) {
        if (state.busy || !requestId) return;
        const reason = window.prompt(decision === 'approve'
            ? 'Why is this certificate replacement approved?'
            : 'Why is this certificate replacement declined?');
        if (reason === null) return;
        if (reason.trim().length < 5) {
            setStatus('Enter a decision reason of at least five characters.', 'warning');
            return;
        }
        setBusy(true);
        try {
            await rpc('review_my_discipleship_certificate_replacement', {
                p_request_id: requestId,
                p_decision: decision,
                p_reason: reason.trim()
            });
            setStatus(decision === 'approve'
                ? 'The old verification token has been closed and a replacement certificate issued.'
                : 'The replacement request was declined. The existing certificate remains unchanged.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Certificate replacement review failed:', error);
            setStatus(error?.message || 'The certificate replacement decision could not be saved.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function revokeCertificate(certificateId) {
        if (state.busy || !certificateId) return;
        const reason = window.prompt('Why is this issued certificate being revoked? The public verifier will immediately show revoked status only.');
        if (reason === null) return;
        if (reason.trim().length < 5) {
            setStatus('Enter a revocation reason of at least five characters.', 'warning');
            return;
        }
        if (!window.confirm('Revoke this certificate now? This action is audited and its public verification will immediately be closed.')) return;
        setBusy(true);
        try {
            await rpc('revoke_my_discipleship_certificate', {
                p_certificate_id: certificateId,
                p_reason: reason.trim()
            });
            setStatus('The certificate was revoked. Its verification token no longer confirms a valid certificate.', 'success');
            await loadPage();
        } catch (error) {
            console.error('Certificate revocation failed:', error);
            setStatus(error?.message || 'The certificate could not be revoked.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function initialize() {
        if (!state.client?.auth) {
            setStatus('BelieversMeet could not connect to the Academy. Refresh or sign in again.', 'error');
            return;
        }

        try {
            const { data, error } = await state.client.auth.getUser();
            if (error) throw error;
            if (!data?.user) {
                window.location.replace('login.html');
                return;
            }

            if (window.BelieversMeetBranchContextReady) await window.BelieversMeetBranchContextReady;
            const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
            if (!branch?.organization_id || !branch?.branch_id) {
                throw new Error('Choose an approved organization branch from the shared workspace selector.');
            }

            state.organizationId = branch.organization_id;
            state.branchId = branch.branch_id;
            state.branchName = branch.branch_name || 'Selected branch';
            byId('certificate-branch-label').textContent = state.branchName;
            await refresh();
        } catch (error) {
            console.error('Certificate wallet could not initialize:', error);
            setStatus(error?.message || 'The certificate wallet could not be loaded.', 'error');
        }
    }

    byId('certificate-refresh').addEventListener('click', refresh);
    byId('certificate-print-all').addEventListener('click', () => window.print());

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        void initialize();
    }

    window.addEventListener('bm:active-branch-changed', () => {
        const branch = window.BelieversMeetBranchContext?.getSelectedBranch?.();
        if (!branch?.organization_id || !branch?.branch_id) {
            setStatus('Choose an approved branch to review certificate eligibility.', 'warning');
            return;
        }
        state.organizationId = branch.organization_id;
        state.branchId = branch.branch_id;
        state.branchName = branch.branch_name || 'Selected branch';
        byId('certificate-branch-label').textContent = state.branchName;
        void refresh();
    });
})();
