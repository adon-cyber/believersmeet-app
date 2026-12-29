import { getSupabaseAdmin, getSupabaseUserContext } from '../lib/supabase-admin.js';
import { classifyCommunityText, findProfanity } from '../lib/community-moderation-policy.js';

const SCOPES = Object.freeze({
    direct_message: { table: 'messages', fields: ['content'] },
    group_message: { table: 'messages', fields: ['content'] },
    feed_post: { table: 'posts', fields: ['content'] },
    feed_comment: { table: 'comments', fields: ['content'] },
    fellowship_story: { table: 'fellowship_stories', fields: ['caption', 'text_content'] },
    profile_bio: { table: 'profiles', fields: ['bio'] },
    event: { table: 'events', fields: ['title', 'description'] },
    community_need: { table: 'community_needs', fields: ['title', 'description'] },
    announcement: { table: 'announcements', fields: ['title', 'content'] },
    church_leader: { table: 'church_leaders', fields: ['name', 'role', 'bio'] },
    business_proposal: { table: 'business_proposals', fields: ['title', 'description'] },
    group_details: { table: 'groups', fields: ['name', 'description'] },
    prayer_request: { table: 'prayer_requests', fields: ['content', 'title'] },
    prayer_response: { table: 'prayer_responses', fields: ['response_text'] },
    sermon: { table: 'sermons', fields: ['title', 'description'] },
    programme: { table: 'programmes', fields: ['title', 'description', 'schedule_text'] },
    gallery_caption: { table: 'gallery_images', fields: ['caption'] },
    volunteer_roster: { table: 'volunteer_roster', fields: ['title', 'description'] },
    business_listing: { table: 'business_directory', fields: ['business_name', 'description'] },
    important_document: { table: 'important_documents', fields: ['title', 'description'] },
    church_application: { table: 'churches', fields: ['name', 'description'] }
});

function respond(res, status, payload) {
    return res.status(status).json(payload);
}

function getBearerToken(req) {
    const header = String(req.headers?.authorization || '');
    const match = header.match(/^Bearer\s+([^\s]+)$/i);
    return match ? match[1] : '';
}

function parseSubmittedFields(scope, value) {
    const manifest = SCOPES[scope];
    if (!manifest || !value || typeof value !== 'object' || Array.isArray(value)) return null;

    const keys = Object.keys(value);
    if (keys.some(key => !manifest.fields.includes(key))) return null;

    const fields = {};
    let totalLength = 0;
    for (const field of manifest.fields) {
        const entry = value[field];
        if (entry !== undefined && entry !== null && typeof entry !== 'string') return null;
        if (typeof entry === 'string') {
            if (entry.length > 12000) return null;
            totalLength += entry.length;
            fields[field] = entry;
        } else {
            fields[field] = null;
        }
    }
    if ((totalLength < 1 && !['fellowship_stories', 'profiles', 'gallery_images'].includes(manifest.table)) || totalLength > 20000) return null;

    return { manifest, fields };
}

