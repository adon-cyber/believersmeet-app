/* Shared pre-publication Community Standards gate.
 * The database enforces a matching one-use pass, so bypassing this browser
 * helper does not bypass the moderation decision.
 */
(function () {
    'use strict';

    async function review(scope, fields) {
        const client = window.sbClient || window.supabaseClient;
        if (!client?.auth) {
            throw new Error('Community Standards review is unavailable. Please refresh and try again.');
        }

        const { data: sessionData, error: sessionError } = await client.auth.getSession();
        const token = sessionData?.session?.access_token;
        if (sessionError || !token) {
            throw new Error('Your sign-in session has expired. Please sign in again.');
        }

        let response;
        try {
            response = await fetch('/api/believersmeet-ai', {
                method: 'POST',
                headers: {
                    Authorization: 'Bearer ' + token,
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({ action: 'moderate-community-content', scope, fields })
            });
        } catch (_) {
            throw new Error('Community Standards review could not be reached. Your content has not been published.');
        }

        const result = await response.json().catch(() => ({}));
        if (!response.ok || result.allowed !== true) {
            throw new Error(result.error || 'Your content could not pass Community Standards review.');
        }
        return result;
    }

    window.BMCommunityModeration = Object.freeze({ review });
})();
