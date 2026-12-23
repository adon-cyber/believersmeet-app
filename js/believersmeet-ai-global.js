/* BelieversMeet AI Global Assistant.
 * Shared, page-aware assistant for authenticated workspace routes.
 * Conversation history is retained only in this browser tab session.
 */
(function () {
    'use strict';
    const ROOT_ID = 'bm-ai-global-assistant';
    const KNOWLEDGE_SCRIPT_ID = 'bm-ai-global-knowledge';
    const MAX_HISTORY = 8;
    const STORAGE_KEY = 'bmAiGlobalConversationV1';
    let mountInFlight = false;
    const SAFE_ROUTES = new Set(['events.html','groups.html','sermons.html','programmes.html','volunteer.html','accounting.html','feed.html']);

    function getClient() { return window.sbClient || window.supabaseClient || null; }

    function ensureStylesheet() {
        if (document.querySelector('link[data-bm-ai-global-styles]')) return;
        const link = document.createElement('link');
        link.rel = 'stylesheet';
        link.href = 'css/believersmeet-ai-global.css?v=20261223-global-ai-v2';
        link.dataset.bmAiGlobalStyles = 'true';
        document.head.appendChild(link);
    }

    function ensureKnowledge() {
        if (Array.isArray(window.BELIEVERSMEET_HELP_CONTENT)) return Promise.resolve();
        const existing = document.getElementById(KNOWLEDGE_SCRIPT_ID);
        if (existing) return new Promise(resolve => {
            existing.addEventListener('load', resolve, { once: true });
            existing.addEventListener('error', resolve, { once: true });
        });
        return new Promise(resolve => {
            const script = document.createElement('script');
            script.id = KNOWLEDGE_SCRIPT_ID;
            script.src = 'js/believersmeet-ai-knowledge.js?v=20261223-global-ai-v1';
            script.async = true;
            script.addEventListener('load', resolve, { once: true });
            script.addEventListener('error', resolve, { once: true });
            document.head.appendChild(script);
        });
    }

    function currentPageContext() {
        const path = (window.location.pathname.split('/').pop() || 'feed.html').replace(/[?#].*$/, '').slice(0, 80);
        const title = String(document.title || 'BelieversMeet Workspace')
            .replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 120);
        return { path, title };
    }

    function appendMessage(thread, role, text) {
        const item = document.createElement('div');
        item.className = role === 'user' ? 'bm-ai-global-message bm-ai-global-message-user' : 'bm-ai-global-message bm-ai-global-message-assistant';
        const label = document.createElement('div');
        label.className = 'bm-ai-global-message-label';
        label.textContent = role === 'user' ? 'You' : 'BelieversMeet AI';
        const body = document.createElement('div');
        body.className = 'bm-ai-global-message-body';
        body.textContent = String(text || '');
        item.append(label, body);
        thread.appendChild(item);
        thread.scrollTop = thread.scrollHeight;
    }

    function safeRoute(value) {
        const route = String(value || '').split(/[?#]/)[0].split('/').pop();
        return SAFE_ROUTES.has(route) ? route : '';
    }

    function appendSearchResults(thread, results) {
        if (!Array.isArray(results) || !results.length) return;
        const section = document.createElement('section');
        section.className = 'bm-ai-global-results';
        const heading = document.createElement('h3');
        heading.className = 'bm-ai-global-results-heading';
        heading.textContent = 'Results your account can access';
        section.appendChild(heading);
        results.slice(0, 20).forEach(result => {
            if (!result || typeof result.title !== 'string') return;
            const item = document.createElement('article');
            item.className = 'bm-ai-global-result';
            const kind = document.createElement('span');
            kind.className = 'bm-ai-global-result-kind';
            kind.textContent = String(result.kind || 'BelieversMeet').slice(0, 40);
            const title = document.createElement('strong');
            title.className = 'bm-ai-global-result-title';
            title.textContent = result.title.slice(0, 160);
            item.append(kind, title);
            if (result.summary) {
                const summary = document.createElement('p');
                summary.className = 'bm-ai-global-result-summary';
                summary.textContent = String(result.summary).slice(0, 260);
                item.appendChild(summary);
            }
            if (result.when) {
                const when = document.createElement('span');
                when.className = 'bm-ai-global-result-date';
                when.textContent = String(result.when).slice(0, 40);
                item.appendChild(when);
            }
            const href = safeRoute(result.href);
            if (href) {
                const link = document.createElement('a');
                link.className = 'bm-ai-global-result-link';
                link.href = href;
                link.textContent = 'Open ' + (result.kind || 'section');
                item.appendChild(link);
            }
            section.appendChild(item);
        });
        if (section.children.length > 1) {
            thread.appendChild(section);
            thread.scrollTop = thread.scrollHeight;
        }
    }

    function findLocalHelp(question) {
        const entries = window.BELIEVERSMEET_HELP_CONTENT;
        if (!Array.isArray(entries)) return null;
        const terms = String(question || '').toLowerCase().replace(/[^\p{L}\p{N}\s'-]/gu, ' ').split(/\s+/).filter(term => term.length > 2);
        if (!terms.length) return null;
        const ranked = entries.map(entry => {
            const haystack = [entry.title, ...(entry.questions || []), ...(entry.keywords || []), entry.answer].join(' ').toLowerCase();
            let score = 0;
            terms.forEach(term => {
                if (haystack.includes(term)) score += 1;
                if (String(entry.title || '').toLowerCase().includes(term)) score += 2;
            });
            return { entry, score };
        }).sort((a, b) => b.score - a.score);
        if (!ranked.length || ranked[0].score < 2) return null;
        if (ranked.length > 1 && ranked[0].score === ranked[1].score) return null;
        return ranked[0].entry;
    }

    function historyStorageKey(userId) {
        const id = String(userId || '').trim();
        return id ? STORAGE_KEY + ':' + id : '';
    }

    function clearLegacyHistory() {
        try {
            // Remove transcripts written by the pre-isolation shared key.
            window.sessionStorage.removeItem(STORAGE_KEY);
        } catch (error) {
            // Storage may be unavailable in restricted browser contexts.
        }
    }

    function clearSavedHistory(key) {
        try {
            if (key) window.sessionStorage.removeItem(key);
        } catch (error) {
            // Storage may be unavailable in restricted browser contexts.
        }
    }

    function readSavedHistory(key) {
        try {
            const saved = JSON.parse(window.sessionStorage.getItem(key) || '[]');
            if (!Array.isArray(saved)) return [];
            return saved.slice(-MAX_HISTORY)
                .filter(item => item && ['user', 'assistant'].includes(item.role) && typeof item.content === 'string')
                .map(item => ({ role: item.role, content: item.content.slice(0, 1200) }));
        } catch (error) {
            return [];
        }
    }

    function saveHistory(history, key) {
        try {
            if (!key) return;
            window.sessionStorage.setItem(key, JSON.stringify(history.slice(-MAX_HISTORY)));
        } catch (error) {
            // Storage can be disabled by browser privacy settings; the assistant still works in memory.
        }
    }

    async function mount() {
        if (document.documentElement.classList.contains('bm-public-donor-mode')) return;
        if (document.getElementById(ROOT_ID) || mountInFlight) return;
        mountInFlight = true;

        try {
            const client = getClient();
            if (!client?.auth) return;

            const { data: authData, error: authError } = await client.auth.getUser();
            const user = authData?.user;
            if (authError || !user?.id) return;

            // A browser tab may be reused by different accounts. Do not load
            // transcripts from a previous user or the legacy shared storage key.
            clearLegacyHistory();
            const historyKey = historyStorageKey(user.id);

            const { data: profile, error: profileError } = await client
                .from('profiles')
                .select('status,is_blocked')
                .eq('id', user.id)
                .maybeSingle();
            if (profileError || !profile || profile.status !== 'active' || profile.is_blocked === true) return;

            const page = currentPageContext();
            if (page.path === 'super-admin.html') {
                const { data: platformAdmin, error: platformAdminError } = await client.rpc('is_super_admin');
                if (platformAdminError || platformAdmin !== true) return;
            }

            ensureStylesheet();
            if (page.path === 'group-video-call.html' || page.path === 'video-call.html') {
                document.body.classList.add('bm-ai-global-call-page');
            }

        const root = document.createElement('div');
        root.id = ROOT_ID;
        root.innerHTML =
            '<button type="button" class="bm-ai-global-launcher" id="bm-ai-global-launcher" aria-label="Ask BelieversMeet AI" title="Ask BelieversMeet AI" aria-haspopup="dialog" aria-expanded="false"><span class="bm-ai-global-launcher-glyph" aria-hidden="true">AI</span><span class="bm-ai-global-launcher-pulse" aria-hidden="true"></span></button>' +
            '<section class="bm-ai-global-panel" id="bm-ai-global-panel" role="dialog" aria-modal="false" aria-labelledby="bm-ai-global-title" hidden>' +
                '<header class="bm-ai-global-header"><div class="bm-ai-global-brand"><span class="bm-ai-global-brand-icon" aria-hidden="true">AI</span><div><h2 id="bm-ai-global-title">BelieversMeet AI</h2><p>Your church workspace assistant</p></div></div><button type="button" class="bm-ai-global-close" id="bm-ai-global-close" aria-label="Close assistant"><i class="fas fa-xmark" aria-hidden="true"></i></button></header>' +
                '<div class="bm-ai-global-page-context" id="bm-ai-global-page-context"></div>' +
                '<div class="bm-ai-global-thread" id="bm-ai-global-thread" role="log" aria-live="polite" aria-relevant="additions"><div class="bm-ai-global-welcome"><strong>How can I help?</strong><p>Ask about a feature, find information your account can access, or get step-by-step guidance. I stay with you while you move around the workspace.</p></div></div>' +
                '<div class="bm-ai-global-status" id="bm-ai-global-status" role="status" aria-live="polite">Search is limited by your existing app permissions.</div>' +
                '<form class="bm-ai-global-form" id="bm-ai-global-form" autocomplete="off"><label class="sr-only" for="bm-ai-global-question">Ask BelieversMeet AI</label><input id="bm-ai-global-question" name="question" type="text" maxlength="1600" placeholder="Ask or search BelieversMeet..." required><button type="submit" id="bm-ai-global-send" aria-label="Send question"><i class="fas fa-arrow-up" aria-hidden="true"></i></button></form>' +
                '<p class="bm-ai-global-privacy">Only approved search fields are used. Short conversation turns stay in this browser tab session for continuity; they are not saved to your account.</p>' +
            '</section>';
        document.body.appendChild(root);

        const launcher = root.querySelector('#bm-ai-global-launcher');
        const panel = root.querySelector('#bm-ai-global-panel');
        const close = root.querySelector('#bm-ai-global-close');
        const form = root.querySelector('#bm-ai-global-form');
        const input = root.querySelector('#bm-ai-global-question');
        const send = root.querySelector('#bm-ai-global-send');
        const thread = root.querySelector('#bm-ai-global-thread');
        const status = root.querySelector('#bm-ai-global-status');
        const pageLabel = root.querySelector('#bm-ai-global-page-context');
        const history = readSavedHistory(historyKey);
        let assistantSessionActive = true;
        let activeRequestController = null;
        history.forEach(item => appendMessage(thread, item.role, item.content));
        pageLabel.textContent = 'Current page: ' + page.title;

        function setOpen(open) {
            panel.hidden = !open;
            launcher.setAttribute('aria-expanded', open ? 'true' : 'false');
            if (open) { input.focus(); void ensureKnowledge(); }
        }

        launcher.addEventListener('click', () => setOpen(panel.hidden));
        close.addEventListener('click', () => setOpen(false));
        const handleDocumentKeydown = event => {
            if (event.key === 'Escape' && !panel.hidden) setOpen(false);
        };
        document.addEventListener('keydown', handleDocumentKeydown);

        // Keep the transcript and live request bound to this verified account.
        const authSubscription = client.auth.onAuthStateChange((event, session) => {
            const nextUserId = session?.user?.id || '';
            const accountChanged = Boolean(nextUserId && nextUserId !== user.id);
            if (event === 'SIGNED_OUT' || accountChanged) {
                assistantSessionActive = false;
                activeRequestController?.abort();
                clearSavedHistory(historyKey);
                history.length = 0;
                input.value = '';
                send.disabled = true;
                thread.replaceChildren();
                document.removeEventListener('keydown', handleDocumentKeydown);
                root.remove();

                if (accountChanged) {
                    authSubscription?.data?.subscription?.unsubscribe();
                    window.setTimeout(() => { void mount(); }, 0);
                }
                return;
            }

            // A user can sign back into the same account without a page reload.
            if (event === 'SIGNED_IN' && !assistantSessionActive) {
                authSubscription?.data?.subscription?.unsubscribe();
                window.setTimeout(() => { void mount(); }, 0);
            }
        });

        async function getAccessToken() {
            const { data, error } = await client.auth.getSession();
            if (error) throw error;
            const token = data?.session?.access_token;
            if (!token) throw new Error('Please sign in again to use BelieversMeet AI.');
            return token;
        }

        async function submitQuestion(question) {
            const cleanQuestion = String(question || '').trim().slice(0, 1600);
            if (!cleanQuestion || send.disabled) return;
            appendMessage(thread, 'user', cleanQuestion);
            input.value = '';
            send.disabled = true;
            status.textContent = 'Searching information your account is allowed to access...';
            let answerText = '';
            let resultCount = 0;
            const requestController = new AbortController();
            activeRequestController = requestController;
            try {
                const token = await getAccessToken();
                if (!assistantSessionActive) return;
                const response = await fetch('/api/believersmeet-ai', {
                    method: 'POST',
                    headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
                    body: JSON.stringify({ question: cleanQuestion, history: history.slice(-MAX_HISTORY), page }),
                    signal: requestController.signal
                });
                const payload = await response.json().catch(() => ({}));
                if (!assistantSessionActive) return;
                appendSearchResults(thread, payload.results);
                resultCount = Array.isArray(payload.results) ? payload.results.length : 0;
                if (payload.answer) {
                    answerText = String(payload.answer);
                } else {
                    await ensureKnowledge();
                    if (!assistantSessionActive) return;
                    const localEntry = findLocalHelp(cleanQuestion);
                    if (localEntry) {
                        answerText = localEntry.answer;
                        status.textContent = 'Showing reviewed BelieversMeet guidance. ' + resultCount + ' searchable result(s) found.';
                    } else if (response.status === 503 || payload.aiConfigured === false) {
                        answerText = 'AI-generated answers are not enabled on this Preview yet. I can still show reviewed guidance and the accessible search results above.';
                        status.textContent = 'Search is available. Preview AI provider setup is still required for generated answers.';
                    } else if (payload.error) {
                        answerText = String(payload.error);
                    } else {
                        answerText = 'I could not find a verified answer. Try a feature name or a more specific question.';
                    }
                }
                appendMessage(thread, 'assistant', answerText);
                history.push({ role: 'user', content: cleanQuestion });
                history.push({ role: 'assistant', content: answerText });
                if (history.length > MAX_HISTORY) history.splice(0, history.length - MAX_HISTORY);
                saveHistory(history, historyKey);
                if (response.status === 503 || payload.aiConfigured === false) {
                    status.textContent = 'Search complete. ' + (payload.remaining ?? 'Your') + ' assistant request(s) remain today. Generated AI answers still need Preview setup.';
                } else if (payload.remaining !== undefined) {
                    status.textContent = 'Answer ready. ' + payload.remaining + ' assistant request(s) remain today. Search respects your existing permissions.';
                } else {
                    status.textContent = resultCount + ' searchable result(s) found. Sensitive modules remain excluded.';
                }
            } catch (error) {
                if (!assistantSessionActive || error?.name === 'AbortError') return;
                await ensureKnowledge();
                if (!assistantSessionActive) return;
                const localEntry = findLocalHelp(cleanQuestion);
                answerText = localEntry?.answer || error?.message || 'BelieversMeet AI is temporarily unavailable.';
                appendMessage(thread, 'assistant', answerText);
                status.textContent = 'Showing reviewed local guidance where available. Search could not be completed.';
                history.push({ role: 'user', content: cleanQuestion });
                history.push({ role: 'assistant', content: answerText });
                if (history.length > MAX_HISTORY) history.splice(0, history.length - MAX_HISTORY);
                saveHistory(history, historyKey);
            } finally {
                if (assistantSessionActive) {
                    activeRequestController = null;
                    send.disabled = false;
                    input.focus();
                }
            }
        }

        form.addEventListener('submit', event => {
            event.preventDefault();
            void submitQuestion(input.value);
        });
        } catch (error) {
            console.warn('BelieversMeet AI launcher initialization failed:', error?.message || 'Unknown error');
        } finally {
            mountInFlight = false;
        }
    }

    window.BelieversMeetAIGlobal = window.BelieversMeetAIGlobal || {};
    window.BelieversMeetAIGlobal.mount = mount;
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', mount, { once: true });
    else mount();
})();