export default async function handler(req, res) {
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return respond(res, 405, { error: 'Method not allowed.' });
    }

    const token = getBearerToken(req);
    if (!token) return respond(res, 401, { error: 'Sign in before submitting community content.' });

    const scope = String(req.body?.scope || '');
    const submitted = parseSubmittedFields(scope, req.body?.fields);
    if (!submitted) {
        return respond(res, 400, { error: 'The content could not be prepared for Community Standards review.' });
    }

    const text = submitted.manifest.fields
        .map(field => submitted.fields[field])
        .filter(value => typeof value === 'string' && value.trim())
        .join('\n')
        .slice(0, 20000);

    try {
        const userClient = getSupabaseUserContext(token);
        const { data: authResult, error: authError } = await userClient.auth.getUser(token);
        if (authError || !authResult?.user) {
            return respond(res, 401, { error: 'Your sign-in session is invalid or expired. Please sign in again.' });
        }

        const { data: profile, error: profileError } = await userClient
            .from('profiles')
            .select('id,status,is_blocked')
            .eq('id', authResult.user.id)
            .maybeSingle();
        if (profileError || !profile || profile.status !== 'active' || profile.is_blocked === true) {
            return respond(res, 403, { error: 'An active BelieversMeet account is required to publish community content.' });
        }

        const admin = getSupabaseAdmin();
        const { data: restrictedUntil, error: restrictionError } = await admin.rpc(
            'get_community_moderation_restriction',
            { p_user_id: authResult.user.id }
        );
        if (restrictionError) {
            console.error('Community moderation restriction lookup failed:', restrictionError.code || 'unknown');
            return respond(res, 503, { error: 'Community Standards review is temporarily unavailable. Please try again.' });
        }
        if (restrictedUntil) {
            return respond(res, 429, {
                error: 'Messaging and community posting are temporarily paused while a Community Standards review is pending.',
                restrictedUntil
            });
        }

        // Prayer requests, testimonies and their replies can contain sensitive
        // disclosures. For those channels, block explicit profanity without
        // sending the disclosure text to an external classifier.
        const profanityOnlyScope = ['prayer_request', 'prayer_response'].includes(scope);
        const apiKey = process.env.OPENAI_API_KEY;
        if (!profanityOnlyScope && !apiKey) {
            return respond(res, 503, { error: 'Community Standards review is not configured on this environment. Your content has not been published.' });
        }

        let moderationResult = { categories: {} };
        if (!profanityOnlyScope && text.length > 0) {
            const moderationResponse = await fetch('https://api.openai.com/v1/moderations', {
                method: 'POST',
                headers: {
                    Authorization: 'Bearer ' + apiKey,
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({
                    model: 'omni-moderation-latest',
                    input: text
                }),
                signal: AbortSignal.timeout(15000)
            });
            const moderationPayload = await moderationResponse.json().catch(() => ({}));
            if (!moderationResponse.ok) {
                console.error('Community moderation provider rejected a request:', moderationResponse.status);
                return respond(res, 503, { error: 'Community Standards review is temporarily unavailable. Your content has not been published.' });
            }

            moderationResult = moderationPayload?.results?.[0];
            if (!moderationResult || typeof moderationResult.categories !== 'object') {
                return respond(res, 503, { error: 'Community Standards review returned an incomplete result. Your content has not been published.' });
            }
        }

        const profanityDetected = profanityOnlyScope && findProfanity(text);
        const decision = profanityOnlyScope
            ? { blocked: profanityDetected, categories: profanityDetected ? ['profanity'] : [] }
            : classifyCommunityText(text, moderationResult);
        const { data: recorded, error: recordError } = await admin.rpc(
            'record_community_moderation_decision',
            {
                p_user_id: authResult.user.id,
                p_target_table: submitted.manifest.table,
                p_payload: submitted.fields,
                p_allowed: !decision.blocked,
                p_categories: decision.categories
            }
        );

        if (recordError) {
            console.error('Community moderation decision could not be recorded:', recordError.code || 'unknown');
            return respond(res, 503, { error: 'Community Standards review could not be confirmed. Your content has not been published.' });
        }

        if (decision.blocked || recorded?.allowed === false) {
            return respond(res, 422, {
                blocked: true,
                error: recorded?.restriction_applied
                    ? 'This submission was stopped. Repeated Community Standards violations have temporarily paused messaging and community posting for 24 hours.'
                    : 'This content could not be published because it does not meet BelieversMeet Community Standards. Please revise it respectfully.',
                categories: decision.categories,
                restrictedUntil: recorded?.restricted_until || null
            });
        }

        return respond(res, 200, { allowed: true });
    } catch (error) {
        console.error('Community Standards review failed:', error?.name || 'Error');
        return respond(res, 503, {
            error: error?.name === 'TimeoutError'
                ? 'Community Standards review took too long. Your content has not been published; please try again.'
                : 'Community Standards review is temporarily unavailable. Your content has not been published.'
        });
    }
}

export { SCOPES, parseSubmittedFields };
