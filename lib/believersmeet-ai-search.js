/* Request-scoped BelieversMeet AI search connectors.
 * Every table read runs through the verified user's JWT. PostgreSQL RLS and
 * existing permission-checking RPCs remain the authorization boundary.
 */
const MODULES = [
    {
        table: 'events', kind: 'Event', href: 'events.html',
        select: 'id,title,description,event_date,location,category',
        fields: ['title', 'description', 'location', 'category'],
        hints: ['event', 'events', 'concert', 'conference', 'retreat', 'meeting'],
        titleField: 'title', summaryField: 'description', dateField: 'event_date',
        ascending: true, upcomingField: 'event_date', modelSafe: true
    },
    {
        table: 'groups', kind: 'Group', href: 'groups.html',
        select: 'id,name,description,category,location,meeting_time',
        fields: ['name', 'description', 'category', 'location'],
        hints: ['group', 'groups', 'fellowship', 'cell', 'cells'],
        titleField: 'name', summaryField: 'description', dateField: null, modelSafe: true
    },
    {
        table: 'sermons', kind: 'Sermon', href: 'sermons.html',
        select: 'id,title,preacher,category,description,created_at',
        fields: ['title', 'preacher', 'category', 'description'],
        hints: ['sermon', 'sermons', 'preaching', 'preached', 'worship'],
        titleField: 'title', summaryField: 'description', dateField: 'created_at',
        ascending: false, modelSafe: true
    },
    {
        table: 'programmes', kind: 'Programme', href: 'programmes.html',
        select: 'id,title,description,programme_date,day_of_week,location,venue',
        fields: ['title', 'description', 'day_of_week', 'location', 'venue'],
        hints: ['programme', 'programmes', 'program', 'schedule', 'activity', 'activities'],
        titleField: 'title', summaryField: 'description', dateField: 'programme_date',
        ascending: true, modelSafe: true
    },
    {
        table: 'volunteer_roster', kind: 'Volunteer opportunity', href: 'volunteer.html',
        select: 'id,title,description,event_date,is_active',
        fields: ['title', 'description'],
        hints: ['volunteer', 'volunteers', 'serving', 'serve', 'opportunity', 'opportunities'],
        titleField: 'title', summaryField: 'description', dateField: 'event_date',
        ascending: true, upcomingField: 'event_date', activeOnly: true, modelSafe: true
    },
    {
        table: 'accounting_accounts', kind: 'Accounting account', href: 'accounting.html',
        select: 'id,account_code,account_name,account_type,description,currency_code',
        fields: ['account_code', 'account_name', 'account_type', 'description'],
        hints: ['accounting', 'account', 'accounts', 'ledger', 'budget', 'budgets', 'cashbook'],
        titleField: 'account_name', summaryField: null, prefixField: 'account_code', modelSafe: false
    },
    {
        table: 'accounting_journals', kind: 'Accounting journal', href: 'accounting.html',
        select: 'id,journal_number,description,journal_date,status,functional_currency',
        fields: ['journal_number', 'description', 'status'],
        hints: ['journal', 'journals', 'entries', 'entry', 'posting', 'postings'],
        titleField: 'journal_number', summaryField: null, dateField: 'journal_date',
        ascending: false, suffixField: 'status', modelSafe: false
    }
];

const MODULE_HINT_WORDS = new Set(MODULES.flatMap(module => module.hints));

const STOP_WORDS = new Set([
    'please', 'show', 'find', 'search', 'look', 'get', 'list', 'tell', 'me', 'my',
    'where', 'what', 'who', 'when', 'why', 'how', 'can', 'could', 'would', 'should',
    'do', 'does', 'did', 'is', 'are', 'was', 'were', 'the', 'a', 'an', 'and', 'or',
    'with', 'without', 'to', 'for', 'of', 'in', 'on', 'at', 'about', 'from', 'by',
    'this', 'that', 'these', 'those', 'all', 'any', 'some', 'upcoming', 'next',
    'latest', 'recent', 'soon', 'today', 'tomorrow', 'yesterday', 'app', 'believersmeet',
    'church', 'myself', 'our', 'your', 'their', 'there', 'here', 'please'
]);

