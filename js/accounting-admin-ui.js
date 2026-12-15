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
        'accounting.currencies.read',
        'accounting.approvals.rules.manage',
        'accounting.fiscal_year.read',
        'accounting.fiscal_year.configure',
        'accounting.fiscal_year.prepare',
        'accounting.fiscal_year.close',
        'accounting.journals.create',
        'accounting.journals.read'
    ];

    const GIVING_CATEGORIES = ['Tithes', 'Offerings', 'Building Fund', 'Missions & Outreach', 'Special Seed'];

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
        fundMappings: [],
        givingMappings: [],
        closeRuns: [],
        closeJournalStatuses: {},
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

        requests.push((can('accounting.settings.read') || can('accounting.settings.manage') || can('accounting.approvals.rules.manage'))
            ? state.client.from('accounting_settings')
                .select('functional_currency,timezone_name,fiscal_year_start_month,setup_completed_at,native_multicurrency_journals_enabled,journal_approval_threshold')
                .eq('church_id', state.churchId).maybeSingle()
            : Promise.resolve({ data: null, error: null }));

        requests.push(can('accounting.accounts.read')
            ? state.client.from('accounting_accounts')
                .select('id,account_code,account_name,account_type,normal_balance,allow_direct_posting,is_active,currency_code')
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
                .select('id,period_code,period_name,period_type,start_date,end_date,status')
                .eq('church_id', state.churchId)
                .order('start_date', { ascending: false }).limit(60)
            : Promise.resolve({ data: [], error: null }));

        requests.push((can('accounting.settings.manage') || can('accounting.currencies.read') || can('accounting.approvals.rules.manage'))
            ? state.client.from('accounting_currency_catalog')
                .select('currency_code,currency_name,minor_unit_exponent')
                .eq('is_current', true).eq('is_platform_supported', true)
                .order('currency_code', { ascending: true }).limit(300)
            : Promise.resolve({ data: [], error: null }));

        requests.push(can('accounting.fiscal_year.read')
            ? state.client.from('accounting_fund_net_asset_mappings')
                .select('id,fund_id,net_asset_account_id,change_reason')
                .eq('church_id', state.churchId)
            : Promise.resolve({ data: [], error: null }));

        requests.push(can('accounting.settings.read')
            ? state.client.from('accounting_giving_category_mappings')
                .select('id,giving_category,income_account_id,clearing_account_id,fund_id,department_id,is_active')
                .eq('church_id', state.churchId)
            : Promise.resolve({ data: [], error: null }));

        requests.push(can('accounting.fiscal_year.read')
            ? state.client.from('accounting_fiscal_year_close_runs')
                .select('id,fiscal_year_start,fiscal_year_end,final_period_id,status,reason,journal_id,prepared_by,prepared_at,closed_by,closed_at')
                .eq('church_id', state.churchId)
                .order('fiscal_year_start', { ascending: false }).limit(20)
            : Promise.resolve({ data: [], error: null }));

        const [settings, accounts, funds, periods, currencies, fundMappings, givingMappings, closeRuns] = await Promise.all(requests);
        for (const result of [settings, accounts, funds, periods, currencies, fundMappings, givingMappings, closeRuns]) {
            if (result.error) throw result.error;
        }
        state.settings = settings.data || null;
        state.accounts = accounts.data || [];
        state.funds = funds.data || [];
        state.periods = periods.data || [];
        state.currencies = currencies.data || [];
        state.fundMappings = fundMappings.data || [];
        state.givingMappings = givingMappings.data || [];
        state.closeRuns = closeRuns.data || [];

        state.closeJournalStatuses = {};
        const closeJournalIds = [...new Set(state.closeRuns.map((run) => run.journal_id).filter(Boolean))];
        if (can('accounting.journals.read') && closeJournalIds.length) {
            const journals = await state.client.from('accounting_journals')
                .select('id,status')
                .eq('church_id', state.churchId)
                .in('id', closeJournalIds);
            if (journals.error) throw journals.error;
            state.closeJournalStatuses = Object.fromEntries((journals.data || []).map((journal) => [journal.id, journal.status]));
        }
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
            if (!state.currencies.length || !state.currencies.some((item) => ['UGX', 'USD'].includes(item.currency_code))) {
                return '<section class="rounded-2xl border border-amber-800 bg-amber-950/25 p-5"><h3 class="font-semibold text-amber-100">Accounting setup unavailable</h3><p class="mt-2 text-sm text-amber-100/80">The supported ISO currency catalogue is not available. Current ledger setup supports UGX and USD as functional currencies; wider catalogue currencies remain for separately enabled native-currency and reporting use.</p></section>';
            }
            const functionalCurrencies = state.currencies.filter((item) => ['UGX', 'USD'].includes(item.currency_code));
            const currencyOptions = functionalCurrencies.map((item) =>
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
                '<p class="mt-2 text-sm leading-6 text-slate-400">This creates the starter chart of accounts, default unrestricted fund and twelve monthly posting periods. The current accounting core supports UGX and USD as functional currencies. Choose the church functional currency and time zone deliberately. Functional currency cannot be changed after initialization without a separately reviewed ledger translation.</p>' +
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

    function approvalThresholdMarkup() {
        if (!can('accounting.approvals.rules.manage') || !state.settings) return '';
        const currency = state.settings.functional_currency || '';
        const meta = state.currencies.find((item) => item.currency_code === currency);
        const exponent = Number(meta?.minor_unit_exponent);
        if (!Number.isInteger(exponent) || exponent < 0 || exponent > 4) {
            return '<section class="rounded-xl border border-amber-800 bg-amber-950/25 p-4 text-sm text-amber-100"><h3 class="font-semibold">Journal approval threshold</h3><p class="mt-1">The functional currency precision metadata is unavailable, so the threshold cannot be changed safely.</p></section>';
        }
        const step = Math.pow(10, -exponent);
        const threshold = Number(state.settings.journal_approval_threshold ?? 0);
        return '<section class="rounded-2xl border border-slate-700 bg-slate-900/60 p-5">' +
            '<p class="bm-kicker">Journal controls</p><h3 class="mt-1 text-base font-bold text-white">Journal approval threshold</h3>' +
            '<p class="mt-2 text-sm leading-6 text-slate-400">A journal whose total debits are equal to or greater than this amount is flagged for independent approval when submitted. A value of zero requires approval for every submitted journal.</p>' +
            '<form data-approval-threshold-form class="mt-4 flex flex-col gap-3 sm:flex-row sm:items-end">' +
            '<label class="flex-1 text-xs font-semibold text-slate-300">Threshold (' + escapeHtml(currency) + ')<input name="threshold" type="number" min="0" step="' + step + '" required value="' + escapeHtml(Number.isFinite(threshold) ? threshold : 0) + '" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2.5 text-sm text-white"></label>' +
            '<button type="submit" class="rounded-lg bg-blue-600 px-4 py-2.5 text-sm font-semibold text-white hover:bg-blue-500">Save approval threshold</button></form>' +
            '<p class="mt-2 text-xs text-slate-500">The server validates the current ISO 4217 minor-unit exponent and records every threshold change in the accounting audit log.</p></section>';
    }

    function givingCategoryMappingMarkup() {
        if (!can('accounting.settings.read')) return '';

        const currency = String(state.settings?.functional_currency || '').trim().toUpperCase();
        const canManage = can('accounting.settings.manage');
        const referenceDataReady = can('accounting.accounts.read') && can('accounting.funds.read');
        const mappingByCategory = new Map(state.givingMappings.map((mapping) => [mapping.giving_category, mapping]));
        const incomeAccounts = state.accounts.filter((account) =>
            account.account_type === 'income' &&
            account.normal_balance === 'credit' &&
            account.allow_direct_posting === true &&
            account.is_active === true &&
            account.currency_code === currency
        );
        const clearingAccounts = state.accounts.filter((account) =>
            account.account_type === 'asset' &&
            account.normal_balance === 'debit' &&
            account.allow_direct_posting === true &&
            account.is_active === true &&
            account.currency_code === currency
        );
        const funds = state.funds.filter((fund) => fund.is_active === true);

        const accountLabel = (account) =>
            escapeHtml(account.account_code) + ' · ' + escapeHtml(account.account_name);
        const optionsFor = (items, selectedId, placeholder, labelFor) =>
            '<option value="">Select ' + escapeHtml(placeholder) + '</option>' +
            items.map((item) =>
                '<option value="' + escapeHtml(item.id) + '"' +
                (item.id === selectedId ? ' selected' : '') + '>' + labelFor(item) + '</option>'
            ).join('');

        const rows = GIVING_CATEGORIES.map((category) => {
            const mapping = mappingByCategory.get(category) || null;
            const status = mapping?.is_active === true
                ? '<span class="rounded-full border border-emerald-800 bg-emerald-950/30 px-2 py-1 text-xs font-semibold text-emerald-200">Configured</span>'
                : mapping
                    ? '<span class="rounded-full border border-amber-800 bg-amber-950/30 px-2 py-1 text-xs font-semibold text-amber-200">Inactive</span>'
                    : '<span class="rounded-full border border-amber-800 bg-amber-950/30 px-2 py-1 text-xs font-semibold text-amber-200">Needs mapping</span>';

            let editor = '';
            if (canManage && referenceDataReady && currency && incomeAccounts.length && clearingAccounts.length && funds.length) {
                editor = '<form data-giving-mapping-form data-giving-category="' + escapeHtml(category) + '" class="mt-3 grid grid-cols-1 gap-2 lg:grid-cols-3">' +
                    '<label class="text-xs font-semibold text-slate-300">Income account<select name="income_account_id" required class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white">' +
                    optionsFor(incomeAccounts, mapping?.income_account_id, 'income account', accountLabel) + '</select></label>' +
                    '<label class="text-xs font-semibold text-slate-300">Pesapal clearing account<select name="clearing_account_id" required class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white">' +
                    optionsFor(clearingAccounts, mapping?.clearing_account_id, 'clearing account', accountLabel) + '</select></label>' +
                    '<label class="text-xs font-semibold text-slate-300">Fund<select name="fund_id" required class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white">' +
                    optionsFor(funds, mapping?.fund_id, 'fund', (fund) => escapeHtml(fund.fund_code) + ' · ' + escapeHtml(fund.fund_name)) + '</select></label>' +
                    '<label class="flex items-center gap-2 text-xs text-slate-300 lg:col-span-2"><input type="checkbox" name="is_active" class="rounded border-slate-600 bg-slate-950"' +
                    (mapping ? (mapping.is_active === true ? ' checked' : '') : ' checked') +
                    '> Active for future verified Pesapal donations</label>' +
                    '<button type="submit" class="rounded-lg bg-blue-600 px-3 py-2 text-xs font-semibold text-white hover:bg-blue-500">Save ' + escapeHtml(category) + ' mapping</button>' +
                    '</form>';
            }

            const selectedIncome = incomeAccounts.find((account) => account.id === mapping?.income_account_id);
            const selectedClearing = clearingAccounts.find((account) => account.id === mapping?.clearing_account_id);
            const selectedFund = funds.find((fund) => fund.id === mapping?.fund_id);
            const summary = mapping
                ? '<p class="mt-1 text-[11px] text-slate-500">Current: ' +
                    escapeHtml(selectedIncome ? selectedIncome.account_code + ' · ' + selectedIncome.account_name : 'Income account unavailable') +
                    ' / ' + escapeHtml(selectedClearing ? selectedClearing.account_code + ' · ' + selectedClearing.account_name : 'Clearing account unavailable') +
                    ' / ' + escapeHtml(selectedFund ? selectedFund.fund_name : 'Fund unavailable') + '</p>'
                : '<p class="mt-1 text-[11px] text-slate-500">No account or fund has been selected for this category.</p>';

            return '<div class="border-t border-slate-800 py-3"><div class="flex flex-wrap items-center justify-between gap-2"><div><p class="text-sm font-semibold text-slate-100">' +
                escapeHtml(category) + '</p>' + summary + '</div>' + status + '</div>' + editor + '</div>';
        }).join('');

        let readiness = '';
        if (!currency) {
            readiness = '<p class="mt-3 rounded-lg border border-amber-800 bg-amber-950/25 p-3 text-xs text-amber-100">Initialize church accounting before configuring giving-category mappings.</p>';
        } else if (canManage && !referenceDataReady) {
            readiness = '<p class="mt-3 rounded-lg border border-amber-800 bg-amber-950/25 p-3 text-xs text-amber-100">Your account also needs accounting.accounts.read and accounting.funds.read to select validated ledger accounts and funds.</p>';
        } else if (canManage && (!incomeAccounts.length || !clearingAccounts.length || !funds.length)) {
            readiness = '<p class="mt-3 rounded-lg border border-amber-800 bg-amber-950/25 p-3 text-xs text-amber-100">Create or activate an income account, an asset clearing account and a fund in the church functional currency before saving a mapping.</p>';
        } else if (!canManage) {
            readiness = '<p class="mt-3 text-xs text-slate-500">Read-only view. A Finance Administrator with accounting.settings.manage can update these mappings.</p>';
        }

        return '<section class="bm-card rounded-2xl p-5"><p class="bm-kicker">Giving and Pesapal</p><h3 class="mt-1 text-base font-bold text-white">Giving-category accounting mappings</h3>' +
            '<p class="mt-2 text-sm leading-6 text-slate-400">Each verified donation category needs an active income account, Pesapal clearing account and fund in the church functional currency. The server validates account type, balance, posting permission and church ownership, then records the change in the accounting audit log. No mapping is created automatically.</p>' +
            rows + readiness +
            '<p class="mt-3 text-xs leading-5 text-slate-500">After correcting a mapping, an existing completed payment in the review queue must be checked again using the same payment reference so accounting capture can retry. Do not submit a second donation to repair an earlier one.</p>' +
            '</section>';
    }

    function fundNetAssetMappingMarkup() {
        if ((!can('accounting.fiscal_year.read') && !can('accounting.fiscal_year.configure')) || !can('accounting.funds.read')) return '';
        const canConfigure = can('accounting.fiscal_year.configure');
        const functionalCurrency = state.settings?.functional_currency || '';
        const eligibleAccounts = state.accounts.filter((account) =>
            account.account_type === 'net_assets' &&
            account.normal_balance === 'credit' &&
            account.allow_direct_posting === true &&
            account.currency_code === functionalCurrency &&
            account.is_active === true
        );
        const mappingByFund = new Map(state.fundMappings.map((mapping) => [mapping.fund_id, mapping]));
        const rows = state.funds.map((fund) => {
            const mapping = mappingByFund.get(fund.id);
            const target = eligibleAccounts.find((account) => account.id === mapping?.net_asset_account_id);
            const status = target
                ? '<span class="rounded-full border border-emerald-800 bg-emerald-950/30 px-2 py-1 text-xs font-semibold text-emerald-200">Mapped</span>'
                : '<span class="rounded-full border border-amber-800 bg-amber-950/30 px-2 py-1 text-xs font-semibold text-amber-200">Needs mapping</span>';
            const options = '<option value="">Choose a net-asset account…</option>' + eligibleAccounts.map((account) =>
                '<option value="' + escapeHtml(account.id) + '"' + (account.id === mapping?.net_asset_account_id ? ' selected' : '') + '>' +
                escapeHtml(account.account_code) + ' · ' + escapeHtml(account.account_name) +
                '</option>'
            ).join('');
            const form = canConfigure
                ? '<form data-fund-mapping-form data-fund-id="' + escapeHtml(fund.id) + '" class="mt-3 grid grid-cols-1 gap-2 sm:grid-cols-[minmax(0,1fr)_minmax(0,1fr)_auto]">' +
                    '<select name="net_asset_account_id" required class="rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white">' + options + '</select>' +
                    '<input name="reason" required minlength="10" maxlength="500" placeholder="Reason for mapping (10–500 characters)" class="rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white">' +
                    '<button type="submit" class="rounded-lg border border-blue-700 bg-blue-600 px-3 py-2 text-xs font-semibold text-white hover:bg-blue-500">Save mapping</button></form>'
                : '';
            return '<div class="border-t border-slate-800 py-3"><div class="flex flex-wrap items-center justify-between gap-2"><div><p class="text-sm font-semibold text-slate-100">' + escapeHtml(fund.fund_name) + '</p><p class="mt-0.5 text-xs text-slate-500">' + escapeHtml(fund.fund_code) + ' · ' + escapeHtml(fund.fund_type) + '</p></div>' +
                status + '</div>' +
                (target ? '<p class="mt-2 text-xs text-slate-400">Net assets: ' + escapeHtml(target.account_code) + ' · ' + escapeHtml(target.account_name) + '</p>' :
                    '<p class="mt-2 text-xs text-amber-200">No valid functional-currency net-asset account is mapped to this fund.</p>') +
                form + '</div>';
        }).join('');
        return '<section class="rounded-2xl border border-slate-700 bg-slate-900/60 p-5"><p class="bm-kicker">Year-end readiness</p><h3 class="mt-1 text-base font-bold text-white">Fund net-asset mappings</h3>' +
            '<p class="mt-2 text-sm leading-6 text-slate-400">Every fund with income or expense activity needs a valid, active, credit-normal, direct-posting net-asset account in the functional currency before a fiscal-year close can be prepared. Changes are server-validated and audited.</p>' +
            (eligibleAccounts.length ? rows : '<p class="mt-3 rounded-lg border border-amber-800 bg-amber-950/25 p-3 text-sm text-amber-100">No eligible net-asset accounts are available. Create or activate an appropriate net-asset account in the church functional currency first.</p>') +
            '</section>';
    }

    function addUtcMonths(dateString, months) {
        const date = new Date(dateString + 'T00:00:00.000Z');
        date.setUTCMonth(date.getUTCMonth() + months);
        return date.toISOString().slice(0, 10);
    }

    function previousUtcDay(dateString) {
        const date = new Date(dateString + 'T00:00:00.000Z');
        date.setUTCDate(date.getUTCDate() - 1);
        return date.toISOString().slice(0, 10);
    }

    function eligibleFiscalYearStarts() {
        const timezone = state.settings?.timezone_name || 'UTC';
        const today = todayInZone(timezone);
        const startMonth = Number(state.settings?.fiscal_year_start_month || 1);
        const monthlyPeriods = state.periods.filter((period) => period.period_type === 'monthly');
        const starts = monthlyPeriods
            .filter((period) => period.start_date.slice(8, 10) === '01' &&
                Number(period.start_date.slice(5, 7)) === startMonth)
            .map((period) => period.start_date);

        return starts.filter((start) => {
            const end = previousUtcDay(addUtcMonths(start, 12));
            if (end >= today || state.closeRuns.some((run) => run.fiscal_year_start === start)) return false;
            for (let month = 0; month < 12; month += 1) {
                const periodStart = addUtcMonths(start, month);
                const periodEnd = previousUtcDay(addUtcMonths(start, month + 1));
                const period = monthlyPeriods.find((item) => item.start_date === periodStart && item.end_date === periodEnd);
                if (!period || period.status !== (month === 11 ? 'open' : 'closed')) return false;
            }
            return true;
        }).sort();
    }

    function fiscalYearCloseMarkup() {
        if (!can('accounting.fiscal_year.read') && !can('accounting.fiscal_year.prepare') && !can('accounting.fiscal_year.close')) return '';
        const starts = eligibleFiscalYearStarts();
        const prepForm = can('accounting.fiscal_year.prepare') && can('accounting.journals.create')
            ? starts.length
                ? '<form data-fiscal-year-prepare-form class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-[minmax(0,1fr)_minmax(0,2fr)_auto]">' +
                    '<label class="text-xs font-semibold text-slate-300">Fiscal year to prepare<select name="fiscal_year_start" required class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2.5 text-sm text-white">' +
                    starts.map((start) => '<option value="' + escapeHtml(start) + '">' + escapeHtml(start) + ' – ' + escapeHtml(previousUtcDay(addUtcMonths(start, 12))) + '</option>').join('') +
                    '</select></label>' +
                    '<label class="text-xs font-semibold text-slate-300">Preparation reason<textarea name="reason" required minlength="10" maxlength="500" rows="2" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2.5 text-sm text-white" placeholder="Explain why this fiscal year is being prepared for close"></textarea></label>' +
                    '<button type="submit" class="self-end rounded-lg bg-blue-600 px-4 py-2.5 text-sm font-semibold text-white hover:bg-blue-500">Prepare close</button></form>'
                : '<p class="mt-3 rounded-lg border border-slate-800 bg-slate-950/40 p-3 text-sm text-slate-400">No elapsed fiscal year currently meets the monthly-period requirement. The first eleven monthly periods must be closed and the final month must remain open. The server will also check unresolved journals, source events, reconciliations, FX valuations and fund mappings.</p>'
            : '';
        const runs = state.closeRuns.map((run) => {
            const journalStatus = run.journal_id ? state.closeJournalStatuses[run.journal_id] : null;
            const hasPostedJournal = !run.journal_id || journalStatus === 'posted';
            const canFinalize = can('accounting.fiscal_year.close') &&
                run.status === 'prepared' &&
                run.prepared_by !== state.user?.id &&
                hasPostedJournal;
            let nextStep = '';
            if (run.status === 'closed') {
                nextStep = '<span class="text-xs text-emerald-300">Closed</span>';
            } else if (run.status === 'prepared' && run.prepared_by === state.user?.id) {
                nextStep = '<span class="text-xs text-amber-200">A different authorized Finance Administrator must finalize this close.</span>';
            } else if (run.journal_id && journalStatus !== 'posted') {
                nextStep = '<span class="text-xs text-amber-200">Post the independently approved closing journal in the Journals workspace before finalizing.</span>';
            } else if (canFinalize) {
                nextStep = '<button type="button" data-fiscal-year-action="finalize" data-close-run-id="' + escapeHtml(run.id) + '" class="rounded-lg border border-blue-700 bg-blue-600 px-3 py-2 text-xs font-semibold text-white hover:bg-blue-500">Finalize close</button>';
            } else {
                nextStep = '<span class="text-xs text-slate-500">Awaiting an authorized independent reviewer.</span>';
            }
            const journalLink = run.journal_id
                ? '<a href="accounting.html#journals" class="text-xs font-semibold text-blue-300 underline">Open closing journal ' + escapeHtml(run.journal_id.slice(0, 8)) + '</a>'
                : '<span class="text-xs text-slate-500">No closing journal required for a zero net result.</span>';
            return '<div class="border-t border-slate-800 py-3"><div class="flex flex-wrap items-start justify-between gap-2"><div><p class="text-sm font-semibold text-white">' + escapeHtml(run.fiscal_year_start) + ' – ' + escapeHtml(run.fiscal_year_end) + '</p><p class="mt-1 text-xs text-slate-500">Prepared ' + escapeHtml(new Date(run.prepared_at).toLocaleDateString()) + '</p></div><span class="rounded-full border border-slate-700 px-2 py-1 text-xs text-slate-300">' + escapeHtml(run.status) + '</span></div><div class="mt-2 flex flex-wrap items-center justify-between gap-2">' + journalLink + nextStep + '</div></div>';
        }).join('');
        return '<section class="rounded-2xl border border-slate-700 bg-slate-900/60 p-5"><p class="bm-kicker">Financial year-end</p><h3 class="mt-1 text-base font-bold text-white">Fiscal-year close workflow</h3>' +
            '<p class="mt-2 text-sm leading-6 text-slate-400">Preparation builds a snapshot and, when required, a standard manual draft journal. The closing journal must be submitted, independently approved and posted through the normal journal workflow. A different authorized Finance Administrator must then finalize the close. The database repeats the readiness checks at finalization.</p>' +
            prepForm +
            (state.closeRuns.length ? '<div class="mt-4"><h4 class="text-xs font-bold uppercase tracking-wide text-slate-400">Close runs</h4>' + runs + '</div>' : '<p class="mt-4 text-xs text-slate-500">No fiscal-year close runs have been recorded for this church.</p>') +
            '</section>';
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
            approvalThresholdMarkup() +
            '<div class="grid grid-cols-1 gap-4 xl:grid-cols-2">' +
            (can('accounting.accounts.read') || can('accounting.accounts.manage')
                ? '<section class="bm-card rounded-2xl p-5"><p class="bm-kicker">Ledger structure</p><h3 class="mt-1 text-base font-bold text-white">Chart of accounts</h3>' + accountForm() + (can('accounting.accounts.read') ? '<div class="mt-3 text-xs text-slate-500">Active accounts available in the dashboard list: ' + state.accounts.length + '</div>' : '') + '</section>'
                : '') +
            (can('accounting.funds.read') || can('accounting.funds.manage')
                ? '<section class="bm-card rounded-2xl p-5"><p class="bm-kicker">Fund accounting</p><h3 class="mt-1 text-base font-bold text-white">Church funds</h3>' + fundForm() + (can('accounting.funds.read') ? '<div class="mt-3 text-xs text-slate-500">Active funds available in the dashboard list: ' + state.funds.length + '</div>' : '') + '</section>'
                : '') +
            '</div>' +
            givingCategoryMappingMarkup() +
            fundNetAssetMappingMarkup() +
            fiscalYearCloseMarkup() +
            (can('accounting.periods.read') || can('accounting.periods.manage') || can('accounting.periods.reopen')
                ? '<section class="bm-card rounded-2xl p-5"><p class="bm-kicker">Posting controls</p><h3 class="mt-1 text-base font-bold text-white">Accounting periods</h3><p class="mt-2 text-sm text-slate-400">Close only elapsed periods after server-side readiness checks. Reopening is separately permissioned and independently audited.</p>' + renderPeriodManagement() + '</section>'
                : '') +
            '<p class="text-xs leading-5 text-slate-500">Management actions are re-authorized by database RPCs. The browser does not write accounting tables directly. The native multicurrency journal feature gate remains in its current disabled state until a separately approved activation and end-to-end test.</p>' +
            '</div>';
        bindEvents();
    }

    async function refresh() {
        const tasks = [];
        tasks.push((can('accounting.settings.read') || can('accounting.settings.manage') || can('accounting.approvals.rules.manage'))
            ? state.client.from('accounting_settings')
                .select('functional_currency,timezone_name,fiscal_year_start_month,setup_completed_at,native_multicurrency_journals_enabled,journal_approval_threshold')
                .eq('church_id', state.churchId).maybeSingle()
            : Promise.resolve({ data: null, error: null }));
        tasks.push(can('accounting.accounts.read')
            ? state.client.from('accounting_accounts')
                .select('id,account_code,account_name,account_type,normal_balance,allow_direct_posting,is_active,currency_code')
                .eq('church_id', state.churchId).eq('is_active', true).order('account_code').limit(1000)
            : Promise.resolve({ data: [], error: null }));
        tasks.push(can('accounting.funds.read')
            ? state.client.from('accounting_funds')
                .select('id,fund_code,fund_name,fund_type,is_default,is_active')
                .eq('church_id', state.churchId).eq('is_active', true).order('fund_code').limit(500)
            : Promise.resolve({ data: [], error: null }));
        tasks.push(can('accounting.periods.read')
            ? state.client.from('accounting_periods')
                .select('id,period_code,period_name,period_type,start_date,end_date,status')
                .eq('church_id', state.churchId).order('start_date', { ascending: false }).limit(60)
            : Promise.resolve({ data: [], error: null }));
        tasks.push((can('accounting.settings.manage') || can('accounting.currencies.read') || can('accounting.approvals.rules.manage'))
            ? state.client.from('accounting_currency_catalog')
                .select('currency_code,currency_name,minor_unit_exponent')
                .eq('is_current', true).eq('is_platform_supported', true)
                .order('currency_code', { ascending: true }).limit(300)
            : Promise.resolve({ data: [], error: null }));
        tasks.push(can('accounting.fiscal_year.read')
            ? state.client.from('accounting_fund_net_asset_mappings')
                .select('id,fund_id,net_asset_account_id,change_reason')
                .eq('church_id', state.churchId)
            : Promise.resolve({ data: [], error: null }));
        tasks.push(can('accounting.settings.read')
            ? state.client.from('accounting_giving_category_mappings')
                .select('id,giving_category,income_account_id,clearing_account_id,fund_id,department_id,is_active')
                .eq('church_id', state.churchId)
            : Promise.resolve({ data: [], error: null }));
        tasks.push(can('accounting.fiscal_year.read')
            ? state.client.from('accounting_fiscal_year_close_runs')
                .select('id,fiscal_year_start,fiscal_year_end,final_period_id,status,reason,journal_id,prepared_by,prepared_at,closed_by,closed_at')
                .eq('church_id', state.churchId)
                .order('fiscal_year_start', { ascending: false }).limit(20)
            : Promise.resolve({ data: [], error: null }));

        const [settings, accounts, funds, periods, currencies, fundMappings, givingMappings, closeRuns] = await Promise.all(tasks);
        for (const item of [settings, accounts, funds, periods, currencies, fundMappings, givingMappings, closeRuns]) {
            if (item.error) throw item.error;
        }

        state.settings = settings.data || null;
        state.accounts = accounts.data || [];
        state.funds = funds.data || [];
        state.periods = periods.data || [];
        state.currencies = currencies.data || [];
        state.fundMappings = fundMappings.data || [];
        state.givingMappings = givingMappings.data || [];
        state.closeRuns = closeRuns.data || [];
        state.closeJournalStatuses = {};

        const closeJournalIds = [...new Set(state.closeRuns.map((run) => run.journal_id).filter(Boolean))];
        if (can('accounting.journals.read') && closeJournalIds.length) {
            const journals = await state.client.from('accounting_journals')
                .select('id,status')
                .eq('church_id', state.churchId)
                .in('id', closeJournalIds);
            if (journals.error) throw journals.error;
            state.closeJournalStatuses = Object.fromEntries((journals.data || []).map((journal) => [journal.id, journal.status]));
        }

        render();
    }

    function showSuccessAfterRefresh(text) {
        return refresh().then(() => {
            document.getElementById('refresh-button')?.click();
            message(text, 'success');
        });
    }

    async function runForm(form, action) {
        if (state.busy) return;
        setBusy(true);
        const button = form.querySelector('button[type="submit"]');
        if (button) button.disabled = true;

        let successMessage = '';
        try {
            const values = new FormData(form);

            if (action === 'account') {
                if (!can('accounting.accounts.manage')) throw new Error('You do not have permission to manage the chart of accounts.');
                const result = await state.client.rpc('create_accounting_account', {
                    p_church_id: state.churchId,
                    p_account_code: String(values.get('account_code') || '').trim(),
                    p_account_name: String(values.get('account_name') || '').trim(),
                    p_account_type: String(values.get('account_type') || ''),
                    p_normal_balance: String(values.get('normal_balance') || ''),
                    p_parent_account_id: String(values.get('parent_account_id') || '') || null,
                    p_description: String(values.get('description') || '').trim() || null,
                    p_allow_direct_posting: values.get('allow_direct_posting') === 'on'
                });
                if (result.error) throw result.error;
                successMessage = 'Chart-of-accounts entry created and recorded in the accounting audit log.';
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
                successMessage = 'Accounting fund created and recorded in the accounting audit log.';
            } else if (action === 'initialize') {
                if (!can('accounting.settings.manage')) throw new Error('Only a Finance Administrator with accounting.settings.manage can initialize this church.');
                if (state.settings) throw new Error('Accounting settings already exist. Automatic initialization is disabled.');
                const currency = String(values.get('functional_currency') || '').trim().toUpperCase();
                const timezone = String(values.get('timezone_name') || '').trim();
                const month = Number(values.get('fiscal_year_start_month'));
                if (!['UGX', 'USD'].includes(currency) || !state.currencies.some((item) => item.currency_code === currency)) {
                    throw new Error('The current accounting core supports UGX and USD as functional currencies. Choose one of those supported currencies.');
                }
                if (!timezone || timezone.length > 100 || !Number.isInteger(month) || month < 1 || month > 12) {
                    throw new Error('Enter a valid IANA time zone and fiscal-year start month.');
                }
                const precision = await state.client.rpc('accounting_currency_minor_unit', {
                    p_currency_code: currency
                });
                if (precision.error) throw precision.error;
                if (!window.confirm('Initialize accounting in ' + currency + ' with time zone ' + timezone + ' and fiscal-year start month ' + month + '? This creates a starter chart of accounts, default fund and twelve monthly periods.')) return;
                const result = await state.client.rpc('initialize_church_accounting', {
                    p_church_id: state.churchId,
                    p_functional_currency: currency,
                    p_timezone_name: timezone,
                    p_fiscal_year_start_month: month
                });
                if (result.error) throw result.error;
                successMessage = 'Accounting initialized. ' + Number(result.data?.accounts_created || 0) + ' starter accounts and ' + Number(result.data?.periods_created || 0) + ' monthly periods created.';
            } else if (action === 'approval-threshold') {
                if (!can('accounting.approvals.rules.manage')) throw new Error('You do not have permission to manage journal approval rules.');
                const raw = String(values.get('threshold') || '').trim();
                const threshold = Number(raw);
                const currency = state.settings?.functional_currency;
                const meta = state.currencies.find((item) => item.currency_code === currency);
                const exponent = Number(meta?.minor_unit_exponent);
                if (!raw || !Number.isFinite(threshold) || threshold < 0) throw new Error('Enter a finite, non-negative approval threshold.');
                if (!Number.isInteger(exponent) || exponent < 0 || exponent > 4) throw new Error('The functional currency precision is unavailable.');
                const factor = Math.pow(10, exponent);
                if (Math.round(threshold * factor) / factor !== threshold) {
                    throw new Error('The threshold has more decimal places than the current functional currency supports.');
                }
                const result = await state.client.rpc('accounting_update_journal_approval_threshold', {
                    p_church_id: state.churchId,
                    p_threshold: threshold
                });
                if (result.error) throw result.error;
                successMessage = 'Journal approval threshold updated and recorded in the accounting audit log.';
            } else if (action === 'giving-mapping') {
                if (!can('accounting.settings.manage') || !can('accounting.settings.read')) {
                    throw new Error('You do not have permission to configure giving-category accounting mappings.');
                }
                if (!can('accounting.accounts.read') || !can('accounting.funds.read')) {
                    throw new Error('Your Finance permissions must include account and fund read access to configure a giving mapping.');
                }
                const category = String(form.dataset.givingCategory || '').trim();
                const incomeAccountId = String(values.get('income_account_id') || '');
                const clearingAccountId = String(values.get('clearing_account_id') || '');
                const fundId = String(values.get('fund_id') || '');
                const mapping = state.givingMappings.find((item) => item.giving_category === category);
                if (!GIVING_CATEGORIES.includes(category) || !incomeAccountId || !clearingAccountId || !fundId) {
                    throw new Error('Choose a supported giving category, income account, clearing account and fund.');
                }
                const incomeAccount = state.accounts.find((account) =>
                    account.id === incomeAccountId &&
                    account.account_type === 'income' &&
                    account.normal_balance === 'credit' &&
                    account.allow_direct_posting === true &&
                    account.is_active === true &&
                    account.currency_code === state.settings?.functional_currency
                );
                const clearingAccount = state.accounts.find((account) =>
                    account.id === clearingAccountId &&
                    account.account_type === 'asset' &&
                    account.normal_balance === 'debit' &&
                    account.allow_direct_posting === true &&
                    account.is_active === true &&
                    account.currency_code === state.settings?.functional_currency
                );
                const fund = state.funds.find((item) => item.id === fundId && item.is_active === true);
                if (!incomeAccount || !clearingAccount || !fund) {
                    throw new Error('The selected income account, clearing account or fund is not active and valid for this church.');
                }
                const active = values.get('is_active') === 'on';
                const description = (mapping ? 'Update' : 'Create') + ' the ' + category +
                    ' mapping using ' + incomeAccount.account_name + ', ' + clearingAccount.account_name +
                    ' and ' + fund.fund_name + (active ? ' and activate it' : ' and leave it inactive') + '?';
                if (!window.confirm(description + ' This affects future accounting capture of verified donations in this category.')) return;
                const result = await state.client.rpc('accounting_upsert_giving_category_mapping', {
                    p_church_id: state.churchId,
                    p_giving_category: category,
                    p_income_account_id: incomeAccountId,
                    p_clearing_account_id: clearingAccountId,
                    p_fund_id: fundId,
                    p_department_id: mapping?.department_id || null,
                    p_is_active: active
                });
                if (result.error) throw result.error;
                successMessage = 'Giving-category mapping saved and audited. Existing completed payments in review must be checked again using the same payment reference; do not create a second payment.';
            } else if (action === 'fund-mapping') {
                if (!can('accounting.fiscal_year.configure')) throw new Error('You do not have permission to configure fund net-asset mappings.');
                const fundId = String(form.dataset.fundId || '');
                const accountId = String(values.get('net_asset_account_id') || '');
                const reason = String(values.get('reason') || '').trim();
                if (!fundId || !accountId) throw new Error('Choose a fund and a net-asset account.');
                if (reason.length < 10 || reason.length > 500) throw new Error('The mapping reason must contain 10–500 characters.');
                const target = state.accounts.find((account) =>
                    account.id === accountId &&
                    account.account_type === 'net_assets' &&
                    account.normal_balance === 'credit' &&
                    account.allow_direct_posting === true &&
                    account.is_active === true &&
                    account.currency_code === state.settings?.functional_currency
                );
                if (!target) throw new Error('The selected target must be an active, direct-posting net-asset account in the church functional currency.');
                const existing = state.fundMappings.find((mapping) => mapping.fund_id === fundId);
                if (existing?.net_asset_account_id === accountId) throw new Error('This fund already uses the selected net-asset account.');
                const result = await state.client.rpc('accounting_set_fund_net_asset_mapping', {
                    p_church_id: state.churchId,
                    p_fund_id: fundId,
                    p_net_asset_account_id: accountId,
                    p_reason: reason
                });
                if (result.error) throw result.error;
                successMessage = 'Fund net-asset mapping saved and audited. Fiscal-year preparation will use this explicit mapping.';
            } else if (action === 'prepare-fiscal-year') {
                if (!can('accounting.fiscal_year.prepare') || !can('accounting.journals.create')) {
                    throw new Error('You do not have permission to prepare a fiscal-year close.');
                }
                const fiscalYearStart = String(values.get('fiscal_year_start') || '');
                const reason = String(values.get('reason') || '').trim();
                if (reason.length < 10 || reason.length > 500) throw new Error('The preparation reason must contain 10–500 characters.');
                if (!eligibleFiscalYearStarts().includes(fiscalYearStart)) {
                    throw new Error('This fiscal year is no longer eligible. Verify the date, twelve monthly periods and first-eleven-closed/final-open requirement.');
                }
                if (!window.confirm('Prepare fiscal-year closing entries for ' + fiscalYearStart + '? The database will re-check all journals, source events, reconciliations, FX valuations, fund mappings and posting periods. It may create a standard manual draft journal for independent review.')) return;
                const result = await state.client.rpc('accounting_prepare_fiscal_year_close', {
                    p_church_id: state.churchId,
                    p_fiscal_year_start: fiscalYearStart,
                    p_reason: reason
                });
                if (result.error) throw result.error;
                successMessage = 'Fiscal-year close prepared. Review the generated snapshot and post any closing journal through the normal independent journal approval workflow before a different Finance Administrator finalizes it.';
            } else if (action === 'timezone') {
                if (!can('accounting.settings.manage') || !state.settings?.functional_currency) {
                    throw new Error('You do not have permission to update accounting settings.');
                }
                const timezone = String(values.get('timezone_name') || '').trim();
                if (!timezone || timezone.length > 100) throw new Error('Enter an IANA time-zone name.');
                if (!window.confirm('Update the church time zone to ' + timezone + '? Date-sensitive accounting checks will use this time zone.')) return;
                const result = await state.client.rpc('update_church_accounting_settings', {
                    p_church_id: state.churchId,
                    p_functional_currency: state.settings.functional_currency,
                    p_timezone_name: timezone
                });
                if (result.error) throw result.error;
                successMessage = 'Church accounting time zone updated and audited.';
            } else {
                return;
            }

            form.reset();
            await refresh();
            document.getElementById('refresh-button')?.click();
            message(successMessage, 'success');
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

    async function handleFiscalYearFinalize(button) {
        if (!button || state.busy) return;
        if (!can('accounting.fiscal_year.close')) {
            throw new Error('You do not have permission to finalize a fiscal-year close.');
        }
        const runId = String(button.dataset.closeRunId || '');
        const run = state.closeRuns.find((item) => item.id === runId);
        if (!run || run.status !== 'prepared') throw new Error('This fiscal-year close is no longer in the prepared state.');
        if (run.prepared_by === state.user?.id) {
            throw new Error('The user who prepared a fiscal-year close cannot independently finalize it. A different authorized Finance Administrator must complete this step.');
        }
        if (run.journal_id && state.closeJournalStatuses[run.journal_id] !== 'posted') {
            throw new Error('The generated closing journal must be approved and posted through the normal journal workflow before finalization.');
        }

        const reason = String(window.prompt('Enter the reason for finalizing this fiscal-year close (10–500 characters):') || '').trim();
        if (reason.length < 10 || reason.length > 500) {
            if (reason) message('The finalization reason must contain 10–500 characters.', 'error');
            return;
        }
        if (!window.confirm('Finalize the prepared fiscal-year close? The server will repeat the year-end checks, verify the independently approved closing journal, close the final accounting period and write the audit record.')) return;

        setBusy(true);
        button.disabled = true;
        try {
            const result = await state.client.rpc('accounting_finalize_fiscal_year_close', {
                p_close_run_id: runId,
                p_reason: reason
            });
            if (result.error) throw result.error;
            await refresh();
            document.getElementById('refresh-button')?.click();
            message('Fiscal-year close finalized. The final accounting period and close run are now closed and audited.', 'success');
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
            else if (form.matches('[data-approval-threshold-form]')) { event.preventDefault(); await runForm(form, 'approval-threshold'); }
            else if (form.matches('[data-giving-mapping-form]')) { event.preventDefault(); await runForm(form, 'giving-mapping'); }
            else if (form.matches('[data-fund-mapping-form]')) { event.preventDefault(); await runForm(form, 'fund-mapping'); }
            else if (form.matches('[data-fiscal-year-prepare-form]')) { event.preventDefault(); await runForm(form, 'prepare-fiscal-year'); }
        });
        host.addEventListener('click', async (event) => {
            const closeButton = event.target.closest('button[data-fiscal-year-action="finalize"]');
            if (closeButton) {
                try { await handleFiscalYearFinalize(closeButton); }
                catch (error) { message(error.message || 'The fiscal-year close could not be finalized.', 'error'); setBusy(false); }
                return;
            }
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