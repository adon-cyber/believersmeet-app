(function () {
    'use strict';

    const $ = (id) => document.getElementById(id);
    const state = {
        overview: null,
        billingInterval: 'monthly',
        supportedBillingIntervals: ['monthly', 'annual'],
        busy: false,
        pendingInvoiceId: null,
        savingPreference: false,
        invoices: [],
        payments: []
    };
    const REQUEST_PREFIX = 'bm-subscription-checkout-request:v1:';
    const BILLING_TERMS = [
        { interval: 'monthly', months: 1, label: '1 month' },
        { interval: 'two_months', months: 2, label: '2 months' },
        { interval: 'quarterly', months: 3, label: '3 months' },
        { interval: 'six_months', months: 6, label: '6 months' },
        { interval: 'annual', months: 12, label: '12 months' }
    ];
    function billingTerm(interval) {
        return BILLING_TERMS.find(term => term.interval === interval) || BILLING_TERMS[0];
    }
    function syncBillingTermButtons() {
        document.querySelectorAll('[data-subscription-term]').forEach(button => {
            const available = state.supportedBillingIntervals.includes(button.dataset.subscriptionTerm);
            button.hidden = !available;
            button.classList.toggle('hidden', !available);
            button.disabled = !available;
            const selected = button.dataset.subscriptionTerm === state.billingInterval;
            button.setAttribute('aria-pressed', String(selected));
            button.classList.toggle('bg-blue-900', selected);
            button.classList.toggle('text-white', selected);
            button.classList.toggle('shadow-sm', selected);
            button.classList.toggle('bg-white', !selected);
            button.classList.toggle('text-slate-700', !selected);
        });
    }

    function escapeHtml(value) {
        return String(value ?? '').replace(/[&<>"']/g, char => ({
            '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
        })[char]);
    }
    function formatMoney(value, currency) {
        const code = String(currency || 'UGX').toUpperCase();
        const digits = code === 'UGX' || code === 'RWF' ? 0 : 2;
        return code + ' ' + new Intl.NumberFormat(undefined, {
            minimumFractionDigits: digits,
            maximumFractionDigits: digits
        }).format(Number(value || 0));
    }
    function formatDate(value, includeTime = false) {
        if (!value) return 'Not set';
        const date = new Date(value);
        if (!Number.isFinite(date.getTime())) return 'Not set';
        return date.toLocaleString(undefined, includeTime
            ? { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' }
            : { day: 'numeric', month: 'short', year: 'numeric' });
    }
    function statusClass(status) {
        const value = String(status || '').toLowerCase();
        if (['active', 'trial', 'paid', 'completed'].includes(value)) return 'bg-emerald-50 text-emerald-800';
        if (['issued', 'overdue', 'past_due', 'pending'].includes(value)) return 'bg-amber-50 text-amber-800';
        if (['failed', 'suspended', 'cancelled', 'refunded', 'review'].includes(value)) return 'bg-rose-50 text-rose-800';
        if (value === 'exempt') return 'bg-indigo-50 text-indigo-800';
        return 'bg-slate-100 text-slate-700';
    }
    function showMessage(message, type = 'info') {
        const box = $('subscription-page-message');
        if (!box) return;
        box.textContent = message;
        box.className = 'mb-6 rounded-2xl border px-4 py-3 text-sm ' +
            (type === 'error'
                ? 'border-rose-200 bg-rose-50 text-rose-800'
                : type === 'success'
                    ? 'border-emerald-200 bg-emerald-50 text-emerald-800'
                    : 'border-blue-200 bg-blue-50 text-blue-900');
        box.classList.remove('hidden');
    }
    function clearMessage() {
        $('subscription-page-message')?.classList.add('hidden');
    }
    function calculatePrice(interval = state.billingInterval) {
        const overview = state.overview;
        const pricing = overview?.pricing;
        if (!pricing || pricing.is_enabled !== true) return null;
        const members = Number(overview.member_count || 0);
        const included = Number(pricing.included_members || 100);
        const additional = Math.max(members - included, 0);
        const selectedTerm = billingTerm(interval);
        const months = selectedTerm.months;
        const baseMonthly = Number(pricing.monthly_base_fee || 0);
        const additionalMonthly = Number(pricing.monthly_additional_member_fee || 0);
        const subtotal = (baseMonthly + additional * additionalMonthly) * months;
        const discount = selectedTerm.interval === 'annual' ? 0.20 : 0;
        const currency = String(pricing.currency || 'UGX').toUpperCase();
        const total = currency === 'UGX'
            ? Math.round(subtotal * (1 - discount))
            : Math.round((subtotal * (1 - discount)) * 100) / 100;
        return {
            currency, interval: selectedTerm.interval, members, included, additional, months,
            base: baseMonthly * months,
            additionalAmount: additional * additionalMonthly * months,
            subtotal, discountPercentage: discount * 100,
            discountAmount: subtotal * discount,
            total
        };
    }
    function setBillingInterval(interval) {
        state.billingInterval = billingTerm(interval).interval;
        syncBillingTermButtons();
        renderPrice();
    }
    function hasOpenInvoice() {
        const invoices = Array.isArray(state.overview?.invoices) ? state.overview.invoices : [];
        return invoices.some(invoice => ['issued', 'overdue'].includes(String(invoice.status || '').toLowerCase()));
    }
    function renderPrice() {
        const overview = state.overview;
        if (!overview) return;

        const estimate = calculatePrice();
        const sub = overview.subscription || {};
        const openInvoice = hasOpenInvoice();
        const currentInterval = String(sub.billing_interval || 'monthly').toLowerCase();
        const preferenceSaved = state.billingInterval === currentInterval;
        const saveButton = $('subscription-save-billing-preference');

        if (saveButton) {
            saveButton.disabled = state.savingPreference ||
                preferenceSaved ||
                openInvoice ||
                overview.pricing?.is_enabled !== true ||
                ['exempt', 'cancelled', 'suspended'].includes(String(sub.status || '').toLowerCase());
            saveButton.innerHTML = state.savingPreference
                ? '<i class="fas fa-circle-notch fa-spin" aria-hidden="true"></i> Saving preference…'
                : preferenceSaved
                    ? '<i class="fas fa-check" aria-hidden="true"></i> Preference saved'
                    : '<i class="fas fa-floppy-disk" aria-hidden="true"></i> Save billing preference';
        }

        if (!estimate) {
            $('subscription-price-label').textContent = 'Pricing not enabled';
            $('subscription-price-total').textContent = 'Unavailable';
            $('subscription-price-period').textContent = '';
            $('subscription-price-breakdown').textContent =
                'Online subscription pricing is not enabled for this church billing currency. Contact BelieversMeet support.';
            $('subscription-annual-savings').classList.add('hidden');
        } else {
            const selectedTerm = billingTerm(state.billingInterval);
            $('subscription-price-label').textContent = selectedTerm.interval === 'annual'
                ? 'Estimated next annual invoice'
                : 'Estimated next ' + selectedTerm.label + ' invoice';
            $('subscription-price-total').textContent = formatMoney(estimate.total, estimate.currency);
            $('subscription-price-period').textContent = selectedTerm.interval === 'annual'
                ? '/ year'
                : selectedTerm.months === 1 ? '/ month' : '/ ' + selectedTerm.months + ' months';

            const base = formatMoney(estimate.base, estimate.currency);
            const extra = formatMoney(estimate.additionalAmount, estimate.currency);
            $('subscription-price-breakdown').textContent =
                base + ' base plan (up to ' + estimate.included + ' members) + ' +
                extra + ' for ' + estimate.additional + ' additional active members' +
                (estimate.months > 1 ? ', billed for ' + estimate.months + ' months.' : '.');

            if (estimate.discountPercentage > 0) {
                $('subscription-annual-savings').textContent =
                    'Annual saving: ' + formatMoney(estimate.discountAmount, estimate.currency) +
                    ' (20% discount included).';
                $('subscription-annual-savings').classList.remove('hidden');
            } else {
                $('subscription-annual-savings').classList.add('hidden');
            }
        }

        const nextInvoiceAt = sub.next_invoice_at || sub.trial_ends_at || null;
        const billingDue = nextInvoiceAt && new Date(nextInvoiceAt).getTime() <= Date.now();

        if (openInvoice) {
            $('subscription-prepay-title').textContent = 'An invoice is ready for payment';
            $('subscription-prepay-copy').textContent =
                'BelieversMeet has issued an invoice for this billing period. Pay it from Invoice History below. A second invoice cannot be created while this one remains outstanding.';
        } else if (billingDue) {
            $('subscription-prepay-title').textContent = 'Automatic invoice issuance is due';
            $('subscription-prepay-copy').textContent =
                'Your billing date has arrived. BelieversMeet issues the invoice automatically; refresh this page shortly if it has not appeared in Invoice History yet. This page cannot issue an invoice or start a charge without one.';
        } else {
            $('subscription-prepay-title').textContent = 'BelieversMeet issues invoices automatically';
            $('subscription-prepay-copy').textContent =
                'Your saved billing term applies to the next billing cycle. BelieversMeet issues an invoice for the selected 1, 2, 3, 6 or 12 months when the scheduled billing date arrives. You only pay an invoice after it appears in Invoice History.';
        }
    }
    async function saveBillingPreference() {
        if (state.savingPreference || !state.overview) return;
        if (hasOpenInvoice()) {
            showMessage('Pay or resolve the outstanding invoice before changing the next billing term.', 'error');
            return;
        }

        state.savingPreference = true;
        renderPrice();
        clearMessage();
        try {
            const { data, error } = await window.sbClient.rpc(
                'set_my_church_subscription_billing_interval',
                { p_billing_interval: state.billingInterval }
            );
            if (error) throw error;
            const result = Array.isArray(data) ? data[0] : data;
            if (result?.success !== true) {
                throw new Error(result?.message || 'The billing preference was not saved.');
            }
            showMessage(result.message || 'Billing term saved for the next automatically issued invoice.', 'success');
            await loadOverview();
        } catch (error) {
            showMessage(error?.message || 'Could not save the billing preference.', 'error');
        } finally {
            state.savingPreference = false;
            renderPrice();
        }
    }
    function renderOverview(overview) {
        state.overview = overview;
        const church = overview.church || {};
        const sub = overview.subscription || {};
        state.supportedBillingIntervals = Array.isArray(sub.supported_billing_terms)
            ? sub.supported_billing_terms.filter(term => BILLING_TERMS.some(option => option.interval === term))
            : ['monthly', 'annual'];
        if (!state.supportedBillingIntervals.includes('monthly')) state.supportedBillingIntervals.unshift('monthly');
        if (!state.supportedBillingIntervals.includes('annual')) state.supportedBillingIntervals.push('annual');
        const savedInterval = String(sub.billing_interval || 'monthly').toLowerCase();
        state.billingInterval = state.supportedBillingIntervals.includes(savedInterval) ? savedInterval : 'monthly';
        syncBillingTermButtons();
        const currency = String(sub.currency || church.billing_currency || 'UGX').toUpperCase();
        $('subscription-church-name').textContent = church.name || 'Your church';
        $('subscription-church-status').textContent = 'Church status: ' + String(church.status || 'unknown').replace(/_/g, ' ');
        $('subscription-status-badge').textContent = String(sub.status || 'unknown').replace(/_/g, ' ');
        $('subscription-status-badge').className = 'inline-flex rounded-full px-3 py-1 text-sm font-extrabold ' + statusClass(sub.status);
        $('subscription-period-hint').textContent = sub.billing_interval
            ? billingTerm(String(sub.billing_interval).toLowerCase()).label.toUpperCase() + ' BILLING · ' + currency
            : 'Billing term not set';
        $('subscription-current-end').textContent = formatDate(sub.current_period_end || sub.trial_ends_at);
        $('subscription-next-invoice').textContent = sub.next_invoice_at
            ? 'Next invoice date: ' + formatDate(sub.next_invoice_at)
            : (sub.status === 'trial' ? 'Trial ends: ' + formatDate(sub.trial_ends_at) : 'Next invoice date not scheduled');
        $('subscription-member-count').textContent = new Intl.NumberFormat().format(Number(overview.member_count || 0));
        $('subscription-member-hint').textContent = 'Included members: ' + Number(sub.included_members || 100);
        $('subscription-content').classList.remove('hidden');
        $('subscription-loading').classList.add('hidden');
        renderInvoices(overview.invoices || []);
        renderPayments(overview.payments || []);
        renderPrice();
    }
    function renderInvoices(invoices) {
        state.invoices = Array.isArray(invoices) ? invoices : [];
        const body = $('subscription-invoices-body');
        if (!state.invoices.length) {
            body.innerHTML = '<tr><td colspan="5" class="px-5 py-9 text-center text-sm text-slate-500">No invoice is due yet. BelieversMeet will issue the next subscription invoice automatically on the scheduled billing date.</td></tr>';
            $('subscription-invoice-count').textContent = '0 invoices';
            return;
        }
        const query = ($('subscription-invoice-search')?.value || '').trim().toLowerCase();
        const statusFilter = $('subscription-invoice-status')?.value || 'all';
        const visibleInvoices = state.invoices.filter(invoice => {
            const status = String(invoice.status || 'unknown').toLowerCase();
            const searchText = [invoice.invoice_number,invoice.billing_period_start,invoice.billing_period_end,invoice.billing_interval,invoice.total_amount,invoice.currency,invoice.member_count].join(' ').toLowerCase();
            return (!query || searchText.includes(query)) && (statusFilter === 'all' || status === statusFilter);
        });
        $('subscription-invoice-count').textContent = visibleInvoices.length + (visibleInvoices.length === 1 ? ' invoice' : ' invoices');
        body.innerHTML = visibleInvoices.map(invoice => {
            const status = String(invoice.status || 'unknown').toLowerCase();
            const payable = ['issued', 'overdue'].includes(status);
            const period = formatDate(invoice.billing_period_start) + ' – ' + formatDate(invoice.billing_period_end);
            return '<tr data-subscription-invoice-row data-search="' + escapeHtml([invoice.invoice_number,period,invoice.billing_interval,invoice.total_amount,invoice.currency].join(' ').toLowerCase()) + '" data-status="' + escapeHtml(status) + '" class="align-top hover:bg-slate-50">' +
                '<td class="px-5 py-4"><span class="block text-sm font-bold text-slate-900">' + escapeHtml(invoice.invoice_number) + '</span><span class="mt-1 block text-[10px] text-slate-500">' + escapeHtml(billingTerm(String(invoice.billing_interval || 'monthly').toLowerCase()).label.toUpperCase()) + ' · ' + Number(invoice.member_count || 0) + ' members</span></td>' +
                '<td class="px-5 py-4 text-xs text-slate-600">' + escapeHtml(period) + '</td>' +
                '<td class="px-5 py-4 text-right text-sm font-extrabold text-slate-900">' + escapeHtml(formatMoney(invoice.total_amount, invoice.currency)) + (Number(invoice.discount_percentage || 0) > 0 ? '<span class="mt-1 block text-[10px] font-semibold text-emerald-700">20% annual discount</span>' : '') + '</td>' +
                '<td class="px-5 py-4"><span class="inline-flex rounded-full px-2.5 py-1 text-[10px] font-extrabold ' + statusClass(status) + '">' + escapeHtml(status.replace(/_/g, ' ')) + '</span></td>' +
                '<td class="px-5 py-4 text-right">' + (payable ? '<button type="button" data-pay-invoice="' + escapeHtml(invoice.id) + '" class="rounded-lg bg-blue-800 px-3 py-2 text-xs font-bold text-white hover:bg-blue-900">Pay invoice</button>' : '<span class="text-[10px] font-semibold text-slate-400">' + (status === 'paid' ? 'Settled' : '—') + '</span>') + '</td></tr>';
        }).join('') || '<tr><td colspan="5" class="px-5 py-8 text-center text-sm text-slate-500">No invoices match these filters.</td></tr>';
        body.querySelectorAll('[data-pay-invoice]').forEach(button => {
            button.addEventListener('click', () => {
                const invoice = state.invoices.find(row => row.id === button.dataset.payInvoice);
                if (invoice) startCheckout(invoice.billing_interval || 'monthly', invoice.id);
            });
        });
    }

    function renderPayments(payments) {
        state.payments = Array.isArray(payments) ? payments : [];
        const body = $('subscription-payments-body');
        if (!state.payments.length) {
            body.innerHTML = '<tr><td colspan="4" class="px-5 py-9 text-center text-sm text-slate-500">No subscription payments have been recorded yet.</td></tr>';
            $('subscription-payment-count').textContent = '0 payments';
            return;
        }
        const query = ($('subscription-payment-search')?.value || '').trim().toLowerCase();
        const statusFilter = $('subscription-payment-status')?.value || 'all';
        const visiblePayments = state.payments.filter(payment => {
            const status = String(payment.status || '').toLowerCase();
            const searchText = [payment.created_at,payment.invoice_number,payment.amount,payment.currency,payment.provider_status].join(' ').toLowerCase();
            return (!query || searchText.includes(query)) && (statusFilter === 'all' || status === statusFilter);
        });
        $('subscription-payment-count').textContent = visiblePayments.length + (visiblePayments.length === 1 ? ' payment' : ' payments');
        body.innerHTML = visiblePayments.map(payment =>
            '<tr data-subscription-payment-row data-search="' + escapeHtml([payment.created_at,payment.invoice_number,payment.amount,payment.currency,payment.provider_status].join(' ').toLowerCase()) + '" data-status="' + escapeHtml(String(payment.status || '').toLowerCase()) + '" class="hover:bg-slate-50">' +
            '<td class="px-5 py-4 text-xs text-slate-600">' + escapeHtml(formatDate(payment.created_at, true)) + '</td>' +
            '<td class="px-5 py-4 text-xs font-semibold text-slate-700">' + escapeHtml(payment.invoice_number || '—') + '</td>' +
            '<td class="px-5 py-4 text-right text-sm font-extrabold text-slate-900">' + escapeHtml(formatMoney(payment.amount, payment.currency)) + '</td>' +
            '<td class="px-5 py-4"><span class="inline-flex rounded-full px-2.5 py-1 text-[10px] font-extrabold ' + statusClass(payment.status) + '">' + escapeHtml(String(payment.status || '').replace(/_/g, ' ')) + '</span>' +
                (payment.provider_status ? '<span class="mt-1 block text-[10px] text-slate-500">Pesapal: ' + escapeHtml(payment.provider_status) + '</span>' : '') +
            '</td></tr>'
        ).join('') || '<tr><td colspan="4" class="px-5 py-8 text-center text-sm text-slate-500">No payments match these filters.</td></tr>';
    }
    function uuid() {
        if (window.crypto?.randomUUID) return window.crypto.randomUUID();
        return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, char => {
            const random = Math.random() * 16 | 0;
            return (char === 'x' ? random : (random & 3 | 8)).toString(16);
        });
    }
    function requestStorageKey(interval, invoiceId) {
        return REQUEST_PREFIX + (invoiceId || 'new') + ':' + interval;
    }
    function getRequestId(key) {
        try {
            const existing = sessionStorage.getItem(key);
            if (existing && /^[0-9a-f-]{36}$/i.test(existing)) return existing;
            const next = uuid();
            sessionStorage.setItem(key, next);
            return next;
        } catch {
            return uuid();
        }
    }
    async function startCheckout(interval, invoiceId = null) {
        if (state.busy) return;
        if (!invoiceId) {
            showMessage('BelieversMeet only accepts payment for an invoice that has already been issued. Invoices are generated automatically when billing is due.', 'error');
            return;
        }
        clearMessage();
        state.busy = true;
        state.pendingInvoiceId = invoiceId;
        renderPrice();
        const storageKey = requestStorageKey(interval, invoiceId);
        try {
            const { data: sessionData, error: sessionError } = await window.sbClient.auth.getSession();
            const accessToken = sessionData?.session?.access_token;
            if (sessionError || !accessToken) throw new Error('Your sign-in session has expired. Sign in again.');
            const response = await fetch('/api/subscription-checkout', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + accessToken },
                body: JSON.stringify({
                    request_id: getRequestId(storageKey),
                    billing_interval: interval,
                    invoice_id: invoiceId
                })
            });
            const data = await response.json();
            if (!response.ok || data?.success !== true) {
                if (data?.attempt_failed === true) {
                    try { sessionStorage.removeItem(storageKey); } catch {}
                }
                if (data?.pending === true || data?.checkout_submission_started === true) {
                    showMessage(data.error || 'The Pesapal request may already be in progress. Do not pay again; check Payment History shortly.', 'info');
                    return;
                }
                throw new Error(data?.error || 'Subscription checkout could not be started.');
            }
            if (data.already_paid === true) {
                try { sessionStorage.removeItem(storageKey); } catch {}
                showMessage(data.message || 'This invoice is already paid.', 'success');
                await loadOverview();
                return;
            }
            if (typeof data.redirect_url !== 'string' || !data.redirect_url) {
                throw new Error('Pesapal did not return a payment URL. Check the invoice history before trying again.');
            }
            const paymentUrl = new URL(data.redirect_url);
            if (paymentUrl.protocol !== 'https:' ||
                !['cybqa.pesapal.com', 'pay.pesapal.com'].includes(paymentUrl.hostname) ||
                paymentUrl.pathname.replace(/\/+$/, '') !== '/pesapaliframe/PesapalIframe3/Index') {
                throw new Error('The returned payment URL did not pass BelieversMeet security validation.');
            }
            const checkout = new URL('payment-checkout.html', window.location.href);
            checkout.searchParams.set('url', paymentUrl.toString());
            checkout.searchParams.set('flow', 'subscription');
            checkout.searchParams.set('attempt_id', data.attempt_id);
            window.location.assign(checkout.toString());
        } catch (error) {
            showMessage(error?.message || 'Subscription checkout could not be started.', 'error');
        } finally {
            state.busy = false;
            state.pendingInvoiceId = null;
            renderPrice();
        }
    }
    async function loadOverview() {
        clearMessage();
        try {
            const { data, error } = await window.sbClient.rpc('get_my_church_subscription_overview');
            if (error) throw error;
            if (!data || typeof data !== 'object') throw new Error('The subscription service returned an incomplete response.');
            renderOverview(data);
        } catch (error) {
            $('subscription-loading').classList.add('hidden');
            showMessage(error?.message || 'Could not load your church subscription. Only an approved Church Admin can access this page.', 'error');
        }
    }
    async function loadOverviewWithSession() {
        if (!window.sbClient) {
            showMessage('BelieversMeet sign-in could not be initialized.', 'error');
            $('subscription-loading').classList.add('hidden');
            return;
        }
        const { data, error } = await window.sbClient.auth.getSession();
        if (error || !data?.session) {
            window.location.replace('login.html?redirect=subscriptions.html');
            return;
        }
        if (new URLSearchParams(window.location.search).get('payment') === 'completed') {
            showMessage('Your Pesapal payment was confirmed. Your subscription information has been refreshed below.', 'success');
            try {
                Object.keys(sessionStorage).filter(key => key.startsWith(REQUEST_PREFIX)).forEach(key => sessionStorage.removeItem(key));
            } catch {}
        }
        await loadOverview();
    }

    document.querySelectorAll('[data-subscription-term]').forEach(button => {
        button.addEventListener('click', () => setBillingInterval(button.dataset.subscriptionTerm));
    });
    $('subscription-save-billing-preference').addEventListener('click', saveBillingPreference);
    $('subscription-refresh').addEventListener('click', loadOverview);
    $('subscription-invoice-search').addEventListener('input', () => renderInvoices(state.invoices));
    $('subscription-invoice-status').addEventListener('change', () => renderInvoices(state.invoices));
    $('subscription-payment-search').addEventListener('input', () => renderPayments(state.payments));
    $('subscription-payment-status').addEventListener('change', () => renderPayments(state.payments));

    loadOverviewWithSession();
})();