function normalizeSearchTerms(value) {
    const tokens = String(value || '').normalize('NFKC').toLowerCase()
        .replace(/[^\p{L}\p{N}\s-]/gu, ' ')
        .split(/\s+/)
        .map(token => token.trim())
        .filter(token => token.length > 2 && !STOP_WORDS.has(token) && !MODULE_HINT_WORDS.has(token));
    return Array.from(new Set(tokens)).slice(0, 4);
}

function cleanText(value, limit) {
    if (typeof value !== 'string') return '';
    return value.replace(/<[^>]*>/g, ' ')
        .replace(/[\u0000-\u001f\u007f]/g, ' ')
        .replace(/\s+/g, ' ').trim().slice(0, limit);
}

function safeDate(value) {
    if (!value) return '';
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? '' : date.toISOString().slice(0, 10);
}

function toSearchResult(module, row, relevance) {
    const baseTitle = cleanText(row[module.titleField], 140);
    if (!baseTitle) return null;
    const prefix = module.prefixField ? cleanText(row[module.prefixField], 30) : '';
    const suffix = module.suffixField ? cleanText(row[module.suffixField], 30) : '';
    return {
        kind: module.kind,
        title: [prefix, baseTitle, suffix].filter(Boolean).join(' · ').slice(0, 180),
        summary: module.summaryField ? cleanText(row[module.summaryField], 240) : '',
        when: safeDate(module.dateField ? row[module.dateField] : null),
        href: module.href,
        modelSafe: module.modelSafe === true,
        relevance
    };
}

async function queryModule(userClient, module, terms, queryWords) {
    const moduleRequested = module.hints.some(hint => queryWords.has(hint));
    if (!terms.length && !moduleRequested) return [];

    try {
        let query = userClient.from(module.table)
            .select(module.select)
            .limit(12);

        if (terms.length) {
            const clauses = terms.flatMap(term =>
                module.fields.map(field => field + '.ilike.%' + term + '%')
            ).join(',');
            query = query.or(clauses);
        }

        if (module.activeOnly) query = query.eq('is_active', true);
        if (module.upcomingField && (queryWords.has('upcoming') || queryWords.has('next'))) {
            query = query.gte(module.upcomingField, new Date().toISOString().slice(0, 10));
        }
        if (module.dateField) {
            query = query.order(module.dateField, {
                ascending: module.ascending !== false,
                nullsFirst: false
            });
        }

        const { data, error } = await query;
        if (error || !Array.isArray(data)) return [];

        return data.map(row => {
            const relevance = terms.reduce((score, term) => {
                const matched = module.fields.some(field =>
                    String(row[field] || '').toLowerCase().includes(term)
                );
                return score + (matched ? 1 : 0);
            }, moduleRequested ? 1 : 0);
            return toSearchResult(module, row, relevance);
        }).filter(Boolean);
    } catch (error) {
        // A missing table/grant on a partially rolled-out Preview fails closed.
        return [];
    }
}

export async function searchBelieversMeetForUser(userClient, rawQuestion) {
    const terms = normalizeSearchTerms(rawQuestion);
    const queryWords = new Set(String(rawQuestion || '').normalize('NFKC').toLowerCase()
        .replace(/[^\p{L}\p{N}\s-]/gu, ' ').split(/\s+/).filter(Boolean));
    if (!terms.length && !MODULES.some(module => module.hints.some(hint => queryWords.has(hint)))) {
        return { results: [], aiContext: [] };
    }

    const batches = await Promise.all(MODULES.map(module =>
        queryModule(userClient, module, terms, queryWords)
    ));
    const ranked = batches.flat()
        .sort((a, b) => b.relevance - a.relevance || String(a.when || '').localeCompare(String(b.when || '')))
        .slice(0, 20);
    const aiContext = ranked
        .filter(result => result.modelSafe === true)
        .slice(0, 12)
        .map(result => ({
            kind: result.kind,
            title: result.title,
            date: result.when || null,
            page: result.href
        }));

    return {
        results: ranked.map(({ modelSafe, relevance, ...result }) => result),
        aiContext
    };
}
