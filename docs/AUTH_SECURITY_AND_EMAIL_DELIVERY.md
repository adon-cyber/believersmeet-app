# BelieversMeet account security and confirmation-email delivery

Updated: 11 December 2026

## Guest church registration

The church registration page is public. A visitor without an Auth session must be allowed to enter church information and create the first administrator account. The page checks auth.getSession() first and calls auth.getUser() only when a session exists. Supabase's AuthSessionMissingError is not a registration failure when the visitor is a guest.

When email confirmation is enabled, signUp() can return a user without a session. The church application is not submitted until the address has been verified and the user signs in/returns with a valid session. The local draft preserves non-sensitive church details only; passwords and file bytes are never stored.

## One email, one account

The Staging Auth schema already has Supabase's unique auth.users.users_email_partial_key index. BelieversMeet's church and member signup paths normalize email addresses with trim().toLowerCase() before account creation. The member signup Edge Function uses the privileged Auth create-user API and returns a conflict response when account creation is rejected. Church registration additionally recognizes Supabase's duplicate-signup response (user.identities is an empty array) and offers sign-in, password recovery and verification resend rather than continuing as a new account.

Do not create a second user record in public.profiles as a workaround for an existing Auth user. profiles.id remains the same UUID as auth.users.id.

## Two active sessions per account

Migration 20261211172024_enforce_two_auth_sessions_per_user is applied to BelieversMeet-Staging. An AFTER INSERT trigger on auth.sessions serializes concurrent logins per user and keeps the two most recently active, unexpired sessions. Older sessions are deleted; Supabase's foreign key cascades deletion to their refresh tokens. A rollback-only test inserted three synthetic sessions and observed active counts of 1, 2, and 2. The test transaction was rolled back.

This is a two-session cap across all devices and IP addresses, not a geofence. Auth stores the connection IP and user-agent, but IP address alone is not a reliable or privacy-safe determination of a person's exact locality. If the product later needs country/city display or alerts for unfamiliar locations, use a trusted server-side IP-geolocation provider, disclose that processing in the Privacy Notice, and label the result approximate. Never trust a browser-supplied city/country field for security enforcement.

When a third device signs in, the least recently active of the existing sessions is removed. The new session and the most recently active existing session remain. A rollback-only test used three synthetic sessions and verified that the oldest synthetic session was removed while the middle and newest were retained; the database transaction was rolled back.

**Access-token nuance:** deleting an Auth session immediately removes its refresh-token chain, so that device cannot refresh its session. A JWT access token already issued to that device is stateless and may remain accepted until its configured expiry unless a protected endpoint explicitly checks the JWT session_id against auth.sessions. Therefore this enforces a maximum of two refreshable Auth sessions; it is not a zero-second kill switch for every already-issued access token. Keep access-token expiry at a short, supported interval and add session_id validation to especially sensitive server-side operations when immediate revocation is required.

This policy does not prevent password sharing; use MFA and sign-in notification for stronger account protection.

## Confirmation email recommendation

Use a custom transactional SMTP provider on the verified BelieversMeet sending domain. The Supabase built-in email service is for limited testing: it only sends to project-organization team addresses and has a low shared hourly quota (currently documented as two emails per hour while email confirmation is enabled). Supabase documentation says custom SMTP allows mail to any recipient; its default Auth email limit is higher and configurable in Authentication > Rate Limits.

Recommended rollout:

1. Verify a dedicated sender domain (for example, mail.believersmeet.example) with SPF and DKIM. Publish a DMARC policy and use a recognizable From address such as BelieversMeet <no-reply@yourdomain>. Keep support/reply-to separate.
2. Configure custom SMTP in Supabase Authentication > Emails > SMTP Settings. Use provider credentials stored only in Supabase settings, never in browser JavaScript or GitHub.
3. Keep a clickable confirmation link as the primary experience. Configure the Supabase confirmation template to use the supported confirmation URL/token variables and redirect to the appropriate hosted BelieversMeet page. Use a short-lived one-time code as a fallback for users whose email app opens links in a different browser or whose link scanner consumes the link.
4. Keep confirmation enabled for Church Admin accounts. After the link/code is verified, return the user to the saved registration draft and require an authenticated session before submitting the church application.
5. Add rate-limited resend with a visible cooldown, generic responses that do not disclose account existence, and clear spam/junk-folder guidance. Do not send multiple emails on every button click.
6. Add email delivery/bounce monitoring and test delivery to Gmail, Outlook, Yahoo and common regional providers before wider rollout.

Important current-flow note: Church Admin registration uses Supabase email confirmation. The ordinary member member-signup Edge Function currently creates a confirmed Auth user (email_confirm: true) and then signs the user in. Making email verification mandatory for members is a separate onboarding change: create an unconfirmed account, send the confirmation, retain the church join code safely, and complete church joining only after the verified user signs in. Do not simply turn on a global setting without updating that member flow.

## Supabase references

- User sessions: https://supabase.com/docs/guides/auth/sessions
- Email sending and SMTP: https://supabase.com/docs/guides/auth/auth-smtp
- Auth email rate limits: https://supabase.com/docs/guides/auth/rate-limits
- Email confirmation and templates: https://supabase.com/docs/guides/auth/auth-email
