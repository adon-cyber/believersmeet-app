/* Request-scoped BelieversMeet AI search connectors.
 * Every table read runs through the verified user's JWT. PostgreSQL RLS and
 * existing permission-checking RPCs remain the authorization boundary.
 */
const MODULES = [
    { table: 'events', kind: 'Event', href: 'events.html', select: 'id,title,description,event_date,location,category', fields: ['title','description','location','category'], titleField: 'title', summaryField: 'description', dateField: 'event_date', modelSafe: true },
    { table: 'groups', kind: 'Group', href: 'groups.html', select: 'id,name,description,category,location,meeting_time', fields: ['name','description','category','location'], titleField: 'name', summaryField: 'description', dateField: null, modelSafe: true },
    { table: 'sermons', kind: 'Sermon', href: 'sermons.html', select: 'id,title,preacher,category,description,created_at', fields: ['title','preacher','category','description'], titleField: 'title', summaryField: 'description', dateField: 'created_at', modelSafe: true },
    { table: 'programmes', kind: 'Programme', href: 'programmes.html', select: 'id,title,description,programme_date,day_of_week,location,venue', fields: ['title','description','day_of_week','location','venue'], titleField: 'title', summaryField: 'description', dateField: 'programme_date', modelSafe: true },
    { table: 'volunteer_roster', kind: 'Volunteer opportunity', href: 'volunteer.html', select: 'id,title,description,event_date,is_active', fields: ['title','description'], titleField: 'title', summaryField: 'description', dateField: 'event_date', activeOnly: true, modelSafe: true },
    { table: 'accounting_accounts', kind: 'Accounting account', href: 'accounting.html', select: 'id,account_code,account_name,account_type,description,currency_code', fields: ['account_code','account_name','account_type','description'], titleField: 'account_name', summaryField: 'description', prefixField: 'account_code', modelSafe: false },
    { table: 'accounting_journals', kind: 'Accounting journal', href: 'accounting.html', select: 'id,journal_number,description,journal_date,status,functional_currency', fields: ['journal_number','description','status'], titleField: 'journal_number', summaryField: 'description', dateField: 'journal_date', suffixField: 'status', modelSafe: false }
];

function normalizeSearchTerm(value) {
    return String(value || '').normalize('NFKC')
        .replace(/[^\p{L}\p{N}\s'-]/gu, ' ')
        .replace(/\s+/g, ' ').trim().slice(0, 100);
}
function cleanText(value, limit) {
    if (typeof value !== 'string') return '';
    return value.replace(/<[^>]*>/g, ' ').replace(/[\u0000-\u001f\u007f]/g, ' ')
        .replace(/\s+/g, ' ').trim().slice(0, limit);
}
function safeDate(value) {
    if (!value) return '';
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? '' : date.toISOString().slice(0, 10);
}
function toSearchResult(module, row) {
    const baseTitle = cleanText(row[module.titleField], 140);
    if (!baseTitle) return null;
    const prefix = module.prefixField ? cleanText(row[module.prefixField], 30) : '';
    const suffix = module.suffixField ? cleanText(row[module.suffixField], 30) : '';
    return {
        kind: module.kind,
        title: [prefix, baseTitle, suffix].filter(Boolean).join(' · ').slice(0, 180),
        summary: cleanText(row[module.summaryField], 240),
        when: safeDate(module.dateField ? row[module.dateField] : null),
        href: module.href,
        modelSafe: module.modelSafe === true
    };
}
async function queryModule(userClient, module, term) {
    try {
        const pattern = '%' + term + '%';
        const filter = module.fields.map(field => field + '.ilike.' + pattern).join(',');
        let query = userClient.from(module.table).select(module.select).or(filter).limit(5);
        if (module.activeOnly) query = query.eq('is_active', true);
        if (module.dateField) query = query.order(module.dateField, { ascending: true, nullsFirst: false });
        const { data, error } = await query;
        if (error || !Array.isArray(data)) return [];
        return data.map(row => toSearchResult(module, row)).filter(Boolean);
    } catch (error) {
        // A missing table/grant on a partially rolled-out Preview fails closed.
        return [];
    }
}
export async function searchBelieversMeetForUser(userClient, rawQuestion) {
    const term = normalizeSearchTerm(rawQuestion);
    if (term.length < 2) return { results: [], aiContext: [] };
    const batches = await Promise.all(MODULES.map(module => queryModule(userClient, module, term)));
    const results = batches.flat().slice(0, 20);
    const aiContext = results.filter(result => result.modelSafe === true).slice(0, 12).map(result => ({
        kind: result.kind, title: result.title, date: result.when || null, page: result.href
    }));
    return {
        results: results.map(({ modelSafe, ...result }) => result),
        aiContext
    };
}
