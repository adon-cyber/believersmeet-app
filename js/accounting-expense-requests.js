/*
 * BelieversMeet Accounting — Expense Requests V1
 *
 * The browser reads through church-scoped RLS and performs every lifecycle
 * mutation through the SECURITY DEFINER RPC contract. No table writes occur here.
 */
(() => {
    'use strict';

    const panel = document.getElementById('expense-requests-workspace');
    if (!panel) return;

    const state = {
        client: null,
        user: null,
        churchId: null,
        permissions: {},
        settings: null,
        currencyMeta: null,
        accounts: [],
        funds: [],
        departments: [],
        requests: [],
        selectedId: null,
        editingId: null,
        busy: false
    };

    const $ = (id) => document.getElementById(id);
    const permissionKeys = [
        'accounting.expenses.read',
        'accounting.expenses.create',
        'accounting.expenses.submit',
        'accounting.expenses.approve'
    ];

    function escapeHtml(value) {
        return String(value ?? '').replace(/[&<>"']/g, (character) => ({
            '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
        })[character]);
    }

    function hasPermission(key) {
        return state.permissions[key] === true;
    }

    function setMessage(message, kind = 'info') {
        const element = $('expense-message');
        if (!element) return;
        if (!message) {
            element.className = 'hidden';
            element.textContent = '';
            return;
        }
        const colours = kind === 'error'
            ? 'border-rose-800 bg-rose-950/30 text-rose-100'
            : kind === 'success'
                ? 'border-emerald-800 bg-emerald-950/30 text-emerald-100'
                : kind === 'warning'
                    ? 'border-amber-800 bg-amber-950/25 text-amber-100'
                    : 'border-blue-800 bg-blue-950/25 text-blue-100';
        element.className = 'mb-4 rounded-xl border px-4 py-3 text-sm ' + colours;
        element.textContent = message;
    }

    function setBusy(value) {
        state.busy = value;
        panel.querySelectorAll('button, input, select, textarea').forEach((element) => {
            if (element.id === 'expense-refresh') return;
            if (value) {
                element.dataset.disabledBeforeBusy = element.disabled ? 'true' : 'false';
                element.disabled = true;
            } else {
                element.disabled = element.dataset.disabledBeforeBusy === 'true';
                delete element.dataset.disabledBeforeBusy;
            }
        });
        const saveButton = $('expense-save-button');
        if (saveButton) saveButton.textContent = value ? 'Saving…' : (state.editingId ? 'Save changes' : 'Save draft');
    }

    function localDateISO(date = new Date()) {
        return date.getFullYear() + '-' +
            String(date.getMonth() + 1).padStart(2, '0') + '-' +
            String(date.getDate()).padStart(2, '0');
    }

    function formatDate(value) {
        if (!value) return '—';
        const date = new Date(String(value).slice(0, 10) + 'T00:00:00');
        return Number.isNaN(date.getTime())
            ? '—'
            : new Intl.DateTimeFormat(undefined, { day: 'numeric', month: 'short', year: 'numeric' }).format(date);
    }

    function formatDateTime(value) {
        if (!value) return '—';
        const date = new Date(value);
        return Number.isNaN(date.getTime())
            ? '—'
            : new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(date);
    }

    function formatMoney(value, currency) {
        if (!Number.isFinite(Number(value))) return '—';
        const code = String(currency || '').trim().toUpperCase();
        if (state.currencyMeta) {
            try { return state.currencyMeta.format(Number(value), code); } catch (_) { /* use ISO-aware fallback */ }
        }
        // Review-only roles may not have accounting.currencies.read. The
        // browser's Intl currency defaults still apply ISO minor-unit digits.
        if (/^[A-Z]{3}$/.test(code)) {
            try {
                return new Intl.NumberFormat(undefined, {
                    style: 'currency',
                    currency: code
                }).format(Number(value));
            } catch (_) { /* malformed or unsupported currency code */ }
        }
        return Number(value).toLocaleString(undefined, { maximumFractionDigits: 4 }) + (code ? ' ' + code : '');
    }

    function statusBadge(status) {
        const value = String(status || '').toLowerCase();
        const style = {
            draft: 'border-slate-300 bg-slate-100 text-slate-700',
            submitted: 'border-blue-200 bg-blue-50 text-blue-800',
            returned: 'border-amber-200 bg-amber-50 text-amber-800',
            rejected: 'border-rose-200 bg-rose-50 text-rose-800',
            approved: 'border-emerald-200 bg-emerald-50 text-emerald-800'
        }[value] || 'border-slate-300 bg-slate-100 text-slate-700';
        return '<span class="inline-flex rounded-full border px-2.5 py-1 text-xs font-semibold ' +
            style + '">' + escapeHtml(value.replace(/_/g, ' ')) + '</span>';
    }

    async function waitForClient() {
        for (let attempt = 0; attempt < 40; attempt += 1) {
            const client = window.sbClient || window.supabaseClient;
            if (client?.auth && typeof client.from === 'function' && typeof client.rpc === 'function') return client;
            await new Promise((resolve) => window.setTimeout(resolve, 100));
        }
        throw new Error('Supabase did not initialize. Check js/supabase-config.js.');
    }

    async function authorize() {
        state.client = await waitForClient();
        const authResult = await state.client.auth.getUser();
        if (authResult.error || !authResult.data?.user) {
            window.location.replace('login.html');
            return false;
        }
        state.user = authResult.data.user;

        const profileResult = await state.client.from('profiles')
            .select('id, church_id')
            .eq('id', state.user.id)
            .maybeSingle();
        if (profileResult.error) throw new Error('Could not verify your church profile: ' + profileResult.error.message);
        if (!profileResult.data) throw new Error('Your BelieversMeet profile is unavailable.');

        const adminResult = await state.client.rpc('is_super_admin');
        const verifiedSuperAdmin = !adminResult.error && adminResult.data === true;
        const requestedChurchId = new URLSearchParams(window.location.search).get('church_id');
        state.churchId = requestedChurchId && verifiedSuperAdmin ? requestedChurchId : profileResult.data.church_id;
        if (!state.churchId) throw new Error('Your account has no church context for Expense Requests.');

        const results = await Promise.all(permissionKeys.map(async (key) => {
            const result = await state.client.rpc('has_church_financial_permission', {
                p_church_id: state.churchId,
                p_permission_key: key
            });
            if (result.error) throw new Error('Could not verify ' + key + ': ' + result.error.message);
            return [key, result.data === true];
        }));
        state.permissions = Object.fromEntries(results);
        if (!hasPermission('accounting.expenses.read')) {
            throw new Error('Your account does not have permission to read Expense Requests for this church.');
        }
        panel.classList.remove('hidden');
        return true;
    }

    async function loadLookups() {
        const [settingsResult, accountsResult, fundsResult, departmentsResult] = await Promise.all([
            state.client.from('accounting_settings')
                .select('functional_currency')
                .eq('church_id', state.churchId)
                .maybeSingle(),
            state.client.from('accounting_accounts')
                .select('id, account_code, account_name, account_type, currency_code, is_active, allow_direct_posting')
                .eq('church_id', state.churchId)
                .eq('is_active', true)
                .order('account_code', { ascending: true }),
            state.client.from('accounting_funds')
                .select('id, fund_code, fund_name, is_active')
                .eq('church_id', state.churchId)
                .eq('is_active', true)
                .order('fund_code', { ascending: true }),
            state.client.from('accounting_departments')
                .select('id, department_code, department_name, is_active')
                .eq('church_id', state.churchId)
                .eq('is_active', true)
                .order('department_name', { ascending: true })
        ]);

        for (const result of [settingsResult, accountsResult, fundsResult]) {
            if (result.error) throw new Error('Expense request setup data could not be loaded: ' + result.error.message);
        }
        state.settings = settingsResult.data;
        if (!state.settings?.functional_currency) throw new Error('Church Accounting has no functional currency configured.');

        const currencyHelper = window.BelieversMeetAccountingCurrency;
        if (!currencyHelper?.loadForChurch) throw new Error('The ISO 4217 currency helper is unavailable.');
        state.currencyMeta = await currencyHelper.loadForChurch({
            client: state.client,
            churchId: state.churchId
        });

        state.accounts = (accountsResult.data || []).filter((row) =>
            String(row.account_type).toLowerCase() === 'expense' &&
            row.currency_code === state.settings.functional_currency &&
            row.is_active === true &&
            row.allow_direct_posting === true
        );
        state.funds = fundsResult.data || [];
        state.departments = departmentsResult.error ? [] : (departmentsResult.data || []);

        const currencies = state.currencyMeta.options({ enabledOnly: true });
        $('expense-currency').innerHTML = currencies.map((item) =>
            '<option value="' + escapeHtml(item.currencyCode) + '">' +
            escapeHtml(item.currencyCode + ' · ' + item.currencyName) + '</option>'
        ).join('');
        $('expense-currency').value = state.settings.functional_currency;
        $('expense-functional-currency').textContent = state.settings.functional_currency;

        $('expense-account').innerHTML = '<option value="">Choose expense account</option>' +
            state.accounts.map((account) =>
                '<option value="' + escapeHtml(account.id) + '">' +
                escapeHtml(account.account_code + ' · ' + account.account_name) +
                '</option>'
            ).join('');
        $('expense-fund').innerHTML = '<option value="">Choose fund</option>' +
            state.funds.map((fund) =>
                '<option value="' + escapeHtml(fund.id) + '">' +
                escapeHtml((fund.fund_code ? fund.fund_code + ' · ' : '') + fund.fund_name) +
                '</option>'
            ).join('');
        $('expense-department').innerHTML = '<option value="">No department</option>' +
            state.departments.map((department) =>
                '<option value="' + escapeHtml(department.id) + '">' +
                escapeHtml((department.department_code ? department.department_code + ' · ' : '') + department.department_name) +
                '</option>'
            ).join('');

        $('expense-create-prerequisites').textContent = state.accounts.length && state.funds.length
            ? 'Functional currency: ' + state.settings.functional_currency + '. The server calculates the functional-currency snapshot using the approved spot rate for the expense date.'
            : 'An active direct-posting expense account in ' + state.settings.functional_currency +
                ' and at least one active fund are required before a request can be saved.';
        $('expense-new-request').disabled = !state.accounts.length || !state.funds.length || !currencies.length;
        $('expense-save-button').disabled = $('expense-new-request').disabled;
        updateAmountStep();
    }

    function updateAmountStep() {
        if (!state.currencyMeta || !$('expense-currency')) return;
        const code = $('expense-currency').value;
        try { $('expense-amount').step = state.currencyMeta.step(code); }
        catch (_) { $('expense-amount').step = 'any'; }
    }

    async function loadRequests() {
        const result = await state.client.from('accounting_expense_requests')
            .select('id, church_id, request_reference, expense_date, payee_name, description, amount, currency_code, functional_currency, functional_amount, exchange_rate_id, exchange_rate, exchange_rate_effective_date, expense_account_id, fund_id, department_id, status, created_by, submitted_by, approved_by, created_at, updated_at')
            .eq('church_id', state.churchId)
            .order('expense_date', { ascending: false })
            .order('created_at', { ascending: false })
            .limit(150);
        if (result.error) throw new Error('Expense Requests could not be loaded: ' + result.error.message);
        state.requests = result.data || [];
        renderRequests();
    }

    function requestActions(request) {
        const actions = [];
        const status = String(request.status || '').toLowerCase();
        const isCreator = request.created_by === state.user.id;
        const isSubmitter = request.submitted_by === state.user.id;

        if (hasPermission('accounting.expenses.create') && isCreator && ['draft', 'returned'].includes(status)) {
            actions.push('<button type="button" data-expense-action="edit" data-expense-id="' +
                escapeHtml(request.id) + '" class="rounded-lg border border-slate-300 px-2.5 py-1.5 text-xs font-semibold text-slate-700 hover:bg-slate-100">Edit</button>');
        }
        if (hasPermission('accounting.expenses.submit') && ['draft', 'returned'].includes(status)) {
            actions.push('<button type="button" data-expense-action="submit" data-expense-id="' +
                escapeHtml(request.id) + '" class="rounded-lg border border-blue-200 bg-blue-50 px-2.5 py-1.5 text-xs font-semibold text-blue-800 hover:bg-blue-100">Submit</button>');
        }
        if (hasPermission('accounting.expenses.approve') && status === 'submitted' && !isCreator && !isSubmitter) {
            actions.push('<button type="button" data-expense-action="approve" data-expense-id="' +
                escapeHtml(request.id) + '" class="rounded-lg bg-emerald-600 px-2.5 py-1.5 text-xs font-semibold text-white hover:bg-emerald-700">Approve</button>');
            actions.push('<button type="button" data-expense-action="return" data-expense-id="' +
                escapeHtml(request.id) + '" class="rounded-lg border border-amber-200 bg-amber-50 px-2.5 py-1.5 text-xs font-semibold text-amber-800 hover:bg-amber-100">Return</button>');
            actions.push('<button type="button" data-expense-action="reject" data-expense-id="' +
                escapeHtml(request.id) + '" class="rounded-lg border border-rose-200 bg-rose-50 px-2.5 py-1.5 text-xs font-semibold text-rose-800 hover:bg-rose-100">Reject</button>');
        }
        return actions.join('');
    }

    function renderRequests() {
        const body = $('expense-request-rows');
        if (!state.requests.length) {
            body.innerHTML = '<tr><td colspan="7" class="px-4 py-8 text-center text-sm text-slate-500">No expense requests have been recorded for this church yet.</td></tr>';
            $('expense-request-count').textContent = '0 requests';
            return;
        }
        body.innerHTML = state.requests.map((request) => {
            const selected = request.id === state.selectedId;
            return '<tr class="border-t border-slate-200 ' + (selected ? 'bg-emerald-50/60' : '') + '">' +
                '<td class="px-3 py-3 whitespace-nowrap"><span class="font-semibold text-slate-800">' + escapeHtml(request.request_reference) + '</span><p class="mt-1 text-xs text-slate-500">' + escapeHtml(formatDate(request.expense_date)) + '</p></td>' +
                '<td class="px-3 py-3"><span class="font-semibold text-slate-800">' + escapeHtml(request.payee_name) + '</span><p class="mt-1 max-w-xs truncate text-xs text-slate-500">' + escapeHtml(request.description) + '</p></td>' +
                '<td class="px-3 py-3 whitespace-nowrap text-right"><span class="font-semibold tabular-nums text-slate-800">' + escapeHtml(formatMoney(request.amount, request.currency_code)) + '</span><p class="mt-1 text-xs text-slate-500">Functional: ' + escapeHtml(formatMoney(request.functional_amount, request.functional_currency)) + '</p></td>' +
                '<td class="px-3 py-3 whitespace-nowrap">' + statusBadge(request.status) + '</td>' +
                '<td class="px-3 py-3 whitespace-nowrap text-xs text-slate-500">' + escapeHtml(formatDateTime(request.updated_at)) + '</td>' +
                '<td class="px-3 py-3 whitespace-nowrap"><button type="button" data-expense-action="details" data-expense-id="' + escapeHtml(request.id) + '" class="text-xs font-semibold text-emerald-800 underline underline-offset-2 hover:text-emerald-950">Details</button></td>' +
                '<td class="px-3 py-3"><div class="flex flex-wrap gap-1.5">' + requestActions(request) + '</div></td>' +
                '</tr>';
        }).join('');
        $('expense-request-count').textContent = state.requests.length + (state.requests.length === 150 ? '+ recent requests' : ' requests');
    }

    function renderDetails(request, decisions) {
        const panel = $('expense-request-details');
        if (!request) {
            panel.classList.add('hidden');
            panel.innerHTML = '';
            return;
        }
        const account = state.accounts.find((item) => item.id === request.expense_account_id);
        const fund = state.funds.find((item) => item.id === request.fund_id);
        const department = state.departments.find((item) => item.id === request.department_id);
        const history = decisions.length
            ? decisions.map((item) =>
                '<li class="relative border-l-2 border-emerald-200 pb-4 pl-4 last:pb-0">' +
                '<span class="absolute -left-[5px] top-1 h-2 w-2 rounded-full bg-emerald-600"></span>' +
                '<div class="flex flex-wrap items-center justify-between gap-2"><strong class="text-sm text-slate-800">' + escapeHtml(item.action) + '</strong><span class="text-xs text-slate-500">' + escapeHtml(formatDateTime(item.created_at)) + '</span></div>' +
                '<p class="mt-1 text-xs text-slate-500">' + escapeHtml(item.from_status || 'new') + ' → ' + escapeHtml(item.to_status) + '</p>' +
                (item.reason ? '<p class="mt-1 text-sm text-slate-700">' + escapeHtml(item.reason) + '</p>' : '') +
                '</li>'
            ).join('')
            : '<li class="text-sm text-slate-500">No decision history is available.</li>';

        panel.innerHTML =
            '<div class="flex flex-wrap items-start justify-between gap-3 border-b border-slate-200 pb-4">' +
                '<div><p class="text-xs font-bold uppercase tracking-wider text-emerald-800">Request details</p>' +
                '<h3 class="mt-1 text-lg font-bold text-slate-900">' + escapeHtml(request.request_reference) + '</h3>' +
                '<p class="mt-1 text-sm text-slate-600">' + escapeHtml(request.payee_name) + ' · ' + escapeHtml(formatDate(request.expense_date)) + '</p></div>' +
                '<div class="flex items-center gap-2">' + statusBadge(request.status) +
                '<button type="button" data-expense-action="close-details" class="rounded-lg border border-slate-300 px-3 py-1.5 text-xs font-semibold text-slate-700">Close</button></div>' +
            '</div>' +
            '<p class="mt-4 text-sm leading-6 text-slate-700">' + escapeHtml(request.description) + '</p>' +
            '<div class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-4">' +
                '<div class="rounded-xl bg-slate-50 p-3"><p class="text-xs text-slate-500">Original amount</p><p class="mt-1 font-semibold text-slate-900">' + escapeHtml(formatMoney(request.amount, request.currency_code)) + '</p></div>' +
                '<div class="rounded-xl bg-slate-50 p-3"><p class="text-xs text-slate-500">Functional amount</p><p class="mt-1 font-semibold text-slate-900">' + escapeHtml(formatMoney(request.functional_amount, request.functional_currency)) + '</p></div>' +
                '<div class="rounded-xl bg-slate-50 p-3"><p class="text-xs text-slate-500">Expense account</p><p class="mt-1 text-sm font-semibold text-slate-900">' + escapeHtml(account ? account.account_code + ' · ' + account.account_name : 'Account reference') + '</p></div>' +
                '<div class="rounded-xl bg-slate-50 p-3"><p class="text-xs text-slate-500">Fund / department</p><p class="mt-1 text-sm font-semibold text-slate-900">' + escapeHtml(fund?.fund_name || 'Fund reference') + ' / ' + escapeHtml(department?.department_name || '—') + '</p></div>' +
            '</div>' +
            (request.exchange_rate_id
                ? '<p class="mt-3 text-xs leading-5 text-slate-500">Approved FX snapshot: ' + escapeHtml(String(request.exchange_rate)) +
                    ' · effective ' + escapeHtml(formatDate(request.exchange_rate_effective_date)) +
                    '. The snapshot is revalidated by the server when the reviewer approves.</p>'
                : '<p class="mt-3 text-xs leading-5 text-slate-500">No conversion was required; the request uses the church functional currency.</p>') +
            '<div class="mt-5 rounded-xl border border-amber-200 bg-amber-50 p-3 text-sm leading-5 text-amber-900">Approval records an independent review only. It does not pay or settle the expense and does not create a ledger journal.</div>' +
            '<div class="mt-5"><h4 class="font-semibold text-slate-900">Decision history</h4><ol class="mt-3">' + history + '</ol></div>';
        panel.classList.remove('hidden');
    }

    async function showDetails(requestId) {
        const request = state.requests.find((item) => item.id === requestId);
        if (!request) return;
        state.selectedId = requestId;
        renderRequests();
        const result = await state.client.from('accounting_expense_request_decisions')
            .select('id, actor_user_id, action, from_status, to_status, reason, created_at')
            .eq('church_id', state.churchId)
            .eq('expense_request_id', requestId)
            .order('created_at', { ascending: true })
            .order('id', { ascending: true });
        if (result.error) throw new Error('Decision history could not be loaded: ' + result.error.message);
        renderDetails(request, result.data || []);
    }

    function openForm(request = null) {
        if (!hasPermission('accounting.expenses.create')) return;
        state.editingId = request?.id || null;
        $('expense-form-title').textContent = request ? 'Edit expense request' : 'New expense request';
        $('expense-date').value = request?.expense_date || localDateISO();
        $('expense-payee').value = request?.payee_name || '';
        $('expense-description').value = request?.description || '';
        $('expense-amount').value = request ? String(request.amount) : '';
        $('expense-currency').value = request?.currency_code || state.settings.functional_currency;
        $('expense-account').value = request?.expense_account_id || '';
        $('expense-fund').value = request?.fund_id || '';
        $('expense-department').value = request?.department_id || '';
        $('expense-save-button').textContent = request ? 'Save changes' : 'Save draft';
        $('expense-form-panel').classList.remove('hidden');
        updateAmountStep();
        $('expense-date').focus();
    }

    function closeForm() {
        state.editingId = null;
        $('expense-form').reset();
        $('expense-form-panel').classList.add('hidden');
        $('expense-form-title').textContent = 'New expense request';
        $('expense-save-button').textContent = 'Save draft';
        if (state.settings?.functional_currency) $('expense-currency').value = state.settings.functional_currency;
        updateAmountStep();
    }

    async function saveDraft(event) {
        event.preventDefault();
        if (state.busy || !hasPermission('accounting.expenses.create')) return;
        const data = new FormData($('expense-form'));
        const currency = String(data.get('currency_code') || '').toUpperCase();
        let amount;
        try {
            amount = state.currencyMeta.parseAmount(data.get('amount'), currency, 'Expense amount', false);
        } catch (error) {
            setMessage(error.message, 'error');
            return;
        }

        const commonArgs = {
            p_expense_date: data.get('expense_date'),
            p_payee_name: String(data.get('payee_name') || '').trim(),
            p_description: String(data.get('description') || '').trim(),
            p_amount: amount,
            p_currency_code: currency,
            p_expense_account_id: data.get('expense_account_id'),
            p_fund_id: data.get('fund_id'),
            p_department_id: data.get('department_id') || null
        };
        if (!commonArgs.p_expense_date || !commonArgs.p_expense_account_id || !commonArgs.p_fund_id) {
            setMessage('Enter the expense date and choose an active expense account and fund.', 'error');
            return;
        }
        if (commonArgs.p_payee_name.length < 2 || commonArgs.p_payee_name.length > 160 ||
            commonArgs.p_description.length < 10 || commonArgs.p_description.length > 1000) {
            setMessage('Payee must be 2–160 characters and description 10–1,000 characters.', 'error');
            return;
        }

        setBusy(true);
        try {
            const wasEditing = Boolean(state.editingId);
            let requestId = state.editingId;
            if (requestId) {
                const result = await state.client.rpc('accounting_update_expense_request', {
                    p_expense_request_id: requestId,
                    ...commonArgs
                });
                if (result.error) throw result.error;
            } else {
                const result = await state.client.rpc('accounting_create_expense_request', {
                    p_church_id: state.churchId,
                    ...commonArgs
                });
                if (result.error) throw result.error;
                requestId = result.data;
            }
            closeForm();
            await loadRequests();
            if (requestId) await showDetails(requestId);
            setMessage(wasEditing ? 'Expense request updated.' : 'Expense request draft saved. Review the server-calculated functional amount before submitting.', 'success');
        } catch (error) {
            setMessage(error.message || 'Expense request could not be saved.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function runAction(action, request) {
        if (!request || state.busy) return;
        let functionName;
        let args = { p_expense_request_id: request.id };

        if (action === 'submit') {
            if (!hasPermission('accounting.expenses.submit')) return;
            if (!window.confirm('Submit this expense request for an independent finance review?')) return;
            functionName = 'accounting_submit_expense_request';
        } else if (action === 'approve') {
            if (!hasPermission('accounting.expenses.approve') ||
                request.created_by === state.user.id || request.submitted_by === state.user.id) return;
            if (!window.confirm('Approve this expense request? Approval is not payment or reimbursement settlement.')) return;
            functionName = 'accounting_approve_expense_request';
        } else if (action === 'return' || action === 'reject') {
            if (!hasPermission('accounting.expenses.approve') ||
                request.created_by === state.user.id || request.submitted_by === state.user.id) return;
            const reason = window.prompt(action === 'return'
                ? 'Why are you returning this expense request? Enter at least 10 characters.'
                : 'Why are you rejecting this expense request? Enter at least 10 characters.');
            if (reason === null) return;
            args.p_reason = reason.trim();
            if (args.p_reason.length < 10 || args.p_reason.length > 500) {
                setMessage('A review reason between 10 and 500 characters is required.', 'error');
                return;
            }
            functionName = action === 'return'
                ? 'accounting_return_expense_request'
                : 'accounting_reject_expense_request';
        } else {
            return;
        }

        setBusy(true);
        try {
            const result = await state.client.rpc(functionName, args);
            if (result.error) throw result.error;
            await loadRequests();
            await showDetails(request.id);
            const labels = { submit: 'submitted for review', approve: 'approved', return: 'returned for correction', reject: 'rejected' };
            setMessage('Expense request ' + labels[action] + '. The decision has been recorded in the audit history.', 'success');
        } catch (error) {
            setMessage(error.message || 'The expense request action could not be completed.', 'error');
        } finally {
            setBusy(false);
        }
    }

    async function handleListClick(event) {
        const button = event.target.closest('button[data-expense-action]');
        if (!button) return;
        const action = button.dataset.expenseAction;
        if (action === 'close-details') {
            state.selectedId = null;
            renderRequests();
            renderDetails(null, []);
            return;
        }
        const request = state.requests.find((item) => item.id === button.dataset.expenseId);
        if (!request) return;
        try {
            if (action === 'details') {
                await showDetails(request.id);
            } else if (action === 'edit') {
                if (request.created_by !== state.user.id || !['draft', 'returned'].includes(request.status)) return;
                openForm(request);
            } else {
                await runAction(action, request);
            }
        } catch (error) {
            setMessage(error.message || 'The selected request could not be opened.', 'error');
        }
    }

    async function refresh() {
        $('expense-refresh').disabled = true;
        try {
            await loadRequests();
            if (state.selectedId) {
                const exists = state.requests.some((item) => item.id === state.selectedId);
                if (exists) await showDetails(state.selectedId);
                else renderDetails(null, []);
            }
            setMessage('Expense Requests refreshed.', 'success');
        } catch (error) {
            setMessage(error.message || 'Expense Requests could not be refreshed.', 'error');
        } finally {
            $('expense-refresh').disabled = false;
        }
    }

    async function init() {
        try {
            const authorized = await authorize();
            if (!authorized) return;
            $('expense-new-request').classList.toggle('hidden', !hasPermission('accounting.expenses.create'));
            $('expense-form-panel').classList.add('hidden');
            $('expense-form').addEventListener('submit', saveDraft);
            $('expense-currency').addEventListener('change', updateAmountStep);
            $('expense-new-request').addEventListener('click', () => openForm());
            $('expense-cancel-button').addEventListener('click', closeForm);
            $('expense-refresh').addEventListener('click', refresh);
            $('expense-request-rows').addEventListener('click', handleListClick);
            $('expense-request-details').addEventListener('click', handleListClick);

            if (hasPermission('accounting.expenses.create')) {
                try {
                    await loadLookups();
                } catch (error) {
                    $('expense-new-request').disabled = true;
                    $('expense-save-button').disabled = true;
                    $('expense-create-prerequisites').textContent = error.message;
                    setMessage('Request creation is unavailable until the church currency, expense account and fund setup can be verified. Existing requests remain available for review.', 'warning');
                }
            } else {
                $('expense-create-prerequisites').textContent = 'Your account has read-only Expense Requests access.';
                $('expense-new-request').classList.add('hidden');
            }
            await loadRequests();
        } catch (error) {
            panel.classList.remove('hidden');
            setMessage(error.message || 'Expense Requests could not be initialized.', 'error');
            $('expense-new-request').classList.add('hidden');
            $('expense-request-rows').innerHTML =
                '<tr><td colspan="7" class="px-4 py-8 text-center text-sm text-rose-700">' +
                escapeHtml(error.message || 'Expense Requests could not be initialized.') + '</td></tr>';
        }
    }

    init();
})();
