# BelieversMeet AI — deployment setup

The AI assistant is implemented through a same-origin Vercel server endpoint at \`/api/believersmeet-ai\`. The browser never receives an OpenAI API key.

## Required Vercel environment variable

Add this value in Vercel Project Settings → Environment Variables, only as a server-side secret:

- \`OPENAI_API_KEY\` — the OpenAI API key for the BelieversMeet AI service.

Do not create a \`VITE_\`, \`NEXT_PUBLIC_\`, \`PUBLIC_\` or other browser-exposed copy of this key. Do not commit the secret to GitHub or place it in an HTML/JavaScript file.

Optional:

- \`BELIEVERSMEET_AI_MODEL\` — model name for the Responses API. The default is `gpt-6.2-sol`, a balanced everyday model for product-navigation assistance. You can override it with `BELIEVERSMEET_AI_MODEL` in Vercel to select another supported Responses API model after reviewing capability and cost. The server uses the model value configured in \`api/believersmeet-ai.js\`.

Set the secret for Preview first, test it on an exact-head Preview deployment, then configure Production only when a separate release has been authorised. This implementation does not add or change Vercel environment variables automatically.

## Security and service behaviour

- The endpoint requires a valid Supabase bearer session and an active, unblocked profile.
- A private database quota allows 25 requests per user per UTC day. The daily counter does not store question text or generated answers.
- The request contains the current question, current page name, and up to eight previous user/assistant turns, with per-turn length limits.
- The Responses API call sets \`store: false\`.
- Search connectors use a request-scoped client carrying the signed-in user's JWT. PostgreSQL RLS and existing permission-checking RPCs remain authoritative; the model never receives a database or service-role credential.
- Search currently covers visible events, groups, sermons, programmes, active volunteer opportunities, and Accounting account/journal names or references. Only limited titles/categories/dates from non-sensitive modules may be passed to the provider. Accounting result titles are returned to the browser only and are not added to provider context.
- Private messages, visitor contact records, giving/donation details, attendance identities and Pastoral Care records are deliberately excluded until their dedicated privacy and permission connectors have been reviewed and tested.
- The app does not persist AI conversation history in its own database. The floating assistant keeps up to eight recent turns in browser session storage so the conversation can continue between workspace pages in the same tab session; the user should not enter passwords, payment credentials or sensitive pastoral/welfare details.
- The service rejects common credential patterns and warns users not to enter API keys, passwords, OTPs, bank/card information or sensitive personal data.
- The reviewed local Help search remains available if the provider key is absent or the API is unavailable. Approved record-search results can still be shown in the in-app assistant.

Provider-side processing, abuse monitoring and retention remain subject to the current provider API terms/data controls. \`store: false\` disables Responses API response storage for this request; it is not a promise that no provider-side processing or retention occurs. See the Privacy Notice before enabling the service for users.

## Release checklist

1. Add \`OPENAI_API_KEY\` to Preview as a Vercel secret.
2. Deploy the exact branch head to a fresh Preview after the Vercel build-rate limit clears.
3. Test a signed-in member and Church Admin, invalid/expired sessions, blocked profiles, the 25-request daily cap and provider timeout/failure behaviour.
4. Confirm the browser bundle, HTML, source maps and network responses never contain the API key.
5. Review AI usage/cost monitoring and update the Privacy Notice if the provider or processing scope changes.
6. Do not enable the Production environment variable until the separate release approval is recorded.
