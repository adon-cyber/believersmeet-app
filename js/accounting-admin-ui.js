/* BelieversMeet Accounting Administration.
 * Management actions use church-scoped SECURITY DEFINER RPCs only.
 * The browser never writes accounting tables directly.
 */
(() => {
    'use strict';

    const PERMISSIONS = [
        'accounting.accounts.read',
        'accounting.accounts.manage',
        'accounting.funds.read',
        'accounting.funds.manage',
        'accounting.periods.read',
        'accounting.periods.manage',
        'accounting.periods.reopen',
        'accounting.settings.read',
        'accounting.settings.manage',
        'accounting.currencies.read'
    ];

    const state = {
        client: null,
        user: null,
        churchId: null,
        permissions: {},
        settings: null,
        accounts: [],
        funds: [],
        periods: [],
        currencies: [],
        busy: false
    };

    const $ = (selector, parent = document) => parent.querySelector(selector);
    const can = (permission) => state.permissions[permission] === true;

    function escapeHtml(value) {
        return String(value ?? '').replace(/[&<>"']/g, (char) => ({
            '&': '&amp;',
            '<': '&lt;',
            '>': '&gt;',
            '"': '&quot;',
            "'": '&#39;'
        })[char]);
    }

    function message(text, kind = 'info') {
        const host = $('[data-accounting-admin-message]');
        if (!host) return;
        const styles = {
            info: 'border-slate-700 bg-slate-900/70 text-slate-300',
            success: 'border-emerald-800 bg-emerald-950/30 text-emerald-200',
            warning: 'border-amber-800 bg-amber-950/30 text-amber-200',
            error: 'border-rose-800 bg-rose-950/30 text-rose-200'
        };
        host.className = 'mb-4 rounded-lg border px-4 py-3 text-sm ' + (styles[kind] || styles.info);
        host.textContent = text;
        host.hidden = !text;
    }

    function setBusy(value) {
        state.busy = Boolean(value);
        const host = $('[data-accounting-admin-root]');
        if (!host) return;
        host.querySelectorAll('button[type="submit"], button[data-period-action]').forEach((button) => {
            if (state.busy) {
                button.dataset.wasDisabled = button.disabled ? 'true' : 'false';
                button.disabled = true;
            } else {
                button.disabled = button.dataset.wasDisabled === 'true';
                delete button.dataset.wasDisabled;
            }
        });
    }

    async function getClient() {
        for (let attempt = 0; attempt < 40; attempt += 1) {
            const client = window.sbClient || window.supabaseClient;
            if (client && client.auth && typeof client.rpc === 'function') return client;
            await new Promise((resolve) => window.setTimeout(resolve, 100));
        }
        throw new Error('The Supabase client did not initialize.');
    }

    async function loadPermissions() {
        const results = await Promise.all(PERMISSIONS.map(async (permission) => {
            const result = await state.client.rpc('has_church_financial_permission', {
                p_church_id: state.churchId,
                p_permission_key: permission
            });
            if (result.error) throw new Error('Could not verify ' + permission + ': ' + result.error.message);
            return [permission, result.data === true];
        }));
        state.permissions = Object.fromEntries(results);
    }

    async function loadReferenceData() {
        const requests = [];

        requests.push((can('accounting.settings.read') || can('accounting.settings.manage'))
            ? state.client.from('accounting_settings')
                .select('functional_currency,timezone_name,fiscal_year_start_month,setup_completed_at,native_multicurrency_journals_enabled')
                .eq('church_id', state.churchId).maybeSingle()
            : Promise.resolve({ data: null, error: null }));

        requests.push(can('accounting.accounts.read')
            ? state.client.from('accounting_accounts')
                .select('id,account_code,account_name,account_type,normal_balance,allow_direct_posting,is_active')
                .eq('church_id', state.churchId).eq('is_active', true)
                .order('account_code', { ascending: true }).limit(1000)
            : Promise.resolve({ data: [], error: null }));

        requests.push(can('accounting.funds.read')
            ? state.client.from('accounting_funds')
                .select('id,fund_code,fund_name,fund_type,is_default,is_active')
                .eq('church_id', state.churchId).eq('is_active', true)
                .order('fund_code', { ascending: true }).limit(500)
            : Promise.resolve({ data: [], error: null }));

        requests.push(can('accounting.periods.read')
            ? state.client.from('accounting_periods')
                .select('id,period_code,period_name,start_date,end_date,status')
                .eq('church_id', state.churchId)
                .order('start_date', { ascending: false }).limit(60)
            : Promise.resolve({ data: [], error: null }));

        requests.push((can('accounting.settings.manage') || can('accounting.currencies.read'))
            ? state.client.from('accounting_currency_catalog')
                .select('currency_code,currency_name,minor_unit_exponent')
                .eq('is_current', true).eq('is_platform_supported', true)
                .order('currency_code', { ascending: true }).limit(300)
            : Promise.resolve({ data: [], error: null }));

        const [settings, accounts, funds, periods, currencies] = await Promise.all(requests);
        for (const result of [settings, accounts, funds, periods, currencies]) {
            if (result.error) throw result.error;
        }
        state.settings = settings.data || null;
        state.accounts = accounts.data || [];
        state.funds = funds.data || [];
        state.periods = periods.data || [];
        state.currencies = currencies.data || [];
    }

    function accountForm() {
        if (!can('accounting.accounts.manage')) return '';
        const parentOptions = state.accounts
            .filter((account) => account.allow_direct_posting === false)
            .map((account) => '<option value="' + escapeHtml(account.id) + '">' +
                escapeHtml(account.account_code) + ' · ' + escapeHtml(account.account_name) +
                ' (' + escapeHtml(account.account_type) + ')</option>').join('');

        return '<details class="rounded-xl border border-slate-700 bg-slate-900/50 p-3">' +
            '<summary class="cursor-pointer text-sm font-semibold text-blue-200">+ Add chart-of-accounts entry</summary>' +
            '<form data-account-form class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-2">' +
            '<label class="text-xs font-semibold text-slate-300">Account code<input name="account_code" required maxlength="32" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white" placeholder="e.g. 1115"></label>' +
            '<label class="text-xs font-semibold text-slate-300">Account name<input name="account_name" required maxlength="120" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white" placeholder="e.g. Main bank account"></label>' +
            '<label class="text-xs font-semibold text-slate-300">Account type<select name="account_type" required class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white">' +
            '<option value="asset">Asset</option><option value="liability">Liability</option><option value="net_assets">Net assets</option><option value="income">Income</option><option value="expense">Expense</option></select></label>' +
            '<label class="text-xs font-semibold text-slate-300">Normal balance<select name="normal_balance" required class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white"><option value="debit">Debit</option><option value="credit">Credit</option></select></label>' +
            '<label class="text-xs font-semibold text-slate-300 sm:col-span-2">Parent account (optional)<select name="parent_account_id" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white"><option value="">No parent · top-level account</option>' + parentOptions + '</select><span class="mt-1 block font-normal text-slate-500">The parent must be active, non-postable and of the same account type. The database validates it.</span></label>' +
            '<label class="text-xs font-semibold text-slate-300 sm:col-span-2">Description<textarea name="description" maxlength="1000" rows="2" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white" placeholder="Optional account purpose"></textarea></label>' +
            '<label class="flex items-center gap-2 text-xs text-slate-300 sm:col-span-2"><input name="allow_direct_posting" type="checkbox" checked class="rounded border-slate-600 bg-slate-950 text-blue-600"> Allow direct journal posting to this account</label>' +
            '<div class="sm:col-span-2"><button type="submit" class="rounded-lg bg-blue-600 px-4 py-2.5 text-sm font-semibold text-white hover:bg-blue-500">Create account</button><p class="mt-2 text-xs text-slate-500">New accounts begin in the church functional currency. Supported monetary accounts can be assigned a native currency in the exchange-rate workspace.</p></div>' +
            '</form></details>';
    }

    function fundForm() {
        if (!can('accounting.funds.manage')) return '';
        return '<details class="rounded-xl border border-slate-700 bg-slate-900/50 p-3">' +
            '<summary class="cursor-pointer text-sm font-semibold text-blue-200">+ Add accounting fund</summary>' +
            '<form data-fund-form class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-2">' +
            '<label class="text-xs font-semibold text-slate-300">Fund code<input name="fund_code" required maxlength="32" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white" placeholder="e.g. YOUTH"></label>' +
            '<label class="text-xs font-semibold text-slate-300">Fund name<input name="fund_name" required maxlength="120" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white" placeholder="e.g. Youth ministry fund"></label>' +
            '<label class="text-xs font-semibold text-slate-300 sm:col-span-2">Fund type<select name="fund_type" required class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white"><option value="unrestricted">Unrestricted</option><option value="donor_restricted">Donor restricted</option><option value="board_designated">Board designated</option></select></label>' +
            '<label class="text-xs font-semibold text-slate-300 sm:col-span-2">Restriction description<textarea name="restriction_description" maxlength="1000" rows="2" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white" placeholder="Required for donor-restricted funds"></textarea></label>' +
            '<label class="text-xs font-semibold text-slate-300">Restriction reference<input name="restriction_reference" maxlength="200" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white" placeholder="Optional"></label>' +
            '<label class="text-xs font-semibold text-slate-300">Designation authority<input name="designation_authority" maxlength="250" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white" placeholder="Required for board-designated funds"></label>' +
            '<label class="text-xs font-semibold text-slate-300">Designation date<input name="designation_date" type="date" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white"></label>' +
            '<div class="sm:col-span-2"><button type="submit" class="rounded-lg bg-blue-600 px-4 py-2.5 text-sm font-semibold text-white hover:bg-blue-500">Create fund</button><p class="mt-2 text-xs text-slate-500">Donor-restricted funds require a restriction description. Board-designated funds require authority and date.</p></div>' +
            '</form></details>';
    }

    function settingsMarkup() {
        if (!can('accounting.settings.read') && !can('accounting.settings.manage')) return '';
        if (!state.settings) {
            if (!can('accounting.settings.manage')) {
                return '<section class="rounded-2xl border border-slate-700 bg-slate-900/60 p-5"><h3 class="font-semibold text-white">Accounting setup</h3><p class="mt-2 text-sm text-slate-400">Accounting is not initialized. A Finance Administrator must complete setup.</p></section>';
            }
            if (!state.currencies.length) {
                return '<section class="rounded-2xl border border-amber-800 bg-amber-950/25 p-5"><h3 class="font-semibold text-amber-100">Accounting setup unavailable</h3><p class="mt-2 text-sm text-amber-100/80">The supported ISO currency catalogue could not be loaded. Setup is disabled until supported currency data is available.</p></section>';
            }
            const currencyOptions = state.currencies.map((item) =>
                '<option value="' + escapeHtml(item.currency_code) + '">' +
                escapeHtml(item.currency_code) + ' — ' + escapeHtml(item.currency_name || item.currency_code) +
                '</option>').join('');
            const monthOptions = Array.from({ length: 12 }, (_, index) => {
                const month = index + 1;
                const label = new Intl.DateTimeFormat(undefined, { month: 'long', timeZone: 'UTC' })
                    .format(new Date(Date.UTC(2025, index, 1)));
                return '<option value="' + month + '">' + label + '</option>';
            }).join('');
            return '<section class="rounded-2xl border border-blue-900/70 bg-slate-900/70 p-5">' +
                '<p class="bm-kicker">First-time accounting setup</p><h3 class="mt-1 text-lg font-bold text-white">Initialize church accounting</h3>' +
                '<p class="mt-2 text-sm leading-6 text-slate-400">This creates the starter chart of accounts, default unrestricted fund and twelve monthly posting periods. Choose the church functional currency and time zone deliberately. Functional currency cannot be changed after initialization without a separately reviewed ledger translation.</p>' +
                '<form data-initialize-form class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-3">' +
                '<label class="text-xs font-semibold text-slate-300">Functional currency<select name="functional_currency" required class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2.5 text-sm text-white"><option value="">Choose supported currency</option>' + currencyOptions + '</select></label>' +
                '<label class="text-xs font-semibold text-slate-300">Church time zone<input name="timezone_name" required maxlength="100" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2.5 text-sm text-white" placeholder="e.g. Africa/Kampala"></label>' +
                '<label class="text-xs font-semibold text-slate-300">Fiscal year starts<select name="fiscal_year_start_month" required class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2.5 text-sm text-white"><option value="">Choose month</option>' + monthOptions + '</select></label>' +
                '<div class="sm:col-span-2 xl:col-span-3"><button type="submit" class="rounded-lg bg-blue-600 px-4 py-2.5 text-sm font-semibold text-white hover:bg-blue-500">Initialize accounting</button><p class="mt-2 text-xs text-slate-500">No currency or time zone is preselected. The server validates the ISO currency and IANA time-zone value.</p></div>' +
                '</form></section>';
        }

        if (!state.settings.setup_completed_at) {
            return '<section class="rounded-2xl border border-amber-800 bg-amber-950/25 p-5"><h3 class="font-semibold text-amber-100">Partial accounting configuration</h3><p class="mt-2 text-sm leading-6 text-amber-100/80">A settings row exists but setup is not marked complete. Automatic re-initialization is disabled to protect existing data. Use the reviewed recovery process before changing this church configuration.</p></section>';
        }

        const month = Number(state.settings.fiscal_year_start_month || 1);
        const monthLabel = new Intl.DateTimeFormat(undefined, { month: 'long', timeZone: 'UTC' })
            .format(new Date(Date.UTC(2025, month - 1, 1)));
        const timezoneForm = can('accounting.settings.manage')
            ? '<form data-timezone-form class="mt-4 flex flex-col gap-3 border-t border-slate-800 pt-4 sm:flex-row sm:items-end"><label class="flex-1 text-xs font-semibold text-slate-300">Update church time zone<input name="timezone_name" required maxlength="100" value="' + escapeHtml(state.settings.timezone_name || '') + '" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2.5 text-sm text-white"></label><button type="submit" class="rounded-lg border border-slate-600 px-4 py-2.5 text-sm font-semibold text-slate-200 hover:bg-slate-800">Save time zone</button></form><p class="mt-2 text-xs text-slate-500">Functional currency and fiscal-year start month are locked after initialization. Use a separately reviewed transition or recovery workflow for changes to those foundations.</p>'
            : '';
        return '<section class="rounded-2xl border border-slate-700 bg-slate-900/60 p-5"><div class="flex flex-wrap items-start justify-between gap-3"><div><p class="bm-kicker">Accounting configuration</p><h3 class="mt-1 text-lg font-bold text-white">Church accounting settings</h3></div><span class="rounded-full border border-slate-700 px-3 py-1 text-xs font-semibold text-slate-300">Initialized</span></div>' +
            '<div class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-3"><div class="rounded-lg border border-slate-800 bg-slate-950/50 p-3"><p class="text-xs text-slate-500">Functional currency · locked</p><p class="mt-1 text-lg font-bold text-white">' + escapeHtml(state.settings.functional_currency || 'Unavailable') + '</p></div>' +
            '<div class="rounded-lg border border-slate-800 bg-slate-950/50 p-3"><p class="text-xs text-slate-500">Fiscal year starts</p><p class="mt-1 text-lg font-bold text-white">' + escapeHtml(monthLabel) + '</p></div>' +
            '<div class="rounded-lg border border-slate-800 bg-slate-950/50 p-3"><p class="text-xs text-slate-500">Church time zone</p><p class="mt-1 break-all text-sm font-semibold text-white">' + escapeHtml(state.settings.timezone_name || 'Unavailable') + '</p></div></div>' + timezoneForm + '</section>';
    }

    function renderPeriodManagement() {
        const read = can('accounting.periods.read');
        const manage = can('accounting.periods.manage');
        const reopen = can('accounting.periods.reopen');
        if (!read && !manage && !reopen) return '';
        const today = todayInZone(state.settings?.timezone_name || 'UTC');
        const periods = state.periods.slice().sort((a, b) => String(b.start_date).localeCompare(String(a.start_date)));
        const rows = periods.map((period) => {
            const canClose = manage && period.status === 'open' && period.end_date < today;
            const canReopen = reopen && period.status === 'closed';
            const action = canClose
                ? '<button type="button" data-period-action="close" data-period-id="' + escapeHtml(period.id) + '" class="rounded-md border border-amber-800 px-2 py-1 text-[11px] font-semibold text-amber-200 hover:bg-amber-950/40">Close</button>'
                : canReopen
                    ? '<button type="button" data-period-action="reopen" data-period-id="' + escapeHtml(period.id) + '" class="rounded-md border border-blue-800 px-2 py-1 text-[11px] font-semibold text-blue-200 hover:bg-blue-950/40">Reopen</button>'
                    : '<span class="text-xs text-slate-600">—</span>';
            const statusClass = period.status === 'open' ? 'text-emerald-300' : period.status === 'closed' ? 'text-slate-300' : 'text-amber-300';
            return '<div class="flex flex-wrap items-center justify-between gap-2 border-t border-slate-800 py-2"><div><p class="text-xs font-semibold text-slate-200">' +
                escapeHtml(period.period_name || period.period_code) + '</p><p class="text-[11px] text-slate-500">' +
                escapeHtml(period.start_date) + ' – ' + escapeHtml(period.end_date) + '</p></div><div class="flex items-center gap-3"><span class="text-xs font-semibold ' +
                statusClass + '">' + escapeHtml(period.status) + '</span>' + action + '</div></div>';
        }).join('');
        return '<details class="mt-4 rounded-lg border border-slate-800 bg-slate-950/40 p-3"><summary class="cursor-pointer text-xs font-semibold text-slate-300">Period calendar · ' +
            periods.length + ' periods</summary><div class="mt-2 max-h-64 overflow-y-auto">' + (rows || '<p class="py-3 text-xs text-slate-500">No accounting periods were returned.</p>') + '</div>' +
            (manage ? '<button type="button" data-period-action="create-next-year" class="mt-3 rounded-lg bg-blue-600 px-3 py-2 text-xs font-semibold text-white hover:bg-blue-500">Generate next fiscal year</button>' : '') +
            (reopen ? '<p class="mt-2 text-[11px] leading-5 text-slate-500">Reopening requires independent permission, a reason and reverse-chronological order. A user cannot reopen a period they closed.</p>' : '') +
            '</details>';
    }

    function todayInZone(timezone) {
        try {
            const parts = new Intl.DateTimeFormat('en-CA', {
                timeZone: timezone, year: 'numeric', month: '2-digit', day: '2-digit'
            }).formatToParts(new Date());
            const value = Object.fromEntries(parts.map((part) => [part.type, part.value]));
            return value.year + '-' + value.month + '-' + value.day;
        } catch (_) {
            return new Date().toISOString().slice(0, 10);
        }
    }

    function render() {
        const host = document.getElementById('accounting-admin-tools');
        if (!host) return;
        host.innerHTML = '<div data-accounting-admin-root class="space-y-4">' +
            '<div class="rounded-2xl border border-slate-700 bg-slate-900/60 p-5"><div class="flex flex-wrap items-start justify-between gap-3"><div><p class="bm-kicker">Accounting administration</p><h2 class="mt-1 text-lg font-bold text-white">Setup and controls</h2><p class="mt-2 text-sm text-slate-400">Create chart and fund records, manage posting periods and maintain the church accounting configuration using permission-checked database workflows.</p></div><span class="rounded-full border border-slate-700 px-3 py-1 text-xs font-semibold text-slate-300">Church-scoped</span></div><div data-accounting-admin-message hidden class="mt-4 rounded-lg border px-4 py-3 text-sm" role="status" aria-live="polite"></div></div>' +
            settingsMarkup() +
            '<div class="grid grid-cols-1 gap-4 xl:grid-cols-2">' +
            (can('accounting.accounts.read') || can('accounting.accounts.manage')
                ? '<section class="bm-card rounded-2xl p-5"><p class="bm-kicker">Ledger structure</p><h3 class="mt-1 text-base font-bold text-white">Chart of accounts</h3>' + accountForm() + (can('accounting.accounts.read') ? '<div class="mt-3 text-xs text-slate-500">Active accounts available in the dashboard list: ' + state.accounts.length + '</div>' : '') + '</section>'
                : '') +
            (can('accounting.funds.read') || can('accounting.funds.manage')
                ? '<section class="bm-card rounded-2xl p-5"><p class="bm-kicker">Fund accounting</p><h3 class="mt-1 text-base font-bold text-white">Church funds</h3>' + fundForm() + (can('accounting.funds.read') ? '<div class="mt-3 text-xs text-slate-500">Active funds available in the dashboard list: ' + state.funds.length + '</div>' : '') + '</section>'
                : '') +
            '</div>' +
            (can('accounting.periods.read') || can('accounting.periods.manage') || can('accounting.periods.reopen')
                ? '<section class="bm-card rounded-2xl p-5"><p class="bm-kicker">Posting controls</p><h3 class="mt-1 text-base font-bold text-white">Accounting periods</h3><p class="mt-2 text-sm text-slate-400">Close only elapsed periods after server-side readiness checks. Reopening is separately permissioned and independently audited.</p>' + renderPeriodManagement() + '</section>'
                : '') +
            '<p class="text-xs leading-5 text-slate-500">Management actions are re-authorized by database RPCs. The browser does not write accounting tables directly. The native multicurrency journal feature gate remains in its current disabled state until a separately approved activation and end-to-end test.</p>' +
            '</div>';
        bindEvents();
    }

    async function refresh() {
        const tasks = [];
        tasks.push((can('accounting.settings.read') || can('accounting.settings.manage'))
            ? state.client.from('accounting_settings').select('functional_currency,timezone_name,fiscal_year_start_month,setup_completed_at,native_multicurrency_journals_enabled').eq('church_id', state.churchId).maybeSingle()
            : Promise.resolve({ data: null, error: null }));
        tasks.push(can('accounting.accounts.read')
            ? state.client.from('accounting_accounts').select('id,account_code,account_name,account_type,normal_balance,allow_direct_posting,is_active').eq('church_id', state.churchId).eq('is_active', true).order('account_code').limit(1000)
            : Promise.resolve({ data: [], error: null }));
        tasks.push(can('accounting.funds.read')
            ? state.client.from('accounting_funds').select('id,fund_code,fund_name,fund_type,is_default,is_active').eq('church_id', state.churchId).eq('is_active', true).order('fund_code').limit(500)
            : Promise.resolve({ data: [], error: null }));
        tasks.push(can('accounting.periods.read')
            ? state.client.from('accounting_periods').select('id,period_code,period_name,start_date,end_date,status').eq('church_id', state.churchId).order('start_date', { ascending: false }).limit(60)
            : Promise.resolve({ data: [], error: null }));
        const [settings, accounts, funds, periods] = await Promise.all(tasks);
        for (const item of [settings, accounts, funds, periods]) if (item.error) throw item.error;
        state.settings = settings.data || null;
        state.accounts = accounts.data || [];
        state.funds = funds.data || [];
        state.periods = periods.data || [];
        render();
    }

    async function runForm(form, action) {
        if (state.busy) return;
        setBusy(true);
        const button = form.querySelector('button[type="submit"]');
        if (button) button.disabled = true;
        try {
            const values = new FormData(form);
            if (action === 'account') {
                if (!can('accounting.accounts.manage')) throw new Error('You do not have permission to manage the chart of accounts.');
                const payload = {
                    p_church_id: state.churchId,
                    p_account_code: String(values.get('account_code') || '').trim(),
                    p_account_name: String(values.get('account_name') || '').trim(),
                    p_account_type: String(values.get('account_type') || ''),
                    p_normal_balance: String(values.get('normal_balance') || ''),
                    p_parent_account_id: String(values.get('parent_account_id') || '') || null,
                    p_description: String(values.get('description') || '').trim() || null,
                    p_allow_direct_posting: values.get('allow_direct_posting') === 'on'
                };
                const result = await state.client.rpc('create_accounting_account', payload);
                if (result.error) throw result.error;
                await refresh();
                document.getElementById('refresh-button')?.click();
                message('Chart-of-accounts entry created and recorded in the accounting audit log.', 'success');
            } else if (action === 'fund') {
                if (!can('accounting.funds.manage')) throw new Error('You do not have permission to manage church funds.');
                const type = String(values.get('fund_type') || '');
                const description = String(values.get('restriction_description') || '').trim();
                const authority = String(values.get('designation_authority') || '').trim();
                const designationDate = String(values.get('designation_date') || '');
                if (type === 'donor_restricted' && !description) throw new Error('Donor-restricted funds require a restriction description.');
                if (type === 'board_designated' && (!authority || !designationDate)) throw new Error('Board-designated funds require the designation authority and date.');
                const result = await state.client.rpc('create_accounting_fund', {
                    p_church_id: state.churchId,
                    p_fund_code: String(values.get('fund_code') || '').trim(),
                    p_fund_name: String(values.get('fund_name') || '').trim(),
                    p_fund_type: type,
                    p_restriction_description: description || null,
                    p_restriction_reference: String(values.get('restriction_reference') || '').trim() || null,
                    p_designation_authority: authority || null,
                    p_designation_date: designationDate || null
                });
                if (result.error) throw result.error;
                await refresh();
                document.getElementById('refresh-button')?.click();
                message('Accounting fund created and recorded in the accounting audit log.', 'success');
            } else if (action === 'initialize') {
                if (!can('accounting.settings.manage')) throw new Error('Only a Finance Administrator with accounting.settings.manage can initialize this church.');
                if (state.settings) throw new Error('Accounting settings already exist. Automatic initialization is disabled.');
                const currency = String(values.get('functional_currency') || '').trim().toUpperCase();
                const timezone = String(values.get('timezone_name') || '').trim();
                const month = Number(values.get('fiscal_year_start_month'));
                if (!state.currencies.some((item) => item.currency_code === currency)) throw new Error('Choose a current platform-supported ISO currency.');
                if (!timezone || timezone.length > 100 || !Number.isInteger(month) || month < 1 || month > 12) throw new Error('Enter a valid IANA time zone and fiscal-year start month.');
                const precision = await state.client.rpc('accounting_currency_minor_unit', { p_currency_code: currency });
                if (precision.error) throw precision.error;
                if (!window.confirm('Initialize accounting in ' + currency + ' with time zone ' + timezone + ' and fiscal-year start month ' + month + '? This creates a starter chart of accounts, default fund and twelve monthly periods.')) return;
                const result = await state.client.rpc('initialize_church_accounting', {
                    p_church_id: state.churchId,
                    p_functional_currency: currency,
                    p_timezone_name: timezone,
                    p_fiscal_year_start_month: month
                });
                if (result.error) throw result.error;
                await refresh();
                document.getElementById('refresh-button')?.click();
                message('Accounting initialized. ' + Number(result.data?.accounts_created || 0) + ' starter accounts and ' + Number(result.data?.periods_created || 0) + ' monthly periods created.', 'success');
            } else if (action === 'timezone') {
                if (!can('accounting.settings.manage') || !state.settings?.functional_currency) throw new Error('You do not have permission to update accounting settings.');
                const timezone = String(values.get('timezone_name') || '').trim();
                if (!timezone || timezone.length > 100) throw new Error('Enter an IANA time-zone name.');
                if (!window.confirm('Update the church time zone to ' + timezone + '? Date-sensitive accounting checks will use this time zone.')) return;
                const result = await state.client.rpc('update_church_accounting_settings', {
                    p_church_id: state.churchId,
                    p_functional_currency: state.settings.functional_currency,
                    p_timezone_name: timezone
                });
                if (result.error) throw result.error;
                await refresh();
                document.getElementById('refresh-button')?.click();
                message('Church accounting time zone updated and audited.', 'success');
            }
            form.reset();
            await refresh();
        } catch (error) {
            message(error.message || 'Accounting administration action failed.', 'error');
        } finally {
            setBusy(false);
            if (button && button.isConnected) button.disabled = false;
        }
    }

    async function handlePeriodAction(button) {
        if (!button || state.busy) return;
        const action = button.dataset.periodAction;
        const periodId = button.dataset.periodId;
        if (action === 'close' && !can('accounting.periods.manage')) throw new Error('You do not have permission to close accounting periods.');
        if (action === 'reopen' && !can('accounting.periods.reopen')) throw new Error('You do not have permission to reopen accounting periods.');
        if (action === 'create-next-year' && !can('accounting.periods.manage')) throw new Error('You do not have permission to create the next fiscal year.');

        let reason = '';
        if (action === 'close' || action === 'reopen') {
            reason = String(window.prompt(action === 'close'
                ? 'Enter the reason for closing this accounting period (10–500 characters):'
                : 'Enter the reason for reopening this accounting period (10–500 characters):') || '').trim();
            if (reason.length < 10 || reason.length > 500) {
                if (reason) message('The reason must contain between 10 and 500 characters.', 'error');
                return;
            }
        }
        const label = action === 'close' ? 'close this period' : action === 'reopen' ? 'reopen this period' : 'generate the next fiscal year (twelve monthly periods)';
        if (!window.confirm('Are you sure you want to ' + label + '? Server-side readiness and authorization checks will run and the action will be audited.')) return;

        setBusy(true);
        button.disabled = true;
        try {
            let result;
            if (action === 'close') result = await state.client.rpc('accounting_close_period', { p_period_id: periodId, p_reason: reason });
            else if (action === 'reopen') result = await state.client.rpc('accounting_reopen_period', { p_period_id: periodId, p_reason: reason });
            else if (action === 'create-next-year') result = await state.client.rpc('create_next_church_accounting_fiscal_year', { p_church_id: state.churchId });
            else return;
            if (result.error) throw result.error;
            const successMessage = action === 'close' ? 'Accounting period closed after readiness checks passed.'
                : action === 'reopen' ? 'Accounting period reopened with an independent authorization and audit record.'
                    : 'The next fiscal year and its monthly periods were generated.';
            await refresh();
            document.getElementById('refresh-button')?.click();
            message(successMessage, 'success');
        } finally {
            setBusy(false);
            if (button.isConnected) button.disabled = false;
        }
    }

    function bindEvents() {
        const host = document.getElementById('accounting-admin-tools');
        if (!host || host.dataset.bound === 'true') return;
        host.dataset.bound = 'true';
        host.addEventListener('submit', async (event) => {
            const form = event.target;
            if (form.matches('[data-account-form]')) { event.preventDefault(); await runForm(form, 'account'); }
            else if (form.matches('[data-fund-form]')) { event.preventDefault(); await runForm(form, 'fund'); }
            else if (form.matches('[data-initialize-form]')) { event.preventDefault(); await runForm(form, 'initialize'); }
            else if (form.matches('[data-timezone-form]')) { event.preventDefault(); await runForm(form, 'timezone'); }
        });
        host.addEventListener('click', async (event) => {
            const button = event.target.closest('button[data-period-action]');
            if (!button) return;
            try { await handlePeriodAction(button); }
            catch (error) { message(error.message || 'The accounting period action failed.', 'error'); setBusy(false); }
        });
    }

    async function init() {
        try {
            state.client = await getClient();
            const auth = await state.client.auth.getUser();
            if (auth.error || !auth.data?.user) return;
            state.user = auth.data.user;

            const profileResult = await state.client.from('profiles')
                .select('id,church_id,status,is_blocked')
                .eq('id', state.user.id).maybeSingle();
            if (profileResult.error) throw profileResult.error;
            const profile = profileResult.data;
            if (!profile || !profile.church_id || profile.status !== 'active' || profile.is_blocked === true) return;
            state.churchId = profile.church_id;

            await loadPermissions();
            const anyReadOrManage = Object.values(state.permissions).some(Boolean);
            if (!anyReadOrManage) return;

            if ((can('accounting.settings.read') || can('accounting.settings.manage')) && !state.settings) {
                // Settings are loaded alongside the other reference data below.
            }
            await loadReferenceData();

            if (!Object.values(state.permissions).some(Boolean)) return;
            const host = document.getElementById('accounting-admin-tools');
            if (host) host.classList.remove('hidden');
            render();
        } catch (error) {
            console.error('Accounting administration could not initialize:', error);
            const host = document.getElementById('accounting-admin-tools');
            if (host) {
                host.classList.remove('hidden');
                host.innerHTML = '<section class="rounded-xl border border-rose-800 bg-rose-950/25 p-4 text-sm text-rose-200">Accounting administration controls are unavailable: ' + escapeHtml(error.message || 'Permission or configuration data could not be loaded.') + '</section>';
            }
        }
    }

    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init, { once: true });
    else init();
})();