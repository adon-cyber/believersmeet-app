/* BelieversMeet AI Help client.
 * Uses the authenticated same-origin API for conversational answers and keeps
 * reviewed local help content as a fallback. Provider secrets remain server-side.
 */
(function () {
    'use strict';
    const content = Array.isArray(window.BELIEVERSMEET_HELP_CONTENT) ? window.BELIEVERSMEET_HELP_CONTENT : [];
    const form = document.getElementById('bm-ai-question-form');
    const input = document.getElementById('bm-ai-question');
    const output = document.getElementById('bm-ai-answer');
    const status = document.getElementById('bm-ai-status');
    const suggestions = document.getElementById('bm-ai-suggestions');
    if (!form || !input || !output || !status || !suggestions) return;

    const stopWords = new Set(['a','about','an','and','are','can','do','does','for','how','i','in','is','it','me','my','of','on','or','the','to','where','with','your']);
    const MIN_CONFIDENT_SCORE = 5;
    function normalize(value) {
        return String(value || '').normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
    }
    function tokens(value) {
        return [...new Set(normalize(value).split(/\s+/).filter(token => token.length > 1 && !stopWords.has(token)))];
    }
    function scoreEntry(entry, question, queryTokens) {
        const normalizedQuestion = normalize(question);
        const title = normalize(entry.title);
        const phrases = (entry.questions || []).map(normalize);
        const keywordText = normalize((entry.keywords || []).join(' '));
        const searchable = normalize([entry.title, ...(entry.questions || []), ...(entry.keywords || [])].join(' '));
        let score = 0;
        if (title && normalizedQuestion === title) score += 12;
        if (phrases.some(phrase => phrase === normalizedQuestion)) score += 14;
        if (phrases.some(phrase => phrase.length > 8 && normalizedQuestion.includes(phrase))) score += 9;
        for (const token of queryTokens) {
            if (title.split(' ').includes(token)) score += 4;
            if (keywordText.split(' ').includes(token)) score += 3;
            if (searchable.split(' ').includes(token)) score += 1;
        }
        return score;
    }
    function addParagraphs(parent, value) {
        String(value || '').split(/\n\s*\n/).filter(Boolean).forEach(paragraph => {
            const node = document.createElement('p');
            node.className = 'mt-3 text-sm leading-7 text-slate-700 first:mt-0';
            node.textContent = paragraph;
            parent.appendChild(node);
        });
    }
    function friendlySource(source) {
        const file = String(source || '').split('/').pop() || '';
        return file.replace(/\.(html|md|js)$/i, '').replace(/[-_]+/g, ' ').replace(/\b\w/g, letter => letter.toUpperCase());
    }
    function showEmpty(message, hint = '') {
        output.replaceChildren();
        const card = document.createElement('div');
        card.className = 'rounded-2xl border border-dashed border-slate-300 bg-white p-6 text-center';
        const title = document.createElement('p');
        title.className = 'font-semibold text-slate-900';
        title.textContent = message;
        card.appendChild(title);
        if (hint) {
            const detail = document.createElement('p');
            detail.className = 'mt-2 text-sm leading-6 text-slate-500';
            detail.textContent = hint;
            card.appendChild(detail);
        }
        output.appendChild(card);
    }
    function renderDisambiguation(entries) {
        output.replaceChildren();
        const card = document.createElement('section');
        card.className = 'rounded-2xl border border-slate-200 bg-white p-5 shadow-sm sm:p-7';
        const heading = document.createElement('h2');
        heading.className = 'text-lg font-extrabold text-slate-950';
        heading.textContent = 'Which part of BelieversMeet do you need help with?';
        card.appendChild(heading);
        const detail = document.createElement('p');
        detail.className = 'mt-2 text-sm leading-6 text-slate-600';
        detail.textContent = 'Your question could match more than one topic. Choose the closest topic to see its reviewed instructions.';
        card.appendChild(detail);
        const list = document.createElement('div');
        list.className = 'mt-4 grid gap-2 sm:grid-cols-2';
        entries.forEach(entry => {
            const button = document.createElement('button');
            button.type = 'button';
            button.className = 'rounded-xl border border-slate-200 bg-slate-50 px-4 py-3 text-left text-sm font-bold text-slate-800 hover:border-blue-300 hover:bg-blue-50 focus:outline-none focus:ring-2 focus:ring-blue-500 focus:ring-offset-2';
            button.textContent = entry.title;
            button.addEventListener('click', () => renderEntry(entry));
            list.appendChild(button);
        });
        card.appendChild(list);
        output.appendChild(card);
    }
    function renderEntry(entry, relatedEntries = []) {
        output.replaceChildren();
        const article = document.createElement('article');
        article.className = 'rounded-2xl border border-slate-200 bg-white p-5 shadow-sm sm:p-7';
        const header = document.createElement('div');
        header.className = 'flex flex-wrap items-start justify-between gap-3';
        const heading = document.createElement('h2');
        heading.className = 'text-lg font-extrabold tracking-tight text-slate-950';
        heading.textContent = entry.title;
        header.appendChild(heading);
        const badge = document.createElement('span');
        badge.className = entry.availability === 'available' ? 'rounded-full bg-emerald-50 px-3 py-1 text-xs font-bold text-emerald-800' : 'rounded-full bg-amber-50 px-3 py-1 text-xs font-bold text-amber-800';
        badge.textContent = entry.availability === 'available' ? 'Available guidance' : entry.availability === 'planned' ? 'Not available yet' : 'Help preview';
        header.appendChild(badge);
        article.appendChild(header);

        const answer = document.createElement('div');
        answer.className = 'mt-4';
        addParagraphs(answer, entry.answer);
        article.appendChild(answer);

        if (Array.isArray(entry.links) && entry.links.length) {
            const linkGroup = document.createElement('div');
            linkGroup.className = 'mt-5 flex flex-wrap gap-2';
            entry.links.forEach(link => {
                const anchor = document.createElement('a');
                anchor.className = 'inline-flex items-center gap-2 rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-bold text-white transition hover:bg-indigo-700 focus:outline-none focus:ring-2 focus:ring-blue-500 focus:ring-offset-2';
                anchor.href = link.href;
                anchor.textContent = link.label;
                linkGroup.appendChild(anchor);
            });
            article.appendChild(linkGroup);
        }
        if (Array.isArray(entry.sources) && entry.sources.length) {
            const sourceLine = document.createElement('p');
            sourceLine.className = 'mt-5 border-t border-slate-100 pt-3 text-xs leading-5 text-slate-500';
            sourceLine.textContent = 'Based on: ' + [...new Set(entry.sources.map(friendlySource))].join(' · ');
            article.appendChild(sourceLine);
        }
        output.appendChild(article);

        if (relatedEntries.length) {
            const related = document.createElement('div');
            related.className = 'mt-4 rounded-2xl border border-slate-200 bg-slate-50 p-4';
            const label = document.createElement('p');
            label.className = 'text-xs font-extrabold uppercase tracking-wider text-slate-500';
            label.textContent = 'Related help';
            related.appendChild(label);
            const list = document.createElement('div');
            list.className = 'mt-2 flex flex-wrap gap-2';
            relatedEntries.forEach(item => {
                const button = document.createElement('button');
                button.type = 'button';
                button.className = 'rounded-lg border border-slate-200 bg-white px-3 py-2 text-left text-xs font-semibold text-slate-700 hover:border-blue-300 hover:text-blue-800';
                button.textContent = item.title;
                button.addEventListener('click', () => renderEntry(item));
                list.appendChild(button);
            });
            related.appendChild(list);
            output.appendChild(related);
        }
    }
    function ask(question) {
        const cleanQuestion = String(question || '').trim();
        if (!cleanQuestion) {
            status.textContent = 'Type a question or choose one of the examples.';
            input.focus();
            return;
        }
        const queryTokens = tokens(cleanQuestion);
        if (!queryTokens.length) {
            showEmpty('I could not identify the topic.', 'Try including a feature name such as Giving, Events, Attendance, Groups or church registration.');
            status.textContent = 'No matching help topic.';
            return;
        }
        const ranked = content.map(entry => ({ entry, score: scoreEntry(entry, cleanQuestion, queryTokens) }))
            .filter(item => item.score > 0).sort((a, b) => b.score - a.score);
        if (!ranked.length || ranked[0].score < MIN_CONFIDENT_SCORE) {
            showEmpty('I do not have a verified answer for that question yet.', 'Try a specific feature name or use the links in the workspace. This preview only answers from reviewed BelieversMeet help content.');
            status.textContent = 'No sufficiently strong verified help match was found.';
            return;
        }

        const top = ranked[0];
        const second = ranked[1];
        const normalizedQuestion = normalize(cleanQuestion);
        const exactTopMatch = normalize(top.entry.title) === normalizedQuestion ||
            (top.entry.questions || []).some(phrase => normalize(phrase) === normalizedQuestion);
        const ambiguityGap = Math.max(3, Math.ceil(top.score * 0.25));
        if (second && !exactTopMatch && top.score - second.score < ambiguityGap) {
            renderDisambiguation(ranked.slice(0, 4).map(item => item.entry));
            status.textContent = 'Several topics are a close match. Choose the topic that best describes your question.';
            return;
        }

        const related = ranked.slice(1, 4)
            .filter(item => item.score >= Math.max(MIN_CONFIDENT_SCORE, top.score * 0.55))
            .map(item => item.entry);
        renderEntry(top.entry, related);
        status.textContent = 'Showing the closest reviewed help entry. Check its source page for the latest on-screen instructions.';
    }


    const conversationHistory = [];
    let requestBusy = false;

    function setQuestionBusy(busy) {
        requestBusy = busy;
        const submit = form.querySelector('button[type="submit"]');
        if (submit) {
            submit.disabled = busy;
            submit.innerHTML = busy
                ? '<i class="fas fa-circle-notch fa-spin" aria-hidden="true"></i> Thinking…'
                : '<i class="fas fa-paper-plane" aria-hidden="true"></i> Ask';
        }
    }

    function addChatBubble(role, text) {
        const wrapper = document.createElement('article');
        wrapper.className = role === 'user'
            ? 'ml-auto max-w-[92%] rounded-2xl rounded-br-md border border-blue-200 bg-blue-50 px-4 py-3 text-sm text-blue-950'
            : 'mr-auto max-w-[96%] rounded-2xl rounded-bl-md border border-slate-200 bg-white px-4 py-4 text-sm text-slate-800 shadow-sm';

        const label = document.createElement('p');
        label.className = 'mb-2 text-[10px] font-extrabold uppercase tracking-wider ' +
            (role === 'user' ? 'text-blue-700' : 'text-indigo-700');
        label.textContent = role === 'user' ? 'You' : 'BelieversMeet AI';
        wrapper.appendChild(label);

        String(text || '').split(/\n{2,}/).filter(Boolean).forEach(paragraph => {
            const node = document.createElement('p');
            node.className = 'mt-2 first:mt-0 whitespace-pre-wrap break-words leading-7';
            node.textContent = paragraph;
            wrapper.appendChild(node);
        });
        output.appendChild(wrapper);
        return wrapper;
    }

    function renderConversation() {
        output.replaceChildren();
        conversationHistory.forEach(item => addChatBubble(item.role, item.content));
        output.scrollTop = output.scrollHeight;
    }

    async function getAccessToken() {
        const client = window.sbClient || window.supabaseClient;
        if (!client?.auth) throw new Error('Your sign-in session could not be found.');
        const { data, error } = await client.auth.getSession();
        if (error) throw error;
        const token = data?.session?.access_token;
        if (!token) throw new Error('Please sign in again to use BelieversMeet AI.');
        return token;
    }

    async function askWithAI(question) {
        const cleanQuestion = String(question || '').trim();
        if (!cleanQuestion || requestBusy) return;
        if (cleanQuestion.length > 1600) {
            status.textContent = 'Please keep your question under 1,600 characters.';
            return;
        }

        setQuestionBusy(true);
        conversationHistory.push({ role: 'user', content: cleanQuestion });
        addChatBubble('user', cleanQuestion);
        const loading = document.createElement('div');
        loading.className = 'mr-auto max-w-[90%] rounded-2xl border border-slate-200 bg-white px-4 py-3 text-sm text-slate-500';
        loading.innerHTML = '<i class="fas fa-circle-notch fa-spin mr-2" aria-hidden="true"></i>BelieversMeet AI is preparing an answer…';
        output.appendChild(loading);
        status.textContent = 'Checking reviewed product guidance and any relevant workspace results your account is allowed to view. Sensitive records are excluded from AI search.';
        try {
            const token = await getAccessToken();
            const history = conversationHistory.slice(0, -1).slice(-8).map(item => ({
                role: item.role,
                content: item.content
            }));
            const response = await fetch('/api/believersmeet-ai', {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json',
                    Authorization: 'Bearer ' + token
                },
                body: JSON.stringify({
                    question: cleanQuestion,
                    history,
                    page: { path: window.location.pathname, title: document.title }
                })
            });
            const payload = await response.json().catch(() => ({}));
            loading.remove();

            if (!response.ok) {
                throw new Error(payload?.error || 'BelieversMeet AI is temporarily unavailable.');
            }
            const answer = String(payload.answer || '').trim();
            if (!answer) throw new Error('BelieversMeet AI returned an empty answer.');
            conversationHistory.push({ role: 'assistant', content: answer });
            renderConversation();
            const remaining = Number.isFinite(Number(payload.remaining)) ? Number(payload.remaining) : null;
            status.textContent = remaining === null
                ? 'Answer generated from BelieversMeet product guidance. Your conversation remains in this browser session only.'
                : 'Answer generated. ' + remaining + ' AI question' + (remaining === 1 ? '' : 's') + ' remaining in today’s allowance. Your conversation is not saved by the app.';
        } catch (error) {
            loading.remove();
            conversationHistory.pop();
            const reason = error?.message || 'The AI endpoint could not be reached.';
            status.textContent = reason + ' Showing the closest reviewed Help entry as a fallback.';
            ask(cleanQuestion);
        } finally {
            setQuestionBusy(false);
        }
    }

    const clearConversation = document.getElementById('bm-ai-clear');
    clearConversation?.addEventListener('click', () => {
        if (requestBusy) return;
        conversationHistory.length = 0;
        showEmpty('Conversation cleared.', 'Ask a new BelieversMeet question whenever you are ready.');
        status.textContent = 'This conversation was held in this browser session only and has been cleared.';
    });

    form.addEventListener('submit', event => {
        event.preventDefault();
        askWithAI(input.value);
    });
    suggestions.addEventListener('click', event => {
        const button = event.target.closest('[data-bm-ai-example]');
        if (!button) return;
        const question = button.dataset.bmAiExample || '';
        input.value = question;
        askWithAI(question);
    });
    showEmpty('What would you like help with?', 'Ask about finding a church, joining, giving, payments, events, attendance, groups, chat, sermons or Accounting.');
    status.textContent = 'Ask about BelieversMeet navigation and workflows. Search is limited to non-sensitive workspace content your account is allowed to view.';
})();
