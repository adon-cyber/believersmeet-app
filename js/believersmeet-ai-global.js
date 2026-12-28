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
    const POSITION_KEY = 'bmAiGlobalLauncherPositionV1';
    let mountInFlight = false;
    const SAFE_ROUTES = new Set(['events.html','groups.html','fellowship-connect.html','directory.html','gallery.html','sermons.html','programmes.html','volunteer.html','accounting.html','feed.html','workspace-guide.html','system-flow.html','giving.html','giving-history.html','public-church.html','join-church.html','church-dashboard.html','documents.html','settings.html','profile.html','login.html','register-church.html','church-status.html','attendance.html','chat.html','admin.html','subscriptions.html','visitors.html','prayer-wall.html','privacy-notice.html']);

    function getClient() { return window.sbClient || window.supabaseClient || null; }

    function ensureStylesheet() {
        if (document.querySelector('link[data-bm-ai-global-styles]')) return;
        const link = document.createElement('link');
        link.rel = 'stylesheet';
        link.href = 'css/believersmeet-ai-global.css?v=20261228-floating-avatar-v4';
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
            script.src = 'js/believersmeet-ai-knowledge.js?v=20261228-guide-retrieval-v3';
            script.async = true;
            script.addEventListener('load', resolve, { once: true });
            script.addEventListener('error', resolve, { once: true });
            document.head.appendChild(script);
        });
    }

    async function ensureGuideIndex() {
        await ensureKnowledge();
        if (window.BM_GUIDE_INDEX_READY === true) return;
        if (window.BM_GUIDE_INDEX_PROMISE) return window.BM_GUIDE_INDEX_PROMISE;

        window.BM_GUIDE_INDEX_PROMISE = (async () => {
            const routes = ['system-flow.html', 'workspace-guide.html'];
            const additions = [];
            let completedRoutes = 0;

            await Promise.all(routes.map(async route => {
                try {
                    const response = await fetch(route, {
                        credentials: 'same-origin',
                        headers: { Accept: 'text/html' }
                    });
                    if (!response.ok) return;
                    const html = await response.text();
                    const parsed = new DOMParser().parseFromString(html, 'text/html');
                    parsed.querySelectorAll('script,style,nav,footer,form,button,header,template').forEach(node => node.remove());

                    parsed.querySelectorAll('h1,h2,h3,h4').forEach((heading, index) => {
                        if (additions.length >= 180) return;
                        const title = String(heading.textContent || '').replace(/\s+/g, ' ').trim();
                        if (title.length < 4 || title.length > 160) return;

                        const contextParts = [];
                        let sibling = heading.nextElementSibling;
                        let siblingCount = 0;
                        while (sibling && !/^H[1-4]$/i.test(sibling.tagName) && siblingCount < 6) {
                            const text = String(sibling.textContent || '').replace(/\s+/g, ' ').trim();
                            if (text) contextParts.push(text);
                            sibling = sibling.nextElementSibling;
                            siblingCount += 1;
                        }

                        const section = heading.closest('section,article');
                        const parentContext = section
                            ? String(section.textContent || '')
                            : String(heading.parentElement?.parentElement?.textContent || heading.parentElement?.textContent || '');
                        const context = contextParts.join(' ') || parentContext.replace(/\s+/g, ' ').trim();
                        const answer = (title + (context ? '. ' + context : '')).slice(0, 1500);
                        if (answer.length < 28) return;

                        const linkScope = section || heading.parentElement?.parentElement || heading.parentElement;
                        const links = Array.from(linkScope?.querySelectorAll('a[href]') || [])
                            .map(link => ({
                                label: String(link.textContent || 'Open guide').replace(/\s+/g, ' ').trim().slice(0, 80),
                                href: link.getAttribute('href')
                            }))
                            .filter(link => safeRoute(link.href))
                            .slice(0, 3);
                        if (!links.length) links.push({ label: 'Open full guide', href: route });

                        const normalizedTitle = normalizeHelpText(title);
                        const keywords = new Set(normalizedTitle.split(/\s+/).filter(Boolean));
                        normalizeHelpText(answer).split(/\s+/).filter(word => word.length > 3).forEach(word => keywords.add(word));
                        additions.push({
                            id: 'guide-doc-' + route.replace(/[^a-z0-9]/gi, '-') + '-' + index,
                            title,
                            questions: [
                                'How do I use ' + title + '?',
                                'Where can I find the guide for ' + title + '?',
                                'Show me the instructions for ' + title
                            ],
                            keywords: Array.from(keywords).slice(0, 80),
                            answer,
                            links,
                            availability: 'available'
                        });
                    });
                    completedRoutes += 1;
                } catch (error) {
                    // Keep curated guidance available and allow a later retry for this route.
                }
            }));

            if (additions.length) {
                const curated = Array.isArray(window.BELIEVERSMEET_HELP_CONTENT)
                    ? window.BELIEVERSMEET_HELP_CONTENT
                    : [];
                const byId = new Map(curated.map(entry => [entry?.id, entry]));
                additions.forEach(entry => byId.set(entry.id, entry));
                window.BELIEVERSMEET_HELP_CONTENT = Array.from(byId.values());
            }

            // Do not mark the catalogue ready after a partial/network failure.
            window.BM_GUIDE_INDEX_READY = completedRoutes === routes.length;
        })();

        try {
            await window.BM_GUIDE_INDEX_PROMISE;
        } finally {
            window.BM_GUIDE_INDEX_PROMISE = null;
        }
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

    function normalizeHelpText(value) {
        return String(value || '').toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f]/g, '').replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
    }

    function rankLocalHelp(question) {
        const entries = window.BELIEVERSMEET_HELP_CONTENT;
        if (!Array.isArray(entries)) return [];
        const stop = new Set([
            'the','and','for','with','from','what','where','when','how','can','does','this','that',
            'your','you','are','is','to','of','in','on','my','a','an','do','i','it','be','or','if',
            'me','please','help','show','find','tell','about','give','want','need','please'
        ]);
        const aliases = {
            pass:['ticket','admission','entry','coupon','qr'],
            ticket:['pass','admission','coupon','guest','paid'],
            coupon:['ticket','pass','admission','redeem','expiry','validity'],
            expired:['expiry','validity','event','date','midnight'],
            redeem:['use','check in','admission','scan'],
            used:['redeemed','checked in','reuse','already'],
            budget:['accounting','finance','expenses','planning'],
            finance:['accounting','budget','expenses','payments','reconciliation'],
            pastor:['pastoral care','appointment','follow up'],
            appointment:['pastoral care','booking','reminder'],
            offering:['giving','donation','tithe'],
            tithe:['giving','donation','offering'],
            otp:['verification','code','email'],
            qr:['ticket','coupon','check in','scan'],
            manual:['guide','handbook','instructions','walkthrough'],
            tutorial:['guide','instructions','steps','walkthrough'],
            walkthrough:['guide','tutorial','instructions'],
            instructions:['guide','steps','walkthrough','manual'],
            schedule:['event','date','start','end','time','calendar'],
            start:['event','time','schedule','begin'],
            end:['event','time','schedule','finish'],
            calendar:['event','schedule','date'],
            member:['membership','profile','church','account'],
            members:['membership','profile','church','account'],
            church:['membership','profile','dashboard','directory'],
            signup:['register','join','account','membership'],
            login:['sign in','account','password'],
            signin:['login','sign in','account'],
            groups:['small group','fellowship','members'],
            sermon:['sermons','preaching','media'],
            visitor:['visitors','guest','follow up'],
            prayer:['prayer wall','pastoral care','support']
        };
        const normalizedQuery = normalizeHelpText(question);
        const terms = normalizedQuery.split(/\s+/).filter(term => term.length > 1 && !stop.has(term));
        if (!terms.length) return [];
        const expanded = new Set(terms);
        terms.forEach(term => (aliases[term] || []).forEach(alias =>
            normalizeHelpText(alias).split(/\s+/).forEach(word => expanded.add(word))
        ));

        return entries.map(entry => {
            const title = normalizeHelpText(entry.title);
            const questions = (Array.isArray(entry.questions) ? entry.questions : []).map(normalizeHelpText);
            const keywords = (Array.isArray(entry.keywords) ? entry.keywords : []).map(normalizeHelpText);
            const answer = normalizeHelpText(entry.answer);
            const haystack = [title, ...questions, ...keywords, answer].join(' ');
            let score = 0;

            expanded.forEach(term => {
                if (title.split(' ').includes(term)) score += 7;
                else if (title.includes(term)) score += 4;
                if (questions.some(item => item.includes(term))) score += 5;
                if (keywords.some(item => item.split(' ').includes(term))) score += 4;
                else if (keywords.some(item => item.includes(term))) score += 2;
                if (answer.includes(term)) score += 0.5;
            });

            if (normalizedQuery.length >= 5 && title.includes(normalizedQuery)) score += 10;
            if (questions.some(item => item === normalizedQuery)) score += 15;
            const covered = terms.filter(term => haystack.includes(term));
            const coverage = covered.length;
            if (terms.length > 1) score += (coverage / terms.length) * 3;
            return { entry, score, coverage };
        })
            .filter(item => item.score >= 1 && item.coverage > 0)
            .sort((a, b) => b.score - a.score || b.coverage - a.coverage)
            .slice(0, 5);
    }

    function findLocalHelp(question) {
        const ranked = rankLocalHelp(question);
        return ranked.length && ranked[0].score >= 1 ? ranked[0].entry : null;
    }

    function appendLocalHelpResults(thread, question) {
        const ranked = rankLocalHelp(question).filter(item => item.score >= 1);
        if (!ranked.length) return 0;
        const section = document.createElement('section');
        section.className = 'bm-ai-global-results bm-ai-global-guide-results';
        const heading = document.createElement('h3');
        heading.className = 'bm-ai-global-results-heading';
        heading.textContent = 'Related guides and help topics';
        section.appendChild(heading);
        ranked.forEach(({entry}) => {
            const item = document.createElement('article'); item.className = 'bm-ai-global-result';
            const kind = document.createElement('span'); kind.className = 'bm-ai-global-result-kind';
            const availability = String(entry.availability || 'available').toLowerCase();
            kind.textContent = availability === 'planned' ? 'Planned guide' : availability === 'preview' ? 'Preview guide' : 'Reviewed guide';
            const title = document.createElement('strong'); title.className = 'bm-ai-global-result-title'; title.textContent = String(entry.title || 'BelieversMeet guide').slice(0,160);
            item.append(kind,title);
            if (entry.answer) { const summary=document.createElement('p'); summary.className='bm-ai-global-result-summary'; summary.textContent=String(entry.answer).replace(/\s+/g,' ').slice(0,220); item.appendChild(summary); }
            (Array.isArray(entry.links) ? entry.links : []).slice(0,3).forEach(linkData => { const href=safeRoute(linkData && linkData.href); if(!href)return; const link=document.createElement('a'); link.className='bm-ai-global-result-link'; link.href=href; link.textContent=String(linkData.label || 'Open guide').slice(0,80); item.appendChild(link); });
            section.appendChild(item);
        });
        thread.appendChild(section); thread.scrollTop=thread.scrollHeight; return ranked.length;
    }
    function historyStorageKey(userId) { const id=String(userId || '').trim(); return id ? STORAGE_KEY + ':' + id : ''; }
    function clearLegacyHistory() { try { window.sessionStorage.removeItem(STORAGE_KEY); } catch (error) {} }
    function clearSavedHistory(key) { try { if (key) window.sessionStorage.removeItem(key); } catch (error) {} }
    function readSavedHistory(key) {
        try { const saved=JSON.parse(window.sessionStorage.getItem(key) || '[]'); if(!Array.isArray(saved))return []; return saved.slice(-MAX_HISTORY).filter(item=>item && ['user','assistant'].includes(item.role) && typeof item.content==='string').map(item=>({role:item.role,content:item.content.slice(0,1200)})); }
        catch(error) { return []; }
    }
    function saveHistory(history,key) { try { if(key)window.sessionStorage.setItem(key,JSON.stringify(history.slice(-MAX_HISTORY))); } catch(error) {} }
    function readLauncherPosition(userId) { try { const value=JSON.parse(window.localStorage.getItem(POSITION_KEY+':'+userId)||'null'); return value && Number.isFinite(value.left) && Number.isFinite(value.top) ? value : null; } catch(error) { return null; } }
    function saveLauncherPosition(userId,left,top) { try { window.localStorage.setItem(POSITION_KEY+':'+userId,JSON.stringify({left,top})); } catch(error) {} }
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
            '<button type="button" class="bm-ai-global-launcher" id="bm-ai-global-launcher" aria-label="Ask BelieversMeet AI. Drag to move." title="Ask BelieversMeet AI — drag to move" aria-haspopup="dialog" aria-expanded="false"><span class="bm-ai-global-launcher-avatar" aria-hidden="true"><i class="fas fa-user-astronaut"></i></span><span class="bm-ai-global-launcher-pulse" aria-hidden="true"></span></button>' +
            '<section class="bm-ai-global-panel" id="bm-ai-global-panel" role="dialog" aria-modal="false" aria-labelledby="bm-ai-global-title" hidden>' +
                '<header class="bm-ai-global-header"><div class="bm-ai-global-brand"><span class="bm-ai-global-brand-icon" aria-hidden="true"><i class="fas fa-user-astronaut"></i></span><div><h2 id="bm-ai-global-title">BelieversMeet AI</h2><p>Your church workspace assistant</p></div></div><button type="button" class="bm-ai-global-close" id="bm-ai-global-close" aria-label="Close assistant"><i class="fas fa-xmark" aria-hidden="true"></i></button></header>' +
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

        function positionPanel() {
            if (window.matchMedia('(max-width: 767px)').matches) return;
            const rect=launcher.getBoundingClientRect(), width=Math.min(390,window.innerWidth-28), height=Math.min(670,window.innerHeight-130);
            panel.style.left=Math.max(14,Math.min(window.innerWidth-width-14,rect.right-width))+'px';
            panel.style.top=Math.max(14,Math.min(window.innerHeight-height-14,rect.top-height-12))+'px'; panel.style.right='auto'; panel.style.bottom='auto';
        }
        function setOpen(open) { panel.hidden=!open; launcher.setAttribute('aria-expanded',open?'true':'false'); if(open){positionPanel();input.focus();void ensureGuideIndex();} }
        const savedPosition=readLauncherPosition(user.id);
        if(savedPosition){ launcher.style.left=Math.max(8,Math.min(window.innerWidth-64,savedPosition.left))+'px'; launcher.style.top=Math.max(8,Math.min(window.innerHeight-64,savedPosition.top))+'px'; launcher.style.right='auto'; launcher.style.bottom='auto'; }
        let dragState=null;
        launcher.addEventListener('pointerdown',event=>{ if(event.button!==0)return; const rect=launcher.getBoundingClientRect(); dragState={pointerId:event.pointerId,startX:event.clientX,startY:event.clientY,left:rect.left,top:rect.top,moved:false}; launcher.setPointerCapture?.(event.pointerId); });
        launcher.addEventListener('pointermove',event=>{ if(!dragState||dragState.pointerId!==event.pointerId)return; const dx=event.clientX-dragState.startX,dy=event.clientY-dragState.startY; if(Math.abs(dx)+Math.abs(dy)>6)dragState.moved=true; if(!dragState.moved)return; const left=Math.max(8,Math.min(window.innerWidth-launcher.offsetWidth-8,dragState.left+dx)),top=Math.max(8,Math.min(window.innerHeight-launcher.offsetHeight-8,dragState.top+dy)); launcher.style.left=left+'px';launcher.style.top=top+'px';launcher.style.right='auto';launcher.style.bottom='auto';if(!panel.hidden)positionPanel(); });
        launcher.addEventListener('pointerup',event=>{ if(!dragState||dragState.pointerId!==event.pointerId)return; if(dragState.moved){const rect=launcher.getBoundingClientRect();saveLauncherPosition(user.id,rect.left,rect.top);launcher.dataset.dragged='true';window.setTimeout(()=>{delete launcher.dataset.dragged;},0);} dragState=null; });
        launcher.addEventListener('pointercancel',()=>{dragState=null;});
        window.addEventListener('resize',()=>{if(!panel.hidden)positionPanel();});
        launcher.addEventListener('click',()=>{if(launcher.dataset.dragged==='true')return;setOpen(panel.hidden);});
        close.addEventListener('click',()=>setOpen(false));
        const handleDocumentKeydown=event=>{if(event.key==='Escape'&&!panel.hidden)setOpen(false);};
        document.addEventListener('keydown',handleDocumentKeydown);
        let authSubscription = null;
        authSubscription=client.auth.onAuthStateChange((event,session)=>{
            const nextUserId=session?.user?.id||'';
            if(event==='SIGNED_OUT'||(nextUserId&&nextUserId!==user.id)){ assistantSessionActive=false; activeRequestController?.abort(); clearSavedHistory(historyKey); history.length=0; input.value=''; send.disabled=true; thread.replaceChildren(); document.removeEventListener('keydown',handleDocumentKeydown); root.remove(); if(nextUserId&&nextUserId!==user.id){authSubscription?.data?.subscription?.unsubscribe();window.setTimeout(()=>{void mount();},0);} return; }
            if(event==='SIGNED_IN'&&!assistantSessionActive){ authSubscription?.data?.subscription?.unsubscribe(); window.setTimeout(()=>{void mount();},0); }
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
            const requestController = new AbortController(); activeRequestController = requestController;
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
                await ensureGuideIndex();
                if (!assistantSessionActive) return;
                appendLocalHelpResults(thread, cleanQuestion);
                resultCount = Array.isArray(payload.results) ? payload.results.length : 0;
                if (payload.answer) {
                    answerText = String(payload.answer);
                } else {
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
                await ensureGuideIndex();
                if (!assistantSessionActive) return;
                appendLocalHelpResults(thread, cleanQuestion);
                const localEntry = findLocalHelp(cleanQuestion);
                answerText = localEntry?.answer || error?.message || 'BelieversMeet AI is temporarily unavailable.';
                appendMessage(thread, 'assistant', answerText);
                status.textContent = 'Showing reviewed local guidance where available. Search could not be completed.';
                history.push({ role: 'user', content: cleanQuestion });
                history.push({ role: 'assistant', content: answerText });
                if (history.length > MAX_HISTORY) history.splice(0, history.length - MAX_HISTORY);
                saveHistory(history, historyKey);
            } finally {
                if (assistantSessionActive) { activeRequestController=null; send.disabled=false; input.focus(); }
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
