/*
 * BelieversMeet Accounting — Supplier Registry and Supplier Bills V1.
 * Read access is RLS-scoped; every supplier/bill mutation uses a guarded RPC.
 * Approval is not payment or journal posting.
 */
(() => {
    'use strict';

    const section = document.getElementById('supplier-bills-workspace');
    if (!section) return;

    const $ = (id) => document.getElementById(id);
    const state = {
        client: null,
        user: null,
        profile: null,
        churchId: null,
        isSuperAdmin: false,
        permissions: {},
        currencyMeta: null,
        functionalCurrency: null,
        suppliers: [],
        bills: [],
        accounts: [],
        funds: [],
        departments: [],
        editingSupplierId: null,
        editingBillId: null,
        reviewingBillId: null,
        reviewAction: null
    };

    const permissionKeys = [
        'accounting.bills.read',
        'accounting.bills.manage',
        'accounting.bills.approve'
    ];

    function escapeHtml(value) {
        return String(value ?? '').replace(/[&<>"']/g, (character) => ({
            '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
        })[character]);
    }

    function hasPermission(key) {
        return state.permissions[key] === true;
    }

    function showMessage(message, tone = 'success') {
        const element = $('supplier-bills-message');
        if (!element) return;
        element.textContent = message;
        element.className = 'rounded-xl border px-4 py-3 text-sm';
        if (tone === 'success') element.classList.add('border-emerald-200', 'bg-emerald-50', 'text-emerald-900');
        else if (tone === 'warning') element.classList.add('border-amber-200', 'bg-amber-50', 'text-amber-950');
        else element.classList.add('border-rose-200', 'bg-rose-50', 'text-rose-800');
    }

    function clearMessage() {
        const element = $('supplier-bills-message');
        if (!element) return;
        element.textContent = '';
        element.className = 'hidden rounded-xl border px-4 py-3 text-sm';
    }

    function dateLabel(value) {
        if (!value) return '—';
        const date = new Date(String(value).slice(0, 10) + 'T00:00:00');
        return Number.isNaN(date.getTime())
            ? String(value)
            : new Intl.DateTimeFormat(undefined, { year: 'numeric', month: 'short', day: 'numeric' }).format(date);
    }

    function dateTimeLabel(value) {
        if (!value) return '—';
        const date = new Date(value);
        return Number.isNaN(date.getTime())
            ? '—'
            : new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(date);
    }

    function money(value, currency) {
        return state.currencyMeta
            ? state.currencyMeta.format(Number(value || 0), currency)
            : String(value || 0) + ' ' + String(currency || '');
    }

    function supplierFor(id) {
        return state.suppliers.find((supplier) => supplier.id === id) || null;
    }

    function statusLabel(status) {
        return ({
            draft: 'Draft',
            submitted: 'Submitted',
            returned: 'Returned',
            approved: 'Approved · unpaid',
            rejected: 'Rejected'
        })[status] || String(status || 'Unknown');
    }

    function statusClass(status) {
        if (status === 'approved') return 'border-emerald-200 bg-emerald-50 text-emerald-800';
        if (status === 'submitted') return 'border-blue-200 bg-blue-50 text-blue-800';
        if (status === 'returned') return 'border-amber-200 bg-amber-50 text-amber-900';
        if (status === 'rejected') return 'border-rose-200 bg-rose-50 text-rose-800';
        return 'border-slate-200 bg-slate-50 text-slate-700';
    }

    async function waitForSupabaseClient() {
        for (let attempt = 0; attempt < 50; attempt += 1) {
            const client = window.supabaseClient || window.sbClient;
            if (client && client.auth && typeof client.rpc === 'function') return client;
            await new Promise((resolve) => window.setTimeout(resolve, 100));
        }
        throw new Error('The accounting service did not initialize. Refresh the page and try again.');
    }

    async function authorize() {
        state.client = await waitForSupabaseClient();
        const { data: userResult, error: userError } = await state.client.auth.getUser();
        if (userError || !userResult?.user) {
            window.location.replace('login.html');
            return false;
        }
        state.user = userResult.user;

        const { data: profile, error: profileError } = await state.client
            .from('profiles')
            .select('id,role,church_id')
            .eq('id', state.user.id)
            .maybeSingle();
        if (profileError) throw new Error('We could not verify your church profile.');
        if (!profile) {
            section.classList.remove('hidden');
            showMessage('Your account does not have a readable BelieversMeet profile. Contact your church administrator.', 'error');
            return false;
        }
        state.profile = profile;

        const { data: isSuperAdmin, error: adminError } = await state.client.rpc('is_super_admin');
        state.isSuperAdmin = !adminError && isSuperAdmin === true;
        const requestedChurchId = new URLSearchParams(window.location.search).get('church_id');
        state.churchId = requestedChurchId && state.isSuperAdmin
            ? requestedChurchId
            : profile.church_id || null;

        if (!state.churchId) {
            section.classList.remove('hidden');
            showMessage('Your account has no church context for supplier bills. Contact your church administrator.', 'error');
            return false;
        }

        const results = await Promise.all(permissionKeys.map(async (key) => {
            const result = await state.client.rpc('has_church_financial_permission', {
                p_church_id: state.churchId,
                p_permission_key: key
            });
            if (result.error) throw new Error('We could not verify your Supplier Bills permissions.');
            return [key, result.data === true];
        }));
        state.permissions = Object.fromEntries(results);

        if (!hasPermission('accounting.bills.read')) {
            section.classList.add('hidden');
            return false;
        }
        section.classList.remove('hidden');
        return true;
    }

    async function loadCurrency() {
        const helper = window.BelieversMeetAccountingCurrency;
        if (!helper || typeof helper.loadForChurch !== 'function') {
            throw new Error('The ISO currency catalogue is unavailable. Ask your Finance Administrator to check Accounting setup.');
        }
        state.currencyMeta = await helper.loadForChurch({
            client: state.client,
            churchId: state.churchId
        });
        const { data, error } = await state.client
            .from('accounting_settings')
            .select('functional_currency')
            .eq('church_id', state.churchId)
            .maybeSingle();
        if (error || !data?.functional_currency) {
            throw new Error('Church Accounting must be initialized before supplier bills can be prepared.');
        }
        state.functionalCurrency = data.functional_currency;
    }

    async function loadLookups() {
        if (!hasPermission('accounting.bills.manage')) return;
        const [accountsResult, fundsResult, departmentsResult] = await Promise.all([
            state.client.from('accounting_accounts')
                .select('id,account_code,account_name,currency_code')
                .eq('church_id', state.churchId)
                .eq('account_type', 'expense')
                .eq('currency_code', state.functionalCurrency)
                .eq('is_active', true)
                .eq('allow_direct_posting', true)
                .order('account_code'),
            state.client.from('accounting_funds')
                .select('id,fund_code,fund_name')
                .eq('church_id', state.churchId)
                .eq('is_active', true)
                .order('fund_code'),
            state.client.from('accounting_departments')
                .select('id,department_code,department_name')
                .eq('church_id', state.churchId)
                .eq('is_active', true)
                .order('department_name')
        ]);
        if (accountsResult.error || fundsResult.error) {
            throw new Error('The active expense accounts and funds could not be loaded. Check the church Accounting setup.');
        }
        state.accounts = accountsResult.data || [];
        state.funds = fundsResult.data || [];
        state.departments = departmentsResult.error ? [] : (departmentsResult.data || []);
    }

    async function loadSuppliers() {
        const { data, error } = await state.client
            .from('accounting_suppliers')
            .select('id,supplier_code,supplier_name,legal_name,tax_identifier,contact_name,email,phone,address,is_active,created_at,updated_at')
            .eq('church_id', state.churchId)
            .order('supplier_name');
        if (error) throw new Error('Supplier records could not be loaded. Refresh the page and try again.');
        state.suppliers = data || [];
    }

    async function loadBills() {
        const { data, error } = await state.client
            .from('accounting_supplier_bills')
            .select('id,bill_reference,supplier_id,supplier_invoice_number,invoice_date,due_date,description,currency_code,functional_currency,total_amount,functional_amount,exchange_rate_id,exchange_rate,exchange_rate_effective_date,status,created_by,submitted_by,approved_by,created_at,updated_at,submitted_at,approved_at')
            .eq('church_id', state.churchId)
            .order('invoice_date', { ascending: false })
            .order('created_at', { ascending: false });
        if (error) throw new Error('Supplier bills could not be loaded. Refresh the page and try again.');
        state.bills = data || [];
    }

    function renderSuppliers() {
        const rows = $('supplier-directory-rows');
        $('supplier-directory-count').textContent = state.suppliers.length + ' supplier' + (state.suppliers.length === 1 ? '' : 's');
        if (!state.suppliers.length) {
            rows.innerHTML = '<tr><td colspan="6" class="px-4 py-7 text-center text-sm text-slate-500">No suppliers have been added yet.</td></tr>';
            return;
        }
        rows.innerHTML = state.suppliers.map((supplier) => {
            const contact = [supplier.contact_name, supplier.email, supplier.phone].filter(Boolean).join(' · ') || 'No contact details';
            return '<tr class="border-t border-slate-100">' +
                '<td class="px-3 py-3"><div class="font-semibold text-slate-900">' + escapeHtml(supplier.supplier_name) + '</div>' +
                '<div class="mt-1 text-xs text-slate-500">' + escapeHtml(supplier.legal_name || '') + '</div></td>' +
                '<td class="px-3 py-3 font-mono text-xs text-slate-600">' + escapeHtml(supplier.supplier_code) + '</td>' +
                '<td class="px-3 py-3 text-slate-600">' + escapeHtml(supplier.tax_identifier || '—') + '</td>' +
                '<td class="px-3 py-3 text-xs text-slate-600">' + escapeHtml(contact) + '</td>' +
                '<td class="px-3 py-3"><span class="inline-flex rounded-full border px-2.5 py-1 text-xs font-semibold ' +
                (supplier.is_active ? 'border-emerald-200 bg-emerald-50 text-emerald-800' : 'border-slate-200 bg-slate-50 text-slate-600') +
                '">' + (supplier.is_active ? 'Active' : 'Inactive') + '</span></td>' +
                '<td class="px-3 py-3">' +
                (hasPermission('accounting.bills.manage')
                    ? '<button type="button" data-action="edit-supplier" data-id="' + escapeHtml(supplier.id) + '" class="rounded-lg border border-slate-300 px-3 py-1.5 text-xs font-semibold text-slate-700 hover:bg-slate-50">Manage</button>'
                    : '<span class="text-xs text-slate-400">Read only</span>') +
                '</td></tr>';
        }).join('');
    }

    function renderBills() {
        const term = $('supplier-bill-search').value.trim().toLowerCase();
        const status = $('supplier-bill-status-filter').value;
        const visible = state.bills.filter((bill) => {
            const supplier = supplierFor(bill.supplier_id);
            const searchable = [
                bill.bill_reference, bill.supplier_invoice_number,
                bill.description, supplier?.supplier_name, supplier?.supplier_code
            ].join(' ').toLowerCase();
            return (!term || searchable.includes(term)) && (status === 'all' || bill.status === status);
        });
        $('supplier-bill-count').textContent = state.bills.length + ' bill' + (state.bills.length === 1 ? '' : 's');
        const rows = $('supplier-bill-rows');
        if (!visible.length) {
            rows.innerHTML = '<tr><td colspan="7" class="px-4 py-8 text-center text-sm text-slate-500">No supplier bills match this view.</td></tr>';
            return;
        }

        rows.innerHTML = visible.map((bill) => {
            const supplier = supplierFor(bill.supplier_id);
            const canEdit = hasPermission('accounting.bills.manage') &&
                bill.created_by === state.user.id && ['draft', 'returned'].includes(bill.status);
            const canSubmit = hasPermission('accounting.bills.manage') && bill.status === 'draft';
            const canReview = hasPermission('accounting.bills.approve') &&
                bill.status === 'submitted' &&
                bill.created_by !== state.user.id &&
                bill.submitted_by !== state.user.id;
            let actions = '<button type="button" data-action="view-bill" data-id="' + escapeHtml(bill.id) + '" class="rounded-lg border border-slate-300 px-2.5 py-1.5 text-xs font-semibold text-slate-700 hover:bg-slate-50">Details</button>';
            if (canEdit) actions += ' <button type="button" data-action="edit-bill" data-id="' + escapeHtml(bill.id) + '" class="rounded-lg border border-slate-300 px-2.5 py-1.5 text-xs font-semibold text-slate-700 hover:bg-slate-50">Edit</button>';
            if (canSubmit) actions += ' <button type="button" data-action="submit-bill" data-id="' + escapeHtml(bill.id) + '" class="rounded-lg bg-blue-600 px-2.5 py-1.5 text-xs font-semibold text-white hover:bg-blue-700">Submit</button>';
            if (canReview) actions += ' <button type="button" data-action="approve-bill" data-id="' + escapeHtml(bill.id) + '" class="rounded-lg bg-emerald-600 px-2.5 py-1.5 text-xs font-semibold text-white hover:bg-emerald-700">Approve</button>' +
                ' <button type="button" data-action="return-bill" data-id="' + escapeHtml(bill.id) + '" class="rounded-lg border border-amber-300 px-2.5 py-1.5 text-xs font-semibold text-amber-900 hover:bg-amber-50">Return</button>' +
                ' <button type="button" data-action="reject-bill" data-id="' + escapeHtml(bill.id) + '" class="rounded-lg border border-rose-300 px-2.5 py-1.5 text-xs font-semibold text-rose-800 hover:bg-rose-50">Reject</button>';

            return '<tr class="border-t border-slate-100">' +
                '<td class="px-3 py-3"><div class="font-semibold text-slate-900">' + escapeHtml(bill.bill_reference) + '</div>' +
                '<div class="mt-1 text-xs text-slate-500">Invoice ' + escapeHtml(bill.supplier_invoice_number) + '</div></td>' +
                '<td class="px-3 py-3 text-slate-700">' + escapeHtml(supplier?.supplier_name || 'Supplier unavailable') + '</td>' +
                '<td class="px-3 py-3 text-xs text-slate-600">' + dateLabel(bill.invoice_date) +
                '<div class="mt-1">Due ' + dateLabel(bill.due_date) + '</div></td>' +
                '<td class="px-3 py-3 text-right tabular-nums text-slate-800">' + escapeHtml(money(bill.total_amount, bill.currency_code)) + '</td>' +
                '<td class="px-3 py-3 text-right tabular-nums text-slate-700">' + escapeHtml(money(bill.functional_amount, bill.functional_currency)) + '</td>' +
                '<td class="px-3 py-3"><span class="inline-flex rounded-full border px-2.5 py-1 text-xs font-semibold ' +
                statusClass(bill.status) + '">' + statusLabel(bill.status) + '</span></td>' +
                '<td class="px-3 py-3"><div class="flex flex-wrap gap-1.5">' + actions + '</div></td>' +
                '</tr>';
        }).join('');
    }

    function renderSupplierOptions(selectedId = '') {
        const options = state.suppliers.filter((supplier) => supplier.is_active).map((supplier) =>
            '<option value="' + escapeHtml(supplier.id) + '"' +
            (supplier.id === selectedId ? ' selected' : '') + '>' +
            escapeHtml(supplier.supplier_name) + ' · ' + escapeHtml(supplier.supplier_code) + '</option>'
        ).join('');
        $('supplier-bill-supplier').innerHTML = '<option value="">Choose a supplier</option>' + options;
    }

    function renderCurrencyOptions(selectedCode = '') {
        const options = state.currencyMeta.options({ enabledOnly: true }).map((currency) =>
            '<option value="' + escapeHtml(currency.currencyCode) + '"' +
            (currency.currencyCode === selectedCode ? ' selected' : '') + '>' +
            escapeHtml(currency.currencyCode + ' · ' + currency.currencyName) + '</option>'
        ).join('');
        $('supplier-bill-currency').innerHTML = '<option value="">Choose currency</option>' + options;
    }

    function renderAccountOptions(selectedId = '') {
        return '<option value="">Choose expense account</option>' + state.accounts.map((account) =>
            '<option value="' + escapeHtml(account.id) + '"' +
            (account.id === selectedId ? ' selected' : '') + '>' +
            escapeHtml(account.account_code + ' · ' + account.account_name) + '</option>'
        ).join('');
    }

    function renderFundOptions(selectedId = '') {
        return '<option value="">Choose fund</option>' + state.funds.map((fund) =>
            '<option value="' + escapeHtml(fund.id) + '"' +
            (fund.id === selectedId ? ' selected' : '') + '>' +
            escapeHtml(fund.fund_code + ' · ' + fund.fund_name) + '</option>'
        ).join('');
    }

    function renderDepartmentOptions(selectedId = '') {
        return '<option value="">No department</option>' + state.departments.map((department) =>
            '<option value="' + escapeHtml(department.id) + '"' +
            (department.id === selectedId ? ' selected' : '') + '>' +
            escapeHtml((department.department_code ? department.department_code + ' · ' : '') + department.department_name) + '</option>'
        ).join('');
    }

    function updateAmountStep() {
        const code = $('supplier-bill-currency').value;
        let step = '0.01';
        try { step = state.currencyMeta.step(code); } catch (_) {}
        $('supplier-bill-lines').querySelectorAll('[data-line-amount]').forEach((input) => {
            input.step = step;
        });
        updateNativePreview();
    }

    function updateNativePreview() {
        const code = $('supplier-bill-currency').value;
        const values = Array.from($('supplier-bill-lines').querySelectorAll('[data-line-amount]'))
            .map((input) => Number(input.value || 0))
            .filter((value) => Number.isFinite(value));
        const total = values.reduce((sum, value) => sum + value, 0);
        $('supplier-bill-total-preview').textContent = code && state.currencyMeta
            ? money(total, code)
            : '—';
    }

    function addBillLine(line = {}) {
        const row = document.createElement('div');
        row.className = 'grid grid-cols-1 gap-3 rounded-xl border border-slate-200 bg-slate-50 p-3 md:grid-cols-2 xl:grid-cols-6';
        row.setAttribute('data-bill-line', 'true');
        row.innerHTML =
            '<label class="block text-xs font-semibold text-slate-700 xl:col-span-2">Line description' +
            '<input data-line-description type="text" minlength="3" maxlength="500" required value="' + escapeHtml(line.description || '') + '" placeholder="What was supplied?" class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900"></label>' +
            '<label class="block text-xs font-semibold text-slate-700">Amount' +
            '<input data-line-amount type="number" min="0" step="0.01" inputmode="decimal" required value="' + escapeHtml(line.native_amount ?? line.amount ?? '') + '" placeholder="0.00" class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900"></label>' +
            '<label class="block text-xs font-semibold text-slate-700 xl:col-span-2">Expense account' +
            '<select data-line-account required class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900">' + renderAccountOptions(line.expense_account_id) + '</select></label>' +
            '<label class="block text-xs font-semibold text-slate-700">Fund' +
            '<select data-line-fund required class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900">' + renderFundOptions(line.fund_id) + '</select></label>' +
            '<label class="block text-xs font-semibold text-slate-700 xl:col-span-2">Department <span class="font-normal">(optional)</span>' +
            '<select data-line-department class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900">' + renderDepartmentOptions(line.department_id) + '</select></label>' +
            '<div class="flex items-end"><button type="button" data-remove-line class="rounded-lg border border-rose-200 px-3 py-2 text-xs font-semibold text-rose-700 hover:bg-rose-50">Remove line</button></div>';
        row.querySelector('[data-line-amount]').addEventListener('input', updateNativePreview);
        row.querySelector('[data-remove-line]').addEventListener('click', () => {
            if ($('supplier-bill-lines').querySelectorAll('[data-bill-line]').length <= 1) {
                showMessage('Keep at least one allocation line on a supplier bill.', 'warning');
                return;
            }
            row.remove();
            updateNativePreview();
        });
        $('supplier-bill-lines').appendChild(row);
        updateAmountStep();
    }

    function resetSupplierForm() {
        $('supplier-form').reset();
        $('supplier-active').checked = true;
        $('supplier-active-wrap').classList.add('hidden');
        state.editingSupplierId = null;
        $('supplier-form-title').textContent = 'Add supplier';
        $('supplier-save-button').textContent = 'Save supplier';
    }

    function openSupplierForm(supplier = null) {
        if (!hasPermission('accounting.bills.manage')) return;
        resetSupplierForm();
        if (supplier) {
            state.editingSupplierId = supplier.id;
            $('supplier-form-title').textContent = 'Manage supplier';
            $('supplier-save-button').textContent = 'Save changes';
            $('supplier-name').value = supplier.supplier_name || '';
            $('supplier-legal-name').value = supplier.legal_name || '';
            $('supplier-tax-id').value = supplier.tax_identifier || '';
            $('supplier-contact').value = supplier.contact_name || '';
            $('supplier-email').value = supplier.email || '';
            $('supplier-phone').value = supplier.phone || '';
            $('supplier-address').value = supplier.address || '';
            $('supplier-active').checked = supplier.is_active === true;
            $('supplier-active-wrap').classList.remove('hidden');
        }
        $('supplier-form-panel').classList.remove('hidden');
        $('supplier-form-panel').scrollIntoView({ behavior: 'smooth', block: 'start' });
    }

    function closeSupplierForm() {
        $('supplier-form-panel').classList.add('hidden');
        resetSupplierForm();
    }

    async function saveSupplier(event) {
        event.preventDefault();
        if (!hasPermission('accounting.bills.manage')) return;
        clearMessage();
        const wasEditing = Boolean(state.editingSupplierId);
        const fields = {
            p_supplier_name: $('supplier-name').value.trim(),
            p_legal_name: $('supplier-legal-name').value.trim() || null,
            p_tax_identifier: $('supplier-tax-id').value.trim() || null,
            p_contact_name: $('supplier-contact').value.trim() || null,
            p_email: $('supplier-email').value.trim() || null,
            p_phone: $('supplier-phone').value.trim() || null,
            p_address: $('supplier-address').value.trim() || null
        };
        $('supplier-save-button').disabled = true;
        try {
            let result;
            if (state.editingSupplierId) {
                result = await state.client.rpc('accounting_update_supplier', {
                    p_supplier_id: state.editingSupplierId,
                    ...fields,
                    p_is_active: $('supplier-active').checked
                });
            } else {
                result = await state.client.rpc('accounting_create_supplier', {
                    p_church_id: state.churchId,
                    ...fields
                });
            }
            if (result.error) throw result.error;
            closeSupplierForm();
            await loadSuppliers();
            renderSuppliers();
            renderSupplierOptions($('supplier-bill-supplier').value);
            showMessage(wasEditing
                ? 'Supplier details saved.'
                : 'Supplier saved. You can now record invoices for this supplier.', 'success');
        } catch (error) {
            console.error('Supplier save failed', error);
            showMessage(error.code === '23505'
                ? 'A supplier with this identifier already exists.'
                : 'We could not save the supplier. Check the details and try again.', 'error');
        } finally {
            $('supplier-save-button').disabled = false;
        }
    }

    function resetBillForm() {
        $('supplier-bill-form').reset();
        $('supplier-bill-lines').innerHTML = '';
        state.editingBillId = null;
        $('supplier-bill-form-title').textContent = 'New supplier bill';
        $('supplier-bill-save-button').textContent = 'Save draft';
        renderSupplierOptions();
        renderCurrencyOptions(state.functionalCurrency);
        addBillLine();
        $('supplier-invoice-date').value = new Date().toISOString().slice(0, 10);
        $('supplier-bill-total-preview').textContent = '—';
    }

    function openBillForm() {
        if (!hasPermission('accounting.bills.manage')) return;
        if (!state.accounts.length || !state.funds.length) {
            showMessage('Supplier bill preparation is unavailable until the church has an active direct-posting expense account and at least one active fund.', 'warning');
            return;
        }
        resetBillForm();
        $('supplier-bill-form-panel').classList.remove('hidden');
        $('supplier-bill-form-panel').scrollIntoView({ behavior: 'smooth', block: 'start' });
    }

    function closeBillForm() {
        $('supplier-bill-form-panel').classList.add('hidden');
        resetBillForm();
    }

    function collectBillLines() {
        return Array.from($('supplier-bill-lines').querySelectorAll('[data-bill-line]')).map((row) => {
            const code = $('supplier-bill-currency').value;
            const amount = state.currencyMeta.parseAmount(
                row.querySelector('[data-line-amount]').value,
                code,
                'Bill line amount',
                false
            );
            return {
                description: row.querySelector('[data-line-description]').value.trim(),
                amount,
                expense_account_id: row.querySelector('[data-line-account]').value,
                fund_id: row.querySelector('[data-line-fund]').value,
                department_id: row.querySelector('[data-line-department]').value || null
            };
        });
    }

    async function saveBill(event) {
        event.preventDefault();
        if (!hasPermission('accounting.bills.manage')) return;
        clearMessage();
        let lines;
        try {
            lines = collectBillLines();
            if (!lines.length) throw new Error('Add at least one bill allocation line.');
        } catch (error) {
            showMessage(error.message || 'Check each bill allocation line.', 'warning');
            return;
        }

        const wasEditing = Boolean(state.editingBillId);
        const args = {
            p_supplier_id: $('supplier-bill-supplier').value,
            p_supplier_invoice_number: $('supplier-invoice-number').value.trim(),
            p_invoice_date: $('supplier-invoice-date').value,
            p_due_date: $('supplier-due-date').value || null,
            p_currency_code: $('supplier-bill-currency').value,
            p_description: $('supplier-bill-description').value.trim(),
            p_lines: lines
        };
        $('supplier-bill-save-button').disabled = true;
        try {
            let result;
            if (state.editingBillId) {
                result = await state.client.rpc('accounting_update_supplier_bill', {
                    p_supplier_bill_id: state.editingBillId,
                    ...args
                });
            } else {
                result = await state.client.rpc('accounting_create_supplier_bill', {
                    p_church_id: state.churchId,
                    ...args
                });
            }
            if (result.error) throw result.error;
            closeBillForm();
            await loadBills();
            renderBills();
            showMessage(wasEditing
                ? 'Supplier bill saved as a draft. Submit it again for independent review.'
                : 'Supplier bill saved as a draft. Submit it when the invoice details and allocations are ready.', 'success');
        } catch (error) {
            console.error('Supplier bill save failed', error);
            showMessage(error.code === '23505'
                ? 'This supplier invoice number has already been recorded for this supplier.'
                : 'We could not save the supplier bill. Check the supplier, invoice number, currency and allocation lines.', 'error');
        } finally {
            $('supplier-bill-save-button').disabled = false;
        }
    }

    async function editBill(id) {
        const bill = state.bills.find((item) => item.id === id);
        if (!bill || !hasPermission('accounting.bills.manage') ||
            bill.created_by !== state.user.id || !['draft', 'returned'].includes(bill.status)) return;
        const { data: lines, error } = await state.client
            .from('accounting_supplier_bill_lines')
            .select('line_number,description,expense_account_id,fund_id,department_id,native_amount,functional_amount')
            .eq('church_id', state.churchId)
            .eq('supplier_bill_id', id)
            .order('line_number');
        if (error) {
            showMessage('Bill allocations could not be loaded for editing.', 'error');
            return;
        }
        resetBillForm();
        state.editingBillId = id;
        $('supplier-bill-form-title').textContent = 'Edit supplier bill';
        $('supplier-bill-save-button').textContent = 'Save draft';
        $('supplier-bill-supplier').value = bill.supplier_id;
        $('supplier-invoice-number').value = bill.supplier_invoice_number;
        $('supplier-invoice-date').value = bill.invoice_date;
        $('supplier-due-date').value = bill.due_date || '';
        $('supplier-bill-currency').value = bill.currency_code;
        $('supplier-bill-description').value = bill.description;
        $('supplier-bill-lines').innerHTML = '';
        (lines || []).forEach(addBillLine);
        $('supplier-bill-form-panel').classList.remove('hidden');
        $('supplier-bill-form-panel').scrollIntoView({ behavior: 'smooth', block: 'start' });
        updateAmountStep();
    }

    async function submitBill(id) {
        if (!hasPermission('accounting.bills.manage')) return;
        const { error } = await state.client.rpc('accounting_submit_supplier_bill', {
            p_supplier_bill_id: id
        });
        if (error) throw error;
        await loadBills();
        renderBills();
        showMessage('Supplier bill submitted for independent review. The original creator and submitter cannot approve it.', 'success');
    }

    async function approveBill(id) {
        if (!hasPermission('accounting.bills.approve')) return;
        const { error } = await state.client.rpc('accounting_approve_supplier_bill', {
            p_supplier_bill_id: id
        });
        if (error) throw error;
        await loadBills();
        renderBills();
        $('supplier-bill-review-panel').classList.add('hidden');
        showMessage('Supplier bill independently approved. It remains unpaid and no journal was posted.', 'success');
        if (state.selectedBillId === id) await showBillDetails(id);
    }

    function openReview(id, action) {
        const bill = state.bills.find((item) => item.id === id);
        if (!bill || !hasPermission('accounting.bills.approve') || bill.status !== 'submitted' ||
            bill.created_by === state.user.id || bill.submitted_by === state.user.id) return;
        state.reviewingBillId = id;
        state.reviewAction = action;
        $('supplier-bill-review-title').textContent = action === 'returned'
            ? 'Return bill for correction'
            : 'Reject supplier bill';
        $('supplier-bill-review-reason').value = '';
        $('supplier-bill-review-panel').classList.remove('hidden');
        $('supplier-bill-review-panel').scrollIntoView({ behavior: 'smooth', block: 'center' });
    }

    async function confirmReview() {
        const id = state.reviewingBillId;
        const action = state.reviewAction;
        const reason = $('supplier-bill-review-reason').value.trim();
        if (!id || !['returned', 'rejected'].includes(action)) return;
        if (reason.length < 10 || reason.length > 500) {
            showMessage('Enter a review reason between 10 and 500 characters.', 'warning');
            return;
        }
        $('supplier-bill-review-confirm').disabled = true;
        try {
            const rpc = action === 'returned'
                ? 'accounting_return_supplier_bill'
                : 'accounting_reject_supplier_bill';
            const { error } = await state.client.rpc(rpc, {
                p_supplier_bill_id: id,
                p_reason: reason
            });
            if (error) throw error;
            $('supplier-bill-review-panel').classList.add('hidden');
            state.reviewingBillId = null;
            state.reviewAction = null;
            await loadBills();
            renderBills();
            showMessage(action === 'returned'
                ? 'Supplier bill returned for correction. Its creator can edit and resubmit it.'
                : 'Supplier bill rejected. The invoice and review history remain available.', 'success');
            if (state.selectedBillId === id) await showBillDetails(id);
        } catch (error) {
            console.error('Supplier bill review failed', error);
            showMessage('We could not save that review decision. Refresh the bill and try again.', 'error');
        } finally {
            $('supplier-bill-review-confirm').disabled = false;
        }
    }

    async function showBillDetails(id) {
        const bill = state.bills.find((item) => item.id === id);
        if (!bill) return;
        state.selectedBillId = id;
        const [lineResult, decisionResult] = await Promise.all([
            state.client.from('accounting_supplier_bill_lines')
                .select('line_number,description,expense_account_id,functional_currency,fund_id,department_id,native_amount,functional_amount')
                .eq('church_id', state.churchId)
                .eq('supplier_bill_id', id)
                .order('line_number'),
            state.client.from('accounting_supplier_bill_decisions')
                .select('action,actor_user_id,from_status,to_status,reason,created_at')
                .eq('church_id', state.churchId)
                .eq('supplier_bill_id', id)
                .order('created_at', { ascending: true })
        ]);
        if (lineResult.error || decisionResult.error) {
            showMessage('Bill details or review history could not be loaded.', 'error');
            return;
        }
        const supplier = supplierFor(bill.supplier_id);
        const lines = lineResult.data || [];
        const decisions = decisionResult.data || [];
        const status = '<span class="inline-flex rounded-full border px-2.5 py-1 text-xs font-semibold ' +
            statusClass(bill.status) + '">' + statusLabel(bill.status) + '</span>';
        const lineRows = lines.map((line) =>
            '<tr class="border-t border-slate-100"><td class="px-3 py-2">' + line.line_number + '</td>' +
            '<td class="px-3 py-2">' + escapeHtml(line.description) + '</td>' +
            '<td class="px-3 py-2 text-right tabular-nums">' + escapeHtml(money(line.native_amount, bill.currency_code)) + '</td>' +
            '<td class="px-3 py-2 text-right tabular-nums">' + escapeHtml(money(line.functional_amount, bill.functional_currency)) + '</td></tr>'
        ).join('');
        const decisionRows = decisions.map((decision) =>
            '<li class="border-l-2 border-slate-200 pl-3 pb-3"><div class="text-sm font-semibold text-slate-800">' +
            escapeHtml(decision.action.charAt(0).toUpperCase() + decision.action.slice(1)) +
            '</div><div class="mt-1 text-xs text-slate-500">' + dateTimeLabel(decision.created_at) +
            ' · ' + escapeHtml(decision.actor_user_id) + '</div>' +
            (decision.reason ? '<p class="mt-1 text-sm text-slate-700">' + escapeHtml(decision.reason) + '</p>' : '') +
            '</li>'
        ).join('');

        $('supplier-bill-details').innerHTML =
            '<div class="flex flex-wrap items-start justify-between gap-3"><div><p class="text-xs font-bold uppercase tracking-wider text-slate-500">Selected invoice</p>' +
            '<h3 class="mt-1 text-lg font-bold text-slate-900">' + escapeHtml(bill.bill_reference) + '</h3>' +
            '<p class="mt-1 text-sm text-slate-600">' + escapeHtml(supplier?.supplier_name || 'Supplier') +
            ' · Invoice ' + escapeHtml(bill.supplier_invoice_number) + '</p></div>' + status + '</div>' +
            '<div class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-4">' +
            '<div class="rounded-lg bg-slate-50 p-3"><div class="text-xs text-slate-500">Invoice date</div><div class="mt-1 text-sm font-semibold">' + dateLabel(bill.invoice_date) + '</div></div>' +
            '<div class="rounded-lg bg-slate-50 p-3"><div class="text-xs text-slate-500">Due date</div><div class="mt-1 text-sm font-semibold">' + dateLabel(bill.due_date) + '</div></div>' +
            '<div class="rounded-lg bg-slate-50 p-3"><div class="text-xs text-slate-500">Native total</div><div class="mt-1 text-sm font-semibold tabular-nums">' + escapeHtml(money(bill.total_amount,bill.currency_code)) + '</div></div>' +
            '<div class="rounded-lg bg-slate-50 p-3"><div class="text-xs text-slate-500">Functional total</div><div class="mt-1 text-sm font-semibold tabular-nums">' + escapeHtml(money(bill.functional_amount,bill.functional_currency)) + '</div></div></div>' +
            '<p class="mt-3 text-sm text-slate-600">' + escapeHtml(bill.description) + '</p>' +
            '<div class="mt-5"><h4 class="text-sm font-bold text-slate-900">Line allocations</h4><div class="mt-2 overflow-x-auto rounded-lg border border-slate-200"><table class="w-full min-w-[650px] text-sm">' +
            '<thead class="bg-slate-50 text-xs uppercase text-slate-500"><tr><th class="px-3 py-2 text-left">Line</th><th class="px-3 py-2 text-left">Description</th><th class="px-3 py-2 text-right">Native</th><th class="px-3 py-2 text-right">Functional</th></tr></thead><tbody>' + lineRows + '</tbody></table></div></div>' +
            '<div class="mt-5"><h4 class="text-sm font-bold text-slate-900">Decision history</h4><ol class="mt-3">' + decisionRows + '</ol></div>' +
            '<p class="mt-3 rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-xs leading-5 text-amber-950">Approval does not pay this bill or post a journal. Payment and ledger recognition are separate workflows.</p>';
        $('supplier-bill-details').classList.remove('hidden');
    }

    async function handleListClick(event) {
        const button = event.target.closest('button[data-action]');
        if (!button) return;
        const id = button.dataset.id;
        const action = button.dataset.action;
        clearMessage();
        button.disabled = true;
        try {
            if (action === 'edit-supplier') openSupplierForm(supplierFor(id));
            else if (action === 'view-bill') await showBillDetails(id);
            else if (action === 'edit-bill') await editBill(id);
            else if (action === 'submit-bill') await submitBill(id);
            else if (action === 'approve-bill') await approveBill(id);
            else if (action === 'return-bill') openReview(id, 'returned');
            else if (action === 'reject-bill') openReview(id, 'rejected');
        } catch (error) {
            console.error('Supplier Bill action failed', error);
            showMessage(error.code === '23505'
                ? 'This supplier invoice number has already been recorded.'
                : 'We could not complete that supplier bill action. Refresh the bill and try again.', 'error');
        } finally {
            button.disabled = false;
        }
    }

    async function refresh() {
        $('supplier-bills-refresh').disabled = true;
        try {
            await loadSuppliers();
            await loadBills();
            renderSuppliers();
            renderSupplierOptions($('supplier-bill-supplier').value);
            renderBills();
            showMessage('Supplier records and bills refreshed.', 'success');
        } catch (error) {
            console.error('Supplier Bill refresh failed', error);
            showMessage('Supplier records and bills could not be refreshed.', 'error');
        } finally {
            $('supplier-bills-refresh').disabled = false;
        }
    }

    async function init() {
        try {
            const authorized = await authorize();
            if (!authorized) return;

            $('supplier-new-button').classList.toggle('hidden', !hasPermission('accounting.bills.manage'));
            $('supplier-bill-new-button').classList.toggle('hidden', !hasPermission('accounting.bills.manage'));

            await loadCurrency();
            if (hasPermission('accounting.bills.manage')) {
                try {
                    await loadLookups();
                } catch (error) {
                    $('supplier-bill-new-button').disabled = true;
                    showMessage(error.message || 'The bill setup could not be verified. Supplier records and existing bills remain available.', 'warning');
                }
            }
            await loadSuppliers();
            await loadBills();
            renderSuppliers();
            renderBills();
            renderSupplierOptions();
            renderCurrencyOptions(state.functionalCurrency);

            $('supplier-new-button').addEventListener('click', () => openSupplierForm());
            $('supplier-bill-new-button').addEventListener('click', openBillForm);
            $('supplier-bills-refresh').addEventListener('click', refresh);
            $('supplier-form').addEventListener('submit', saveSupplier);
            $('supplier-form-cancel').addEventListener('click', closeSupplierForm);
            $('supplier-bill-form').addEventListener('submit', saveBill);
            $('supplier-bill-form-cancel').addEventListener('click', closeBillForm);
            $('supplier-bill-add-line').addEventListener('click', () => addBillLine());
            $('supplier-bill-currency').addEventListener('change', updateAmountStep);
            $('supplier-directory-rows').addEventListener('click', handleListClick);
            $('supplier-bill-rows').addEventListener('click', handleListClick);
            $('supplier-bill-details').addEventListener('click', handleListClick);
            $('supplier-bill-review-cancel').addEventListener('click', () => $('supplier-bill-review-panel').classList.add('hidden'));
            $('supplier-bill-review-confirm').addEventListener('click', confirmReview);
            $('supplier-bill-search').addEventListener('input', renderBills);
            $('supplier-bill-status-filter').addEventListener('change', renderBills);
        } catch (error) {
            console.error('Supplier Bills could not initialize', error);
            section.classList.remove('hidden');
            showMessage(error.message || 'Supplier Bills could not be initialized. Refresh the page and try again.', 'error');
        }
    }

    init();
})();
