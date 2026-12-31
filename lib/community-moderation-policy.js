const BLOCKED_CATEGORIES = [
    'sexual', 'sexual/minors',
    'harassment', 'harassment/threatening',
    'hate', 'hate/threatening'
];

// Keep the lexical rule narrow. The classifier handles context and additional
// categories; this list catches common explicit profanity that has no dedicated
// Moderation API category. Private care/report channels are deliberately excluded.
const PROFANITY = new Set([
    'fuck', 'fucks', 'fucked', 'fucking', 'fucker', 'fuckers',
    'shit', 'shits', 'shitty', 'shitting',
    'bitch', 'bitches', 'bitching',
    'asshole', 'assholes',
    'motherfucker', 'motherfuckers',
    'cunt', 'cunts',
    'whore', 'whores', 'slut', 'sluts',
    'pussy', 'dickhead', 'dickheads'
]);

export function findProfanity(text) {
    const tokens = String(text || '')
        .normalize('NFKC')
        .toLowerCase()
        .split(/\s+/)
        .map(token => token.replace(/[^a-z]/g, ''))
        .filter(Boolean);
    return tokens.some(token => PROFANITY.has(token));
}

export function getBlockedCategories(result) {
    const categories = result?.categories && typeof result.categories === 'object'
        ? result.categories
        : {};
    return BLOCKED_CATEGORIES.filter(category => categories[category] === true);
}

export function classifyCommunityText(text, result) {
    const blockedCategories = getBlockedCategories(result);
    const profanity = findProfanity(text);
    return {
        blocked: blockedCategories.length > 0 || profanity,
        categories: [...blockedCategories, ...(profanity ? ['profanity'] : [])]
    };
}
