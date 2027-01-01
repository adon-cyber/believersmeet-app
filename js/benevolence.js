/* Benevolence & Community Outreach — confidential branch-scoped cases and anonymous Finance handoffs. */
(function () {
    'use strict';

    const state = {
        client: null,
        profile: null,
        churchId: null,
        programmes: [],
        isManager: false,
        caseworkers: [],
        financialOptions: [],
        cases: [],
        ownCases: [],
        financeHandoffs: []
    };

    const $ = id => document.getElementById(id);
    const el = (tag, className, text) => {
        const node = document.createElement(tag);
        if (className) node.className = className;
        if (text !== undefined && text !== null) node.textContent = String(text);
        return node;
    };

    function feedback(message, kind = 'info') {
        const host = $('benevolence-feedback');
        host.textContent = String(message || '');
        host.className = 'rounded-xl border px-4 py-3 text-sm';
        host.classList.add(...(kind === 'error'
            ? ['border-rose-200', 'bg-rose-50', 'text-rose-800']
            : kind === 'success'
                ? ['border-emerald-200', 'bg-emerald-50', 'text-emerald-800']
                : ['border-blue-200', 'bg-blue-50', 'text-blue-800']));
        host.classList.remove('hidden');
    }

    function button(label, className, handler) {
        const node = el('button', className, label);
        node.type = 'button';
        node.addEventListener('click', handler);
        return node;
    }

    function field(label, control, id) {
        const wrapper = el('div', 'space-y-1');
        const text = el('label', 'block text-xs font-semibold text-slate-600', label);
        if (id) text.htmlFor = id;
        wrapper.append(text, control);
        return wrapper;
    }

    function input(type, placeholder = '', value = '') {
        const node = document.createElement('input');
        node.type = type;
        node.placeholder = placeholder;
        node.value = value;
        node.className = 'w-full rounded-xl border border-slate-300 bg-white px-3 py-2.5 text-sm focus:border-emerald-600 focus:outline-none focus:ring-2 focus:ring-emerald-100';
        return node;
    }

    function select(options, placeholder = 'Choose…') {
        const node = document.createElement('select');
        node.className = 'w-full rounded-xl border border-slate-300 bg-white px-3 py-2.5 text-sm focus:border-emerald-600 focus:outline-none focus:ring-2 focus:ring-emerald-100';
        const first = document.createElement('option');
        first.value = '';
        first.textContent = placeholder;
        node.appendChild(first);
        options.forEach(option => {
            const item = document.createElement('option');
            item.value = String(option.value);
            item.textContent = String(option.label);
            node.appendChild(item);
        });
        return node;
    }

    function statusLabel(status) {
        return ({
            submitted: 'Submitted',
            assigned: 'Assigned / more information',
            assessed: 'Assessed',
            approved: 'Approved',
            declined: 'Declined',
            fulfilled: 'Fulfilled',
            closed: 'Closed'
        })[status] || String(status || 'Unknown');
    }

    function formatDate(value) {
        if (!value) return '—';
        const date = new Date(value);
        return Number.isFinite(date.getTime())
            ? new Intl.DateTimeFormat(undefined, { dateStyle: 'medium' }).format(date)
            : '—';
    }

    function errorCode(error) {
        return String(error?.code || '');
    }

    async function waitForClient() {
        for (let attempt = 0; attempt < 40; attempt += 1) {
            const client = window.sbClient || window.supabaseClient;
            if (client?.auth && typeof client.rpc === 'function') return client;
            await new Promise(resolve => setTimeout(resolve, 100));
        }
        throw new Error('BelieversMeet could not connect to the database. Refresh and try again.');
    }

    async function rpc(name, args = {}) {
        const { data, error } = await state.client.rpc(name, args);
        if (error) throw error;
        return data;
    }

    function setProgrammeOptions() {
        const options = state.programmes.map(p => ({ value: p.programme_id, label: p.title }));
        ['benevolence-member-programme', 'benevolence-referral-programme'].forEach(id => {
            const host = $(id);
            const selected = host.value;
            host.replaceChildren();
            const placeholder = document.createElement('option');
            placeholder.value = '';
            placeholder.textContent = 'Choose a programme…';
            host.appendChild(placeholder);
            options.forEach(option => {
                const item = document.createElement('option');
                item.value = option.value;
                item.textContent = option.label;
                host.appendChild(item);
            });
            if (options.some(option => option.value === selected)) host.value = selected;
        });
        $('benevolence-member-form').querySelector('button[type="submit"]').disabled = options.length === 0;
    }

    async function loadProgrammes() {
        state.programmes = await rpc('benevolence_list_programmes', { p_church_id: state.churchId }) || [];
        setProgrammeOptions();
        if (!state.programmes.length) {
            feedback('There is no active Benevolence programme for this branch yet. A Branch Admin or Pastor can create one.', 'info');
        }
    }

    async function loadOwnCases() {
        state.ownCases = await rpc('benevolence_list_my_cases', { p_church_id: state.churchId }) || [];
        renderOwnCases();
    }

    function renderOwnCases() {
        const host = $('benevolence-my-cases');
        host.replaceChildren();
        if (!state.ownCases.length) {
            host.appendChild(el('p', 'rounded-xl border border-dashed border-slate-300 bg-slate-50 p-5 text-sm text-slate-500',
                'You have not submitted a support request in this branch.'));
            return;
        }
        state.ownCases.forEach(item => {
            const card = el('article', 'rounded-xl border border-slate-200 p-4');
            const head = el('div', 'flex flex-wrap items-start justify-between gap-2');
            head.append(
                el('p', 'font-extrabold text-slate-900', item.case_reference),
                el('span', 'rounded-full bg-emerald-50 px-2.5 py-1 text-xs font-bold text-emerald-800', statusLabel(item.status))
            );
            card.append(
                head,
                el('p', 'mt-2 text-sm text-slate-700', item.request_category.replaceAll('_', ' ')),
                el('p', 'mt-1 text-xs text-slate-500', 'Submitted ' + formatDate(item.created_at))
            );
            if (item.decision_reason) {
                card.appendChild(el('p', 'mt-3 rounded-lg bg-slate-50 p-3 text-xs leading-5 text-slate-700', item.decision_reason));
            }
            host.appendChild(card);
        });
    }

    async function loadCaseworkers() {
        try {
            state.caseworkers = await rpc('benevolence_list_caseworkers', { p_church_id: state.churchId }) || [];
            state.isManager = true;
            $('benevolence-manager-area').classList.remove('hidden');
        } catch (error) {
            state.caseworkers = [];
            state.isManager = false;
            $('benevolence-manager-area').classList.add('hidden');
            if (!['42501', 'PGRST301'].includes(errorCode(error))) {
                console.warn('Benevolence manager tools unavailable:', error?.message || error);
            }
        }
    }

    async function loadFinancialOptions() {
        state.financialOptions = [];
        if (!state.isManager) return;
        try {
            const rows = await rpc('benevolence_list_financial_options', { p_church_id: state.churchId }) || [];
            const funds = new Map();
            const departments = new Map();
            rows.forEach(row => {
                if (row.fund_id) funds.set(row.fund_id, { value: row.fund_id, label: row.fund_name });
                if (row.department_id) departments.set(row.department_id, { value: row.department_id, label: row.department_name });
                if (row.functional_currency) state.functionalCurrency = row.functional_currency;
            });
            state.financialOptions = {
                funds: [...funds.values()],
                departments: [...departments.values()],
                currency: state.functionalCurrency || null
            };
        } catch (error) {
            state.financialOptions = [];
            console.info('Financial award preparation is not enabled for this user; non-financial support remains available.', error?.message || error);
        }
    }

    async function loadStaffCases() {
        try {
            state.cases = await rpc('benevolence_list_staff_cases', { p_church_id: state.churchId }) || [];
            $('benevolence-casework-area').classList.remove('hidden');
            await renderStaffCases();
        } catch (error) {
            state.cases = [];
            $('benevolence-casework-area').classList.add('hidden');
            if (!['42501', 'PGRST301'].includes(errorCode(error))) {
                console.warn('Assigned casework queue unavailable:', error?.message || error);
            }
        }
    }

    async function loadFinanceQueue() {
        try {
            state.financeHandoffs = await rpc('benevolence_list_finance_handoffs', { p_church_id: state.churchId }) || [];
            $('benevolence-finance-area').classList.remove('hidden');
            renderFinanceQueue();
        } catch (error) {
            state.financeHandoffs = [];
            $('benevolence-finance-area').classList.add('hidden');
            if (!['42501', 'PGRST301'].includes(errorCode(error))) {
                console.warn('Finance handoff queue unavailable:', error?.message || error);
            }
        }
    }

    function renderFinanceQueue() {
        const host = $('benevolence-finance-queue');
        host.replaceChildren();
        if (!state.financeHandoffs.length) {
            host.appendChild(el('p', 'rounded-xl border border-dashed border-slate-300 bg-slate-50 p-5 text-sm text-slate-500',
                'There are no financial assistance handoffs awaiting an Accounting journal.'));
            return;
        }
        state.financeHandoffs.forEach(item => {
            const card = el('article', 'grid gap-3 rounded-xl border border-slate-200 p-4 md:grid-cols-[minmax(0,1fr)_minmax(220px,320px)] md:items-end');
            const copy = el('div', 'min-w-0');
            copy.append(
                el('p', 'font-extrabold text-slate-950', item.case_reference),
                el('p', 'mt-1 text-sm font-bold text-slate-800', Number(item.amount).toLocaleString() + ' ' + item.currency),
                el('p', 'mt-1 text-xs text-slate-500', [item.fund_name, item.department_name].filter(Boolean).join(' · ') + ' · ' + formatDate(item.created_at)),
                el('p', 'mt-2 text-xs leading-5 text-slate-500', 'Use this anonymous case reference in the Accounting journal description. No beneficiary identity or case notes are available in this queue.')
            );
            const form = document.createElement('form');
            form.className = 'flex flex-col gap-2';
            const journal = input('text', 'Posted Accounting journal UUID');
            journal.required = true;
            const submit = el('button', 'rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-bold text-white hover:bg-blue-800', 'Link posted journal');
            submit.type = 'submit';
            form.append(field('Posted journal ID', journal), submit);
            form.addEventListener('submit', async event => {
                event.preventDefault();
                submit.disabled = true;
                try {
                    await rpc('benevolence_link_posted_journal', {
                        p_handoff_id: item.handoff_id,
                        p_journal_id: journal.value.trim()
                    });
                    feedback('Posted Accounting journal linked to the anonymous assistance reference.', 'success');
                    await loadFinanceQueue();
                } catch (error) {
                    feedback(error?.message || 'The journal could not be linked.', 'error');
                } finally {
                    submit.disabled = false;
                }
            });
            card.append(copy, form);
            host.appendChild(card);
        });
    }

    async function renderStaffCases() {
        const host = $('benevolence-case-list');
        host.replaceChildren();
        if (!state.cases.length) {
            host.appendChild(el('p', 'rounded-xl border border-dashed border-slate-300 bg-white p-6 text-sm text-slate-500 xl:col-span-2',
                'No cases are currently assigned to you or available in your branch-management scope.'));
            return;
        }
        for (const item of state.cases) {
            host.appendChild(await renderCaseCard(item));
        }
    }

    async function renderCaseCard(item) {
        const card = el('article', 'space-y-4 rounded-2xl border border-slate-200 bg-white p-5 shadow-sm');
        const header = el('div', 'flex flex-wrap items-start justify-between gap-3');
        const title = el('div', 'min-w-0');
        title.append(
            el('p', 'font-extrabold text-slate-950', item.case_reference),
            el('p', 'mt-1 text-xs font-semibold uppercase tracking-wide text-slate-500',
                item.request_category.replaceAll('_', ' ') + ' · ' + item.urgency + ' urgency')
        );
        header.append(
            title,
            el('span', 'rounded-full bg-blue-50 px-3 py-1 text-xs font-bold text-blue-800', statusLabel(item.status))
        );
        card.append(header);

        const beneficiary = item.beneficiary_name || 'Registered member';
        const details = el('div', 'grid gap-2 rounded-xl bg-slate-50 p-4 sm:grid-cols-2');
        details.append(
            el('div', '', 'Beneficiary: ' + beneficiary),
            el('div', '', 'Household size: ' + item.household_size),
            el('div', '', 'Contact: ' + (item.beneficiary_contact || 'Member account')),
            el('div', '', 'Source: ' + (item.source === 'member' ? 'Member request' : 'Staff referral'))
        );
        details.querySelectorAll('div').forEach(node => node.classList.add('break-words', 'text-xs', 'text-slate-700'));
        card.append(details);
        card.appendChild(el('p', 'whitespace-pre-line text-sm leading-6 text-slate-700', item.case_summary));
        card.appendChild(el('p', 'text-xs text-slate-500', 'Received ' + formatDate(item.created_at)));

        if (state.isManager) {
            const assignment = el('div', 'flex flex-wrap items-end gap-2 rounded-xl border border-slate-200 p-3');
            const workerSelect = select(state.caseworkers.map(worker => ({
                value: worker.profile_id, label: worker.display_name
            })), 'Assign an active branch caseworker…');
            workerSelect.classList.add('min-w-[220px]', 'flex-1');
            assignment.appendChild(field('Caseworker assignment', workerSelect));
            assignment.appendChild(button('Assign', 'rounded-xl border border-emerald-200 bg-emerald-50 px-4 py-2.5 text-xs font-bold text-emerald-800 hover:bg-emerald-100', async () => {
                if (!workerSelect.value) return feedback('Choose a caseworker first.', 'error');
                try {
                    await rpc('benevolence_assign_caseworker', {
                        p_case_id: item.case_id,
                        p_worker_profile_id: workerSelect.value
                    });
                    feedback('Caseworker assigned.', 'success');
                    await refreshAll();
                } catch (error) {
                    feedback(error?.message || 'Caseworker could not be assigned.', 'error');
                }
            }));
            card.appendChild(assignment);
        }

        if (['submitted', 'assigned', 'assessed'].includes(item.status)) {
            const assessmentForm = document.createElement('form');
            assessmentForm.className = 'space-y-3 rounded-xl border border-emerald-100 bg-emerald-50/40 p-4';
            assessmentForm.appendChild(el('h3', 'text-sm font-extrabold text-slate-900', 'Assessment'));
            const recommendation = select([
                { value: 'eligible', label: 'Eligible — prepare support' },
                { value: 'needs_more_information', label: 'Need more information' },
                { value: 'not_eligible', label: 'Not eligible' }
            ], 'Assessment recommendation…');
            recommendation.required = true;
            const basis = select([
                { value: 'income_pressure', label: 'Income pressure' },
                { value: 'temporary_crisis', label: 'Temporary crisis' },
                { value: 'displacement', label: 'Displacement' },
                { value: 'family_support', label: 'Family support' },
                { value: 'community_outreach', label: 'Community outreach' },
                { value: 'other', label: 'Other' }
            ], 'Eligibility basis…');
            basis.required = true;
            const notes = document.createElement('textarea');
            notes.rows = 2;
            notes.maxLength = 2000;
            notes.placeholder = 'Brief assessment notes (avoid clinical or safeguarding details)…';
            notes.className = 'w-full rounded-xl border border-slate-300 bg-white px-3 py-2.5 text-sm';
            const submit = el('button', 'rounded-xl bg-emerald-700 px-4 py-2.5 text-xs font-bold text-white hover:bg-emerald-800', 'Save assessment');
            submit.type = 'submit';
            assessmentForm.append(field('Recommendation', recommendation), field('Eligibility basis', basis), field('Restricted assessment notes', notes), submit);
            assessmentForm.addEventListener('submit', async event => {
                event.preventDefault();
                submit.disabled = true;
                try {
                    await rpc('benevolence_assess_case', {
                        p_case_id: item.case_id,
                        p_recommendation: recommendation.value,
                        p_eligibility_basis: basis.value,
                        p_assessment_notes: notes.value.trim()
                    });
                    feedback('Case assessment saved.', 'success');
                    await refreshAll();
                } catch (error) {
                    feedback(error?.message || 'Assessment could not be saved.', 'error');
                } finally {
                    submit.disabled = false;
                }
            });
            card.appendChild(assessmentForm);
        }

        if (item.status === 'assessed') {
            const awardForm = document.createElement('form');
            awardForm.className = 'space-y-3 rounded-xl border border-slate-200 bg-slate-50 p-4';
            awardForm.appendChild(el('h3', 'text-sm font-extrabold text-slate-900', 'Prepare an assistance award'));
            const type = select([
                { value: 'food', label: 'Food' },
                { value: 'essential_supplies', label: 'Essential supplies' },
                { value: 'transport', label: 'Transport' },
                { value: 'education_materials', label: 'Education materials' },
                { value: 'other', label: 'Other practical support' },
                ...(state.financialOptions?.funds?.length ? [{ value: 'financial', label: 'Financial assistance' }] : [])
            ], 'Support type…');
            type.required = true;
            const description = input('text', 'Describe the proposed support');
            description.maxLength = 500;
            description.required = true;
            const amount = input('number', 'Amount', '');
            amount.min = '0.01';
            amount.step = 'any';
            const quantity = input('number', 'Quantity', '1');
            quantity.min = '0.0001';
            quantity.step = 'any';
            const unit = input('text', 'Unit (e.g. food parcel, item, trip)');
            unit.maxLength = 40;
            const fund = select(state.financialOptions?.funds || [], 'Choose an accounting fund…');
            const department = select(state.financialOptions?.departments || [], 'Optional department…');
            const financialFields = el('div', 'hidden grid gap-3 sm:grid-cols-2');
            financialFields.append(
                field('Amount (' + (state.financialOptions?.currency || 'functional currency') + ')', amount),
                field('Accounting fund', fund),
                field('Department (optional)', department)
            );
            const physicalFields = el('div', 'grid gap-3 sm:grid-cols-2');
            physicalFields.append(field('Quantity', quantity), field('Unit', unit));
            type.addEventListener('change', () => {
                const isFinancial = type.value === 'financial';
                financialFields.classList.toggle('hidden', !isFinancial);
                physicalFields.classList.toggle('hidden', isFinancial);
            });
            const submit = el('button', 'rounded-xl bg-slate-900 px-4 py-2.5 text-xs font-bold text-white hover:bg-slate-800', 'Prepare draft award');
            submit.type = 'submit';
            awardForm.append(field('Support type', type), field('Description', description), financialFields, physicalFields, submit);
            awardForm.addEventListener('submit', async event => {
                event.preventDefault();
                submit.disabled = true;
                try {
                    const isFinancial = type.value === 'financial';
                    await rpc('benevolence_create_award', {
                        p_case_id: item.case_id,
                        p_support_type: type.value,
                        p_item_description: description.value.trim(),
                        p_amount: isFinancial ? Number(amount.value) : null,
                        p_currency: isFinancial ? state.financialOptions.currency : null,
                        p_quantity: isFinancial ? null : Number(quantity.value),
                        p_unit: isFinancial ? null : unit.value.trim(),
                        p_fund_id: isFinancial ? fund.value : null,
                        p_department_id: isFinancial && department.value ? department.value : null
                    });
                    feedback('Draft assistance award prepared. A separate authorized reviewer must approve it.', 'success');
                    await refreshAll();
                } catch (error) {
                    feedback(error?.message || 'Award could not be prepared.', 'error');
                } finally {
                    submit.disabled = false;
                }
            });
            card.appendChild(awardForm);
        }

        if (state.isManager && item.status === 'assessed') {
            const decisionForm = document.createElement('form');
            decisionForm.className = 'space-y-2 rounded-xl border border-amber-200 bg-amber-50/50 p-4';
            decisionForm.appendChild(el('p', 'text-sm font-extrabold text-amber-950', 'Independent approval / decline'));
            const reason = input('text', 'Reason for the decision (10–500 characters)');
            reason.minLength = 10;
            reason.maxLength = 500;
            reason.required = true;
            const actions = el('div', 'flex flex-wrap gap-2');
            const approve = el('button', 'rounded-xl bg-emerald-700 px-4 py-2.5 text-xs font-bold text-white hover:bg-emerald-800', 'Approve support awards');
            approve.type = 'button';
            const decline = el('button', 'rounded-xl border border-rose-200 bg-white px-4 py-2.5 text-xs font-bold text-rose-700 hover:bg-rose-50', 'Decline case');
            decline.type = 'button';
            actions.append(approve, decline);
            decisionForm.append(field('Decision reason', reason), actions);
            async function decide(decision) {
                if (reason.value.trim().length < 10) return feedback('Enter a decision reason of at least 10 characters.', 'error');
                approve.disabled = true;
                decline.disabled = true;
                try {
                    await rpc('benevolence_decide_case', {
                        p_case_id: item.case_id,
                        p_decision: decision,
                        p_reason: reason.value.trim()
                    });
                    feedback('Case ' + decision + 'd successfully.', 'success');
                    await refreshAll();
                } catch (error) {
                    feedback(error?.message || 'The case decision could not be saved.', 'error');
                } finally {
                    approve.disabled = false;
                    decline.disabled = false;
                }
            }
            approve.addEventListener('click', () => decide('approve'));
            decline.addEventListener('click', () => decide('decline'));
            card.appendChild(decisionForm);
        }

        const awards = await rpc('benevolence_list_case_awards', { p_case_id: item.case_id }).catch(() => []);
        if (awards.length) {
            const awardSection = el('div', 'space-y-3 border-t border-slate-100 pt-4');
            awardSection.appendChild(el('h3', 'text-sm font-extrabold text-slate-900', 'Support awards and delivery'));
            awards.forEach(award => {
                const row = el('div', 'space-y-3 rounded-xl border border-slate-200 p-3');
                const displayAmount = award.amount !== null
                    ? Number(award.amount).toLocaleString() + ' ' + award.currency
                    : Number(award.quantity).toLocaleString() + ' ' + award.unit;
                row.append(
                    el('div', 'flex flex-wrap items-start justify-between gap-2'),
                    el('p', 'text-sm font-bold text-slate-900', award.item_description + ' · ' + displayAmount),
                    el('p', 'text-xs text-slate-500', award.support_type.replaceAll('_', ' ') + ' · ' + award.status +
                        (award.finance_status ? ' · Finance: ' + award.finance_status.replaceAll('_', ' ') : ''))
                );
                if (award.status === 'approved' &&
                    (award.support_type !== 'financial' || award.finance_status === 'ledger_recorded')) {
                    const deliveryForm = document.createElement('form');
                    deliveryForm.className = 'grid gap-2 rounded-lg bg-slate-50 p-3 sm:grid-cols-2';
                    const financial = award.support_type === 'financial';
                    const delivered = input('number', financial ? 'Amount delivered' : 'Quantity delivered');
                    delivered.min = '0.0001';
                    delivered.step = 'any';
                    const methodOptions = financial
                        ? [{ value: 'cash', label: 'Cash' }, { value: 'bank_transfer', label: 'Bank transfer' }, { value: 'mobile_money', label: 'Mobile money' }]
                        : [{ value: 'goods', label: 'Goods delivered' }, { value: 'voucher', label: 'Voucher' }, { value: 'service', label: 'Service' }];
                    const method = select(methodOptions, 'Delivery method…');
                    const confirmation = select([
                        { value: 'confirmed', label: 'Recipient confirmed' },
                        { value: 'witnessed', label: 'Witnessed delivery' }
                    ], 'Receipt confirmation…');
                    const witness = input('text', 'Witness profile UUID (required if witnessed)');
                    const notes = input('text', 'Delivery note (optional)');
                    notes.maxLength = 1000;
                    const submit = el('button', 'rounded-xl bg-emerald-700 px-3 py-2.5 text-xs font-bold text-white hover:bg-emerald-800 sm:col-span-2', 'Record delivery');
                    submit.type = 'submit';
                    deliveryForm.append(field(financial ? 'Amount (' + award.currency + ')' : 'Quantity (' + award.unit + ')', delivered),
                        field('Method', method), field('Recipient confirmation', confirmation),
                        field('Witness profile ID', witness), field('Delivery note', notes), submit);
                    deliveryForm.addEventListener('submit', async event => {
                        event.preventDefault();
                        submit.disabled = true;
                        try {
                            await rpc('benevolence_record_distribution', {
                                p_award_id: award.award_id,
                                p_delivered_quantity: financial ? null : Number(delivered.value),
                                p_delivered_amount: financial ? Number(delivered.value) : null,
                                p_currency: financial ? award.currency : null,
                                p_delivery_method: method.value,
                                p_recipient_confirmation: confirmation.value,
                                p_witness_profile_id: witness.value.trim() || null,
                                p_delivery_notes: notes.value.trim()
                            });
                            feedback('Delivery record saved.', 'success');
                            await refreshAll();
                        } catch (error) {
                            feedback(error?.message || 'Delivery could not be recorded.', 'error');
                        } finally {
                            submit.disabled = false;
                        }
                    });
                    row.appendChild(deliveryForm);
                } else if (award.status === 'approved' && award.support_type === 'financial') {
                    row.appendChild(el('p', 'rounded-lg bg-blue-50 p-3 text-xs leading-5 text-blue-900',
                        'Waiting for Finance to record and link the posted Accounting journal before delivery can be confirmed.'));
                }
                awardSection.appendChild(row);
            });
            card.appendChild(awardSection);
        }

        return card;
    }

    async function refreshAll() {
        await Promise.all([loadProgrammes(), loadOwnCases()]);
        await loadCaseworkers();
        await loadFinancialOptions();
        await loadStaffCases();
        await loadFinanceQueue();
    }

    async function createProgramme(event) {
        event.preventDefault();
        const buttonNode = $('benevolence-programme-form').querySelector('button[type="submit"]');
        buttonNode.disabled = true;
        try {
            await rpc('benevolence_create_programme', {
                p_church_id: state.churchId,
                p_title: $('benevolence-programme-title').value.trim(),
                p_description: $('benevolence-programme-description').value.trim()
            });
            $('benevolence-programme-form').reset();
            feedback('Outreach programme created.', 'success');
            await refreshAll();
        } catch (error) {
            feedback(error?.message || 'Programme could not be created.', 'error');
        } finally {
            buttonNode.disabled = false;
        }
    }

    async function submitMemberRequest(event) {
        event.preventDefault();
        const submit = $('benevolence-member-form').querySelector('button[type="submit"]');
        submit.disabled = true;
        try {
            const result = await rpc('benevolence_submit_request', {
                p_church_id: state.churchId,
                p_programme_id: $('benevolence-member-programme').value,
                p_request_category: $('benevolence-member-category').value,
                p_urgency: $('benevolence-member-urgency').value,
                p_household_size: Number($('benevolence-member-household').value),
                p_case_summary: $('benevolence-member-summary').value.trim()
            });
            $('benevolence-member-form').reset();
            feedback('Your confidential request was submitted. Reference: ' + (result?.[0]?.case_reference || 'submitted'), 'success');
            await refreshAll();
        } catch (error) {
            feedback(error?.message || 'Your request could not be submitted.', 'error');
        } finally {
            submit.disabled = false;
        }
    }

    async function createReferral(event) {
        event.preventDefault();
        const submit = $('benevolence-referral-form').querySelector('button[type="submit"]');
        submit.disabled = true;
        try {
            const result = await rpc('benevolence_create_referral', {
                p_church_id: state.churchId,
                p_programme_id: $('benevolence-referral-programme').value,
                p_beneficiary_profile_id: null,
                p_beneficiary_name: $('benevolence-referral-name').value.trim(),
                p_beneficiary_contact: $('benevolence-referral-contact').value.trim(),
                p_request_category: $('benevolence-referral-category').value,
                p_urgency: $('benevolence-referral-urgency').value,
                p_household_size: Number($('benevolence-referral-household').value),
                p_case_summary: $('benevolence-referral-summary').value.trim()
            });
            $('benevolence-referral-form').reset();
            feedback('Confidential community referral created. Reference: ' + (result?.[0]?.case_reference || 'created'), 'success');
            await refreshAll();
        } catch (error) {
            feedback(error?.message || 'The community referral could not be created.', 'error');
        } finally {
            submit.disabled = false;
        }
    }

    async function initialize() {
        try {
            state.client = await waitForClient();
            const { data: authData, error: authError } = await state.client.auth.getUser();
            if (authError) throw authError;
            if (!authData?.user) {
                window.location.replace('login.html?redirect=benevolence.html');
                return;
            }
            const { data: profile, error: profileError } = await state.client
                .from('profiles')
                .select('id,church_id,role,status,is_blocked')
                .eq('id', authData.user.id)
                .maybeSingle();
            if (profileError) throw profileError;
            if (!profile || profile.status !== 'active' || profile.is_blocked === true) {
                throw new Error('An active, unblocked account is required to access Benevolence.');
            }
            state.profile = profile;
            const branchContext = await (window.BelieversMeetBranchContextReady || Promise.resolve(null));
            state.churchId = branchContext
                ? (branchContext.getSelectedBranchId?.() || null)
                : (profile.church_id || null);
            if (!state.churchId) throw new Error('Select an active, approved branch before opening Benevolence.');

            $('benevolence-member-form').addEventListener('submit', submitMemberRequest);
            $('benevolence-programme-form').addEventListener('submit', createProgramme);
            $('benevolence-referral-form').addEventListener('submit', createReferral);
            $('benevolence-refresh').addEventListener('click', () => refreshAll().catch(error =>
                feedback(error?.message || 'Refresh failed.', 'error')));

            await refreshAll();
        } catch (error) {
            feedback(error?.message || 'Benevolence could not be loaded.', 'error');
            $('benevolence-member-area').classList.add('hidden');
            $('benevolence-manager-area').classList.add('hidden');
            $('benevolence-casework-area').classList.add('hidden');
            $('benevolence-finance-area').classList.add('hidden');
        }
    }

    document.addEventListener('DOMContentLoaded', initialize);
})();
