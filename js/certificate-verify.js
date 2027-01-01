'use strict';

(function () {
    const client = window.sbClient || window.supabaseClient;
    const byId = id => document.getElementById(id);
    const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

    function node(tag, className, value) {
        const element = document.createElement(tag);
        if (className) element.className = className;
        if (value !== undefined && value !== null) element.textContent = String(value);
        return element;
    }

    function setStatus(message, kind = 'info') {
        const host = byId('certificate-verify-status');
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
        byId('certificate-verify-submit').disabled = value;
        byId('certificate-verify-clear').disabled = value;
        byId('certificate-verification-token').disabled = value;
    }

    function formatDate(value) {
        if (!value) return 'Not recorded';
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return 'Not recorded';
        return new Intl.DateTimeFormat(undefined, { dateStyle: 'long' }).format(date);
    }

    async function verify(event) {
        if (event) event.preventDefault();
        const token = byId('certificate-verification-token').value.trim().toLowerCase();

        byId('certificate-verify-result').replaceChildren();
        byId('certificate-verify-result').classList.add('hidden');

        if (!uuidPattern.test(token)) {
            setStatus('Enter a valid certificate verification code in UUID format.', 'warning');
            return;
        }
        if (!client?.rpc) {
            setStatus('The verification service is unavailable. Please try again later.', 'error');
            return;
        }

        setBusy(true);
        try {
            const { data, error } = await client.rpc('verify_discipleship_certificate', {
                p_verification_token: token
            });
            if (error) throw error;
            renderResult(data || { status: 'not_found' });
        } catch (error) {
            console.error('Public certificate verification failed:', error);
            setStatus('The verification service could not complete this request. Please try again later.', 'error');
        } finally {
            setBusy(false);
        }
    }

    function renderResult(result) {
        const host = byId('certificate-verify-result');
        host.replaceChildren();

        switch (result.status) {
            case 'valid': {
                const card = node('article', 'overflow-hidden rounded-3xl border border-emerald-200 bg-white shadow-sm');
                const banner = node('div', 'bg-emerald-50 px-6 py-5 text-center');
                banner.appendChild(node('div', 'text-3xl text-emerald-700', '✓'));
                banner.appendChild(node('p', 'mt-2 text-xs font-extrabold uppercase tracking-[.2em] text-emerald-800', 'Certificate verified'));
                banner.appendChild(node('h2', 'mt-2 text-2xl font-extrabold text-slate-900', 'Valid certificate'));
                card.appendChild(banner);

                const body = node('div', 'space-y-4 p-6 sm:p-8');
                const fields = [
                    ['Learner name', result.learner_display_name],
                    ['Course', result.course_title],
                    ['Course version', result.course_version_number],
                    ['Issuing church', result.issuing_church_name],
                    ['Date issued', formatDate(result.issued_at)]
                ];
                fields.forEach(([label, value]) => {
                    const row = node('div', 'border-b border-slate-100 pb-3 last:border-0');
                    row.appendChild(node('p', 'text-[11px] font-bold uppercase tracking-wide text-slate-500', label));
                    row.appendChild(node('p', 'mt-1 break-words text-sm font-semibold text-slate-900', value ?? 'Not recorded'));
                    body.appendChild(row);
                });
                body.appendChild(node('p', 'pt-2 text-xs leading-5 text-slate-500',
                    'This result confirms that the verification code corresponds to a currently issued BelieversMeet Discipleship Academy certificate.'));
                card.appendChild(body);
                host.appendChild(card);
                host.classList.remove('hidden');
                setStatus('The supplied verification code matches a currently issued certificate.', 'success');
                return;
            }
            case 'revoked':
                setStatus('This certificate has been revoked. It is no longer valid.', 'warning');
                break;
            case 'replaced':
                setStatus('This certificate has been replaced. The original verification code is no longer valid.', 'warning');
                break;
            case 'rate_limited':
                setStatus('Too many verification requests were received. Please try again later.', 'warning');
                break;
            case 'not_found':
            default:
                setStatus('No valid certificate was found for the supplied verification code.', 'error');
                break;
        }
    }

    byId('certificate-verify-form').addEventListener('submit', verify);
    byId('certificate-verify-clear').addEventListener('click', () => {
        byId('certificate-verification-token').value = '';
        byId('certificate-verify-result').replaceChildren();
        byId('certificate-verify-result').classList.add('hidden');
        setStatus('', 'info');
        byId('certificate-verification-token').focus();
    });

    const params = new URLSearchParams(window.location.search);
    const token = params.get('token');
    if (token) {
        byId('certificate-verification-token').value = token;
        void verify();
    }
})();
