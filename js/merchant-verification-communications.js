/* Private Super Admin <-> Church Admin Pesapal merchant verification conversations. */
(function () {
    'use strict';

    const BUCKET = 'merchant-verification-evidence';
    const MAX_FILE_BYTES = 10 * 1024 * 1024;
    const MAX_ATTACHMENTS = 5;
    const ALLOWED_MIME = new Set(['application/pdf', 'image/jpeg', 'image/png', 'image/webp']);
    const STATUS_LABELS = {
        awaiting_church: 'Awaiting Church Admin',
        awaiting_super_admin: 'Awaiting Super Admin',
        under_review: 'Under review',
        evidence_accepted: 'Evidence accepted',
        changes_requested: 'More information requested',
        rejected: 'Rejected',
        closed: 'Closed'
    };

    const root = document.getElementById('merchant-verification-centre');
    if (!root) return;

    const mode = root.dataset.mode === 'super-admin' ? 'super-admin' : 'church-admin';
    const state = {
        client: null,
        user: null,
        profile: null,
        selectedThreadId: null,
        threads: [],
        loading: false,
        realtimeChannel: null,
        lastRealtimeRefresh: 0
    };

    const $ = id => document.getElementById(id);
    const escapeHtml = value => String(value ?? '').replace(/[&<>"']/g, character => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    })[character]);

    function formatDate(value) {
        if (!value) return 'Date unavailable';
        const date = new Date(value);
        return Number.isNaN(date.getTime())
            ? 'Date unavailable'
            : date.toLocaleString('en-UG', {
                timeZone: 'Africa/Kampala',
                dateStyle: 'medium',
                timeStyle: 'short'
            });
    }

    function notice(message, kind = 'info') {
        const host = $('merchant-verification-notice');
        if (!host) return;
        const styles = {
            error: 'border-rose-200 bg-rose-50 text-rose-800',
            success: 'border-emerald-200 bg-emerald-50 text-emerald-800',
            info: 'border-blue-200 bg-blue-50 text-blue-800'
        };
        host.className = 'mb-4 rounded-xl border px-4 py-3 text-sm ' + (styles[kind] || styles.info);
        host.textContent = message;
        host.classList.remove('hidden');
    }

    function setBusy(button, busy, label) {
        if (!button) return;
        if (busy) {
            button.dataset.originalLabel = button.textContent;
            button.disabled = true;
            button.textContent = label || 'Working…';
        } else {
            button.disabled = false;
            if (button.dataset.originalLabel) {
                button.textContent = button.dataset.originalLabel;
                delete button.dataset.originalLabel;
            }
        }
    }

    async function waitForClient() {
        for (let attempt = 0; attempt < 40; attempt += 1) {
            const client = window.sbClient || window.supabaseClient;
            if (client) return client;
            await new Promise(resolve => window.setTimeout(resolve, 100));
        }
        throw new Error('BelieversMeet could not connect to the database.');
    }

    async function waitForSuperAdminChurchSelect() {
        for (let attempt = 0; attempt < 60; attempt += 1) {
            const select = $('event-pesapal-church-select');
            if (select && select.options.length > 1 && !select.disabled) return select;
            await new Promise(resolve => window.setTimeout(resolve, 100));
        }
        throw new Error('The receiving-church list is not ready. Refresh the Super Admin page and try again.');
    }

    function selectedChurchId() {
        return $('event-pesapal-church-select')?.value || '';
    }

    async function loadCurrencyOptions() {
        if (mode !== 'super-admin') return;
        const select = $('merchant-verification-currency-select');
        const churchId = selectedChurchId();
        if (!select) return;

        select.disabled = true;
        select.innerHTML = '<option value="">Loading Accounting currencies…</option>';
        if (!churchId) {
            select.innerHTML = '<option value="">Choose a receiving church first</option>';
            return;
        }

        const result = await state.client.rpc(
            'super_admin_list_church_pesapal_currency_capabilities',
            { p_church_id: churchId }
        );
        if (result.error) throw result.error;

        const rows = Array.isArray(result.data) ? result.data : [];
        select.innerHTML = '<option value="">Select currency…</option>' + rows.map(row => {
            const code = String(row.currency_code || '').toUpperCase();
            return '<option value="' + escapeHtml(code) + '">' +
                escapeHtml(code + ' — ' + (row.currency_name || code)) + '</option>';
        }).join('');
        select.disabled = rows.length === 0;
        if (!rows.length) select.innerHTML = '<option value="">No Accounting-enabled currencies</option>';
    }

    function setListLoading(message) {
        const host = $('merchant-verification-thread-list');
        if (host) {
            host.innerHTML = '<div class="rounded-xl border border-slate-200 bg-white p-5 text-sm text-slate-500">' +
                escapeHtml(message) + '</div>';
        }
    }

    function renderThreads() {
        const host = $('merchant-verification-thread-list');
        if (!host) return;

        if (!state.threads.length) {
            const message = mode === 'super-admin'
                ? 'Create a request when a church needs to provide Pesapal merchant confirmation.'
                : 'A conversation will appear here when BelieversMeet requests confirmation for your church merchant.';
            host.innerHTML = '<div class="rounded-xl border border-dashed border-slate-300 bg-white p-7 text-center">' +
                '<span class="mx-auto flex h-11 w-11 items-center justify-center rounded-xl bg-blue-50 text-blue-700"><i class="fas fa-comments"></i></span>' +
                '<h3 class="mt-3 text-sm font-bold text-slate-900">No merchant verification conversations</h3>' +
                '<p class="mt-1 text-xs leading-5 text-slate-500">' + escapeHtml(message) + '</p></div>';
            return;
        }

        const query = ($('merchant-verification-search')?.value || '').trim().toLowerCase();
        const visibleThreads = state.threads.filter(thread =>
            !query || [thread.subject,thread.church_name,thread.currency_code,thread.status].join(' ').toLowerCase().includes(query)
        );
        if (query && state.selectedThreadId && !visibleThreads.some(thread => thread.thread_id === state.selectedThreadId)) {
            renderEmptyDetail();
        }
        host.innerHTML = visibleThreads.length ? visibleThreads.map(thread => {
            const selected = thread.thread_id === state.selectedThreadId;
            const unread = Number(thread.unread_count || 0);
            const tone = thread.status === 'evidence_accepted'
                ? 'bg-emerald-50 text-emerald-700'
                : ['rejected', 'closed'].includes(thread.status)
                    ? 'bg-slate-100 text-slate-600'
                    : 'bg-amber-50 text-amber-800';
            return '<button type="button" class="merchant-verification-thread-row mb-2 w-full rounded-xl border px-4 py-3 text-left transition ' +
                (selected ? 'border-blue-400 bg-blue-50 ring-2 ring-blue-100' : 'border-slate-200 bg-white hover:border-blue-200') +
                '" data-thread-id="' + escapeHtml(thread.thread_id) + '">' +
                '<div class="flex items-start justify-between gap-2">' +
                '<span class="min-w-0 truncate text-sm font-bold text-slate-900">' + escapeHtml(thread.subject) + '</span>' +
                (unread ? '<span class="shrink-0 rounded-full bg-blue-700 px-2 py-0.5 text-[10px] font-bold text-white">' + unread + ' new</span>' : '') +
                '</div><p class="mt-1 text-xs text-slate-500">' +
                (mode === 'super-admin' ? escapeHtml(thread.church_name) + ' · ' : '') +
                escapeHtml(thread.currency_code) + ' · ' + escapeHtml(formatDate(thread.last_message_at)) +
                '</p><span class="mt-2 inline-flex rounded-full px-2.5 py-1 text-[10px] font-bold ' + tone + '">' +
                escapeHtml(STATUS_LABELS[thread.status] || thread.status) + '</span></button>';
        }).join('') : '<div class="rounded-xl border border-dashed border-slate-300 bg-white p-7 text-center text-sm text-slate-500">No conversations match your search.</div>';
    }

    function renderEmptyDetail() {
        const host = $('merchant-verification-thread-detail');
        if (!host) return;
        host.innerHTML = '<div class="flex min-h-[22rem] flex-col items-center justify-center rounded-xl border border-dashed border-slate-300 bg-white px-6 py-10 text-center">' +
            '<span class="flex h-12 w-12 items-center justify-center rounded-xl bg-slate-100 text-slate-500"><i class="fas fa-message text-lg"></i></span>' +
            '<h3 class="mt-3 text-sm font-bold text-slate-800">Select a conversation</h3>' +
            '<p class="mt-1 max-w-sm text-xs leading-5 text-slate-500">Messages, evidence attachments and review decisions will appear here.</p></div>';
    }

    async function loadThreads() {
        if (state.loading) return;
        state.loading = true;
        setListLoading('Loading merchant verification conversations…');
        try {
            const filter = $('merchant-verification-status-filter')?.value || 'all';
            const churchId = mode === 'super-admin' ? (selectedChurchId() || null) : null;
            const result = await state.client.rpc(
                'list_my_merchant_verification_threads',
                { p_status: filter, p_church_id: churchId }
            );
            if (result.error) throw result.error;
            state.threads = Array.isArray(result.data) ? result.data : [];
            renderThreads();

            if (state.selectedThreadId && state.threads.some(row => row.thread_id === state.selectedThreadId)) {
                await openThread(state.selectedThreadId, false, false);
            } else if (!state.selectedThreadId && state.threads.length) {
                await openThread(state.threads[0].thread_id, false, false);
            } else if (!state.threads.length) {
                state.selectedThreadId = null;
                renderEmptyDetail();
            }
        } catch (error) {
            console.error('Merchant verification conversations could not load:', error);
            setListLoading(error?.message || 'Merchant verification conversations could not load.');
        } finally {
            state.loading = false;
        }
    }

    async function signedAttachmentUrl(path) {
        const result = await state.client.storage.from(BUCKET).createSignedUrl(path, 300);
        if (result.error) {
            console.warn('Private merchant verification attachment could not be signed:', result.error);
            return '';
        }
        return result.data?.signedUrl || '';
    }

    async function renderMessage(message) {
        const mine = message.sender_id === state.user.id;
        const attachments = Array.isArray(message.attachments) ? message.attachments : [];
        const attachmentRows = [];

        for (const attachment of attachments) {
            const url = await signedAttachmentUrl(attachment.storage_path);
            if (!url) {
                attachmentRows.push('<div class="mt-2 rounded-lg border border-slate-200 px-3 py-2 text-xs text-slate-500">' +
                    escapeHtml(attachment.file_name) + ' · secure link unavailable</div>');
            } else {
                attachmentRows.push('<a href="' + escapeHtml(url) + '" target="_blank" rel="noopener noreferrer" ' +
                    'class="mt-2 flex items-center gap-2 rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs font-semibold text-blue-700 hover:bg-blue-50">' +
                    '<i class="fas ' + (attachment.mime_type === 'application/pdf' ? 'fa-file-pdf' : 'fa-image') + '"></i>' +
                    '<span class="min-w-0 flex-1 truncate">' + escapeHtml(attachment.file_name) + '</span>' +
                    '<span class="text-[10px] text-slate-400">' + (Number(attachment.size_bytes || 0) / 1024).toFixed(0) + ' KB</span>' +
                    '<i class="fas fa-arrow-up-right-from-square text-[10px]"></i></a>');
            }
        }

        const body = String(message.body || '').trim();
        return '<article class="max-w-[94%] rounded-2xl border ' +
            (mine ? 'ml-auto border-blue-200 bg-blue-50' : 'mr-auto border-slate-200 bg-white') +
            ' px-4 py-3 shadow-sm"><div class="flex flex-wrap items-center justify-between gap-2">' +
            '<p class="text-xs font-bold text-slate-800">' + escapeHtml(mine ? 'You' : message.sender_name || message.sender_side) + '</p>' +
            '<time class="text-[10px] text-slate-400">' + escapeHtml(formatDate(message.created_at)) + '</time></div>' +
            (body ? '<p class="mt-2 whitespace-pre-wrap break-words text-sm leading-6 text-slate-700">' + escapeHtml(body) + '</p>' : '') +
            attachmentRows.join('') + '</article>';
    }

    function renderReviewControls(thread) {
        if (mode !== 'super-admin') return '';
        if (['rejected', 'closed'].includes(thread.status)) {
            return '<p class="mt-4 rounded-lg bg-slate-100 p-3 text-xs text-slate-500">This conversation is closed. A new verification request is required for another review.</p>';
        }
        return '<div class="mt-4 rounded-xl border border-indigo-100 bg-indigo-50/50 p-4">' +
            '<h4 class="text-xs font-extrabold uppercase tracking-wide text-slate-700">Super Admin review</h4>' +
            '<p class="mt-1 text-[11px] leading-5 text-slate-500">Evidence acceptance records the review only. It does not activate online ticket checkout.</p>' +
            '<label class="mt-3 block text-xs font-semibold text-slate-700" for="merchant-verification-review-note">Review note / decision reason</label>' +
            '<textarea id="merchant-verification-review-note" rows="2" maxlength="1000" class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm" placeholder="Explain what was checked or what the Church Admin must provide."></textarea>' +
            '<label class="mt-3 block text-xs font-semibold text-slate-700" for="merchant-verification-evidence-reference">Pesapal written confirmation reference (required when accepting)</label>' +
            '<input id="merchant-verification-evidence-reference" maxlength="300" class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm" placeholder="Support case / merchant confirmation reference">' +
            '<div class="mt-3 flex flex-wrap gap-2">' +
            '<button type="button" data-review-decision="under_review" class="rounded-lg border border-indigo-200 bg-white px-3 py-2 text-xs font-bold text-indigo-700 hover:bg-indigo-50">Start review</button>' +
            '<button type="button" data-review-decision="changes_requested" class="rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-xs font-bold text-amber-800 hover:bg-amber-100">Request more information</button>' +
            '<button type="button" data-review-decision="evidence_accepted" class="rounded-lg bg-emerald-600 px-3 py-2 text-xs font-bold text-white hover:bg-emerald-700">Accept evidence</button>' +
            '<button type="button" data-review-decision="rejected" class="rounded-lg border border-rose-200 bg-rose-50 px-3 py-2 text-xs font-bold text-rose-700 hover:bg-rose-100">Reject</button>' +
            '<button type="button" data-review-decision="closed" class="rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs font-bold text-slate-600 hover:bg-slate-100">Close conversation</button></div></div>';
    }

    async function openThread(threadId, markRead = true, showLoading = true) {
        state.selectedThreadId = threadId;
        renderThreads();
        const host = $('merchant-verification-thread-detail');
        if (showLoading && host) {
            host.innerHTML = '<div class="rounded-xl border border-slate-200 bg-white p-6 text-sm text-slate-500">' +
                '<i class="fas fa-circle-notch fa-spin mr-2"></i>Opening conversation…</div>';
        }

        try {
            const result = await state.client.rpc(
                'get_my_merchant_verification_thread',
                { p_thread_id: threadId }
            );
            if (result.error) throw result.error;
            if (!result.data?.thread) throw new Error('The conversation details were not returned.');

            if (markRead) {
                const readResult = await state.client.rpc(
                    'mark_my_merchant_verification_thread_read',
                    { p_thread_id: threadId }
                );
                if (readResult.error) console.warn('Conversation read marker could not be updated:', readResult.error);
            }

            const thread = result.data.thread;
            const messages = Array.isArray(result.data.messages) ? result.data.messages : [];
            const rendered = [];
            for (const message of messages) rendered.push(await renderMessage(message));

            const acceptedNote = thread.status === 'evidence_accepted'
                ? '<div class="mt-3 rounded-lg border border-emerald-200 bg-emerald-50 p-3 text-xs leading-5 text-emerald-800"><strong>Evidence accepted.</strong> ' +
                    escapeHtml(thread.review_note || '') + '<br>Confirmation reference: <strong>' +
                    escapeHtml(thread.evidence_reference || 'Not recorded') +
                    '</strong><br>Online event-ticket checkout remains disabled until the separate Super Admin merchant-capability action is completed.</div>'
                : '';
            const noteHtml = thread.review_note && thread.status !== 'evidence_accepted'
                ? '<div class="mt-3 rounded-lg border border-amber-200 bg-amber-50 p-3 text-xs leading-5 text-amber-900"><strong>Latest review note:</strong> ' +
                    escapeHtml(thread.review_note) + '</div>'
                : '';

            host.innerHTML = '<div class="rounded-xl border border-slate-200 bg-white shadow-sm">' +
                '<div class="border-b border-slate-200 p-4"><div class="flex flex-wrap items-start justify-between gap-3"><div>' +
                '<p class="text-[10px] font-bold uppercase tracking-wider text-blue-700">' +
                escapeHtml(thread.currency_code) + ' · ' + escapeHtml(thread.church_name || 'Church merchant') + '</p>' +
                '<h3 class="mt-1 text-base font-extrabold text-slate-900">' + escapeHtml(thread.subject) + '</h3>' +
                '</div><span class="inline-flex rounded-full bg-slate-100 px-3 py-1 text-[10px] font-bold text-slate-700">' +
                escapeHtml(STATUS_LABELS[thread.status] || thread.status) + '</span></div>' +
                acceptedNote + noteHtml + '</div>' +
                '<div class="max-h-[30rem] space-y-3 overflow-y-auto bg-slate-50/70 p-4" id="merchant-verification-message-list">' +
                (rendered.join('') || '<p class="text-xs text-slate-500">No messages have been sent yet.</p>') + '</div>' +
                renderReviewControls(thread) +
                (!['rejected', 'closed'].includes(thread.status)
                    ? '<div class="border-t border-slate-200 p-4"><label for="merchant-verification-reply" class="block text-xs font-bold text-slate-700">Reply</label>' +
                      '<textarea id="merchant-verification-reply" rows="3" maxlength="5000" class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" placeholder="Write a reply or explain the evidence attached."></textarea>' +
                      '<div class="mt-3 flex flex-wrap items-center justify-between gap-3"><label class="flex cursor-pointer items-center gap-2 text-xs font-semibold text-slate-600">' +
                      '<i class="fas fa-paperclip text-blue-700"></i><span>Attach PDF or image (max 10 MB each, 5 files)</span>' +
                      '<input id="merchant-verification-files" class="sr-only" type="file" multiple accept=".pdf,.jpg,.jpeg,.png,.webp,application/pdf,image/jpeg,image/png,image/webp"></label>' +
                      '<span id="merchant-verification-file-label" class="text-[11px] text-slate-400">No files selected</span></div>' +
                      '<div class="mt-3 flex justify-end"><button type="button" id="merchant-verification-send-reply" class="rounded-lg bg-blue-700 px-4 py-2.5 text-xs font-bold text-white hover:bg-blue-800">Send reply</button></div></div>'
                    : '<div class="border-t border-slate-200 p-4 text-xs text-slate-500">This conversation is closed and cannot receive further replies.</div>') +
                '</div>';

            const messageList = $('merchant-verification-message-list');
            if (messageList) messageList.scrollTop = messageList.scrollHeight;
            if (markRead) await loadThreads();
        } catch (error) {
            console.error('Merchant verification conversation could not open:', error);
            if (host) host.innerHTML = '<div class="rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">' +
                escapeHtml(error?.message || 'Could not open this conversation.') + '</div>';
        }
    }

    function extensionFor(file) {
        const ext = String(file.name || '').split('.').pop().toLowerCase();
        const allowed = ['pdf', 'jpg', 'jpeg', 'png', 'webp'];
        return allowed.includes(ext) ? ext : ({
            'application/pdf': 'pdf',
            'image/jpeg': 'jpg',
            'image/png': 'png',
            'image/webp': 'webp'
        }[file.type] || '');
    }

    function validateFiles(files) {
        if (files.length > MAX_ATTACHMENTS) throw new Error('Attach no more than five evidence files to one message.');
        for (const file of files) {
            if (!ALLOWED_MIME.has(file.type)) throw new Error('Evidence attachments must be PDF, JPEG, PNG or WebP files.');
            if (!file.size || file.size > MAX_FILE_BYTES) throw new Error('Each evidence attachment must be between 1 byte and 10 MB.');
            if (!extensionFor(file)) throw new Error('A supported file extension is required.');
        }
    }

    async function uploadEvidence(threadId, files) {
        const uploaded = [];
        const metadata = [];
        try {
            for (const file of files) {
                const ext = extensionFor(file);
                const objectId = window.crypto?.randomUUID
                    ? window.crypto.randomUUID()
                    : (Date.now().toString(16) + Math.random().toString(16).slice(2)).padEnd(36, '0').slice(0, 36);
                const storagePath = threadId + '/' + state.user.id + '/' + objectId + '.' + ext;
                const result = await state.client.storage.from(BUCKET).upload(storagePath, file, {
                    cacheControl: '3600',
                    contentType: file.type,
                    upsert: false
                });
                if (result.error) throw result.error;
                uploaded.push(storagePath);
                metadata.push({
                    storage_path: storagePath,
                    file_name: String(file.name || ('evidence.' + ext)).slice(0, 200),
                    mime_type: file.type,
                    size_bytes: file.size
                });
            }
            return { uploaded, metadata };
        } catch (error) {
            if (uploaded.length) {
                const cleanup = await state.client.storage.from(BUCKET).remove(uploaded);
                if (cleanup.error) console.warn('Unattached evidence cleanup failed:', cleanup.error);
            }
            throw error;
        }
    }

    async function sendReply() {
        const button = $('merchant-verification-send-reply');
        const body = $('merchant-verification-reply')?.value || '';
        const files = Array.from($('merchant-verification-files')?.files || []);
        if (!state.selectedThreadId) return;
        try {
            validateFiles(files);
            setBusy(button, true, 'Sending…');
            const uploaded = await uploadEvidence(state.selectedThreadId, files);
            const result = await state.client.rpc('send_merchant_verification_message', {
                p_thread_id: state.selectedThreadId,
                p_body: body.trim(),
                p_attachments: uploaded.metadata
            });
            if (result.error) {
                if (uploaded.uploaded.length) {
                    const cleanup = await state.client.storage.from(BUCKET).remove(uploaded.uploaded);
                    if (cleanup.error) console.warn('Unattached evidence cleanup failed:', cleanup.error);
                }
                throw result.error;
            }
            notice('Your reply has been sent securely.', 'success');
            await openThread(state.selectedThreadId, true, true);
        } catch (error) {
            notice(error?.message || 'Your reply could not be sent.', 'error');
        } finally {
            setBusy(button, false);
        }
    }

    async function createRequest() {
        const button = $('merchant-verification-create-request');
        const churchId = selectedChurchId();
        const currencyCode = $('merchant-verification-currency-select')?.value || '';
        const subject = $('merchant-verification-subject')?.value.trim() || '';
        const message = $('merchant-verification-initial-message')?.value.trim() || '';
        if (!churchId || !currencyCode || !subject || !message) {
            notice('Choose a receiving church and currency, then enter a subject and request message.', 'error');
            return;
        }
        try {
            setBusy(button, true, 'Creating secure request…');
            const result = await state.client.rpc('create_merchant_verification_request', {
                p_church_id: churchId,
                p_currency_code: currencyCode,
                p_subject: subject,
                p_message: message
            });
            if (result.error) throw result.error;
            $('merchant-verification-subject').value = '';
            $('merchant-verification-initial-message').value = '';
            notice('Merchant verification request created. The Church Admin has been notified.', 'success');
            state.selectedThreadId = result.data;
            await loadThreads();
            await openThread(result.data, true, true);
        } catch (error) {
            notice(error?.message || 'The merchant verification request could not be created.', 'error');
        } finally {
            setBusy(button, false);
        }
    }

    async function reviewThread(decision) {
        if (!state.selectedThreadId) return;
        const note = $('merchant-verification-review-note')?.value.trim() || '';
        const evidence = $('merchant-verification-evidence-reference')?.value.trim() || null;
        if (note.length < 10 || note.length > 1000) {
            notice('Enter a review note between 10 and 1,000 characters.', 'error');
            return;
        }
        if (decision === 'evidence_accepted' && (!evidence || evidence.length < 3 || evidence.length > 300)) {
            notice('Enter the written Pesapal confirmation reference before accepting the evidence.', 'error');
            return;
        }
        const button = root.querySelector('[data-review-decision="' + decision + '"]');
        try {
            setBusy(button, true, 'Saving review…');
            const result = await state.client.rpc('review_merchant_verification_thread', {
                p_thread_id: state.selectedThreadId,
                p_decision: decision,
                p_note: note,
                p_evidence_reference: decision === 'evidence_accepted' ? evidence : null
            });
            if (result.error) throw result.error;
            notice(
                decision === 'evidence_accepted'
                    ? 'Evidence accepted. Online event-ticket checkout remains disabled until the separate merchant-capability step is completed.'
                    : 'The review decision has been recorded and the Church Admin has been notified.',
                'success'
            );
            await loadThreads();
            await openThread(state.selectedThreadId, true, true);
        } catch (error) {
            notice(error?.message || 'The review decision could not be saved.', 'error');
        } finally {
            setBusy(button, false);
        }
    }

    function bindEvents() {
        root.addEventListener('click', event => {
            const threadButton = event.target.closest('[data-thread-id]');
            if (threadButton) {
                void openThread(threadButton.dataset.threadId, true, true);
                return;
            }
            const reviewButton = event.target.closest('[data-review-decision]');
            if (reviewButton && mode === 'super-admin') {
                void reviewThread(reviewButton.dataset.reviewDecision);
                return;
            }
            if (event.target.closest('#merchant-verification-send-reply')) {
                void sendReply();
                return;
            }
            if (event.target.closest('#merchant-verification-create-request')) {
                void createRequest();
            }
        });

        $('merchant-verification-status-filter')?.addEventListener('change', () => {
            state.selectedThreadId = null;
            void loadThreads();
        });
        $('merchant-verification-search')?.addEventListener('input', renderThreads);

        root.addEventListener('change', event => {
            if (event.target?.id === 'merchant-verification-files') {
                const files = Array.from(event.target.files || []);
                const label = $('merchant-verification-file-label');
                if (label) label.textContent = files.length ? (files.length + ' file(s) selected') : 'No files selected';
            }
        });

        $('event-pesapal-church-select')?.addEventListener('change', async () => {
            if (mode !== 'super-admin') return;
            try {
                await loadCurrencyOptions();
                state.selectedThreadId = null;
                await loadThreads();
            } catch (error) {
                notice(error?.message || 'Church currencies could not load.', 'error');
            }
        });
    }

    function subscribeToNotifications() {
        if (!state.client || !state.user || state.realtimeChannel) return;
        state.realtimeChannel = state.client
            .channel('merchant-verification-' + state.user.id)
            .on('postgres_changes', {
                event: 'INSERT',
                schema: 'public',
                table: 'notifications',
                filter: 'user_id=eq.' + state.user.id
            }, payload => {
                if (payload.new?.type !== 'merchant_verification') return;
                const now = Date.now();
                if (now - state.lastRealtimeRefresh < 300) return;
                state.lastRealtimeRefresh = now;
                void loadThreads();
                if (state.selectedThreadId) void openThread(state.selectedThreadId, false, false);
            })
            .subscribe(status => {
                if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT') {
                    console.warn('Merchant verification notification subscription:', status);
                }
            });
    }

    async function init() {
        try {
            state.client = await waitForClient();
            const authResult = await state.client.auth.getUser();
            if (authResult.error || !authResult.data?.user) {
                throw new Error('Sign in to view merchant verification conversations.');
            }
            state.user = authResult.data.user;

            const profileResult = await state.client.from('profiles')
                .select('id,church_id,role,status,is_blocked')
                .eq('id', state.user.id)
                .maybeSingle();
            if (profileResult.error || !profileResult.data) {
                throw new Error('Your BelieversMeet profile could not be verified.');
            }
            state.profile = profileResult.data;

            if (mode === 'super-admin') {
                const adminResult = await state.client.rpc('is_super_admin');
                if (adminResult.error || adminResult.data !== true) {
                    throw new Error('Only an allowlisted Super Admin may access this communication centre.');
                }
                await waitForSuperAdminChurchSelect();
                await loadCurrencyOptions();
            } else {
                const role = String(state.profile.role || '').toLowerCase();
                if (!['admin', 'church_admin'].includes(role)
                    || state.profile.status !== 'active'
                    || state.profile.is_blocked === true
                    || !state.profile.church_id) {
                    throw new Error('Only an active Church Admin can access merchant verification conversations.');
                }
            }

            // Keep the panel hidden until this caller has passed its server-backed role check.
            root.classList.remove('hidden');
            bindEvents();
            await loadThreads();
            const threadId = new URLSearchParams(window.location.search).get('merchant_verification_thread');
            if (threadId) {
                await openThread(threadId, true, true);
                root.scrollIntoView({ behavior: 'smooth', block: 'start' });
            }
            subscribeToNotifications();
        } catch (error) {
            console.error('Merchant verification communication centre could not initialize:', error);
            const list = $('merchant-verification-thread-list');
            if (list) {
                list.innerHTML = '<div class="rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">' +
                    escapeHtml(error?.message || 'This communication centre is unavailable.') + '</div>';
            }
            renderEmptyDetail();
        }
    }

    document.addEventListener('DOMContentLoaded', init);
})();