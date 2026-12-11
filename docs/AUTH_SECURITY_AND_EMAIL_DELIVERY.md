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

## Church Admin confirmation: OTP code plus an app link

The Church Admin signup flow uses email confirmation. Ordinary member signup intentionally remains unchanged: member accounts are created with `email_confirm: true`, no confirmation email is sent, and the existing sign-in flow continues. Do not enable global email confirmation for all members or change the member-signup Edge Function as part of this work.

The recommended Church Admin email is OTP-first:

- The email contains Supabase's six-digit `{{ .Token }}` code.
- Its button uses `{{ .RedirectTo }}` to open `register-church.html?verify=1`. This is an app navigation link, not a single-use confirmation token.
- The Church Admin enters the code on the BelieversMeet page. The page calls `supabase.auth.verifyOtp({ email, token, type: 'email' })`, checks that the verified email matches any saved registration draft, then resumes the registration using the authenticated session.
- This avoids a one-use confirmation URL being consumed by email security scanners. Do not add link-tracking/rewrite services to Auth emails.

Suggested Supabase **Confirm sign up** template:

**Subject**
`Verify your BelieversMeet Church Admin account`

**HTML body**
```html
<h2>Verify your Church Admin email</h2>
<p>Use this one-time code to verify the email address for your BelieversMeet Church Admin account:</p>
<p style="font-size: 28px; font-weight: 700; letter-spacing: 8px;">{{ .Token }}</p>
<p>This code expires and can only be used once. Do not share it with anyone.</p>
<p><a href="{{ .RedirectTo }}">Open BelieversMeet to enter your code</a></p>
<p>If you did not start a church registration, you can ignore this email.</p>
```

Set the Confirm sign up template in Supabase Authentication > Email Templates. The OTP code is the proof of email ownership; the app link only opens the page where the code is entered. The confirmation page provides a six-digit input, a one-minute client-side resend cooldown and the server-side Supabase rate limit. The client cooldown improves usability; it is not a substitute for server enforcement.

## Transactional email delivery

Use a custom transactional SMTP provider on the verified BelieversMeet sending domain. The Supabase built-in email service is limited testing infrastructure: it only sends to project-organization team addresses and has a shared quota of two emails per hour while email confirmation is enabled. Custom SMTP allows delivery to normal user addresses and makes the project email rate configurable under Authentication > Rate Limits.

Recommended rollout:

1. Verify a dedicated sender domain (for example, `mail.yourdomain`) with SPF and DKIM. Publish a DMARC policy and use a recognizable From address such as `BelieversMeet <no-reply@yourdomain>`. Keep support/reply-to separate.
2. Configure custom SMTP in Supabase Authentication > Emails > SMTP Settings. Store provider credentials only in Supabase project settings, never in browser JavaScript or GitHub.
3. Configure the Confirm sign up template above, test it with a project-team recipient, then test real external recipients after custom SMTP is configured.
4. Keep the email confirmation requirement scoped to Church Admin signup. Do not change ordinary member signup.
5. Add rate-limited resend, clear spam/junk-folder guidance, bounce monitoring and delivery alerts. Do not send multiple emails on every button click.
6. Test delivery to Gmail, Outlook, Yahoo and commonly used regional providers before wider rollout.

### Provider comparison (checked 11 December 2026)

- **Brevo — recommended starting candidate:** Its Free plan includes transactional email and 300 sends/day. Starter is listed from $9/month with 5,000 monthly emails and no daily sending limit. Brevo provides an SMTP relay at `smtp-relay.brevo.com`; its SMTP login and SMTP key are retrieved from its SMTP page. Authenticate the sender domain and verify a sender before connecting it to Supabase.
- **Resend — developer-focused alternative:** Its Free plan lists 3,000 emails/month with a 100/day limit; Pro is $20/month for 50,000/month with no daily limit. SMTP uses `smtp.resend.com`, username `resend`, and an API key as the password.
- **Postmark — transactional-focused paid alternative:** Basic is listed at $15/month for 10,000 emails, and the Developer plan includes 100/month for testing. It is a sensible later option if transactional deliverability/diagnostics become a higher priority than keeping early costs minimal.

For BelieversMeet's early Church Admin confirmation volume, start with Brevo's free allowance and upgrade when sustained volume or delivery requirements justify it. Keep the integration on SMTP so the provider can be changed without rewriting the Auth client. This is a provider recommendation only; no provider account, paid subscription or DNS record has been created.

**Configuration still outstanding:** no SMTP provider was selected or configured, and no sender-domain DNS records or credentials were supplied. The application-side OTP verification UI is on the review branch, but the Supabase Confirm sign up template must be changed to include `{{ .Token }}` and `{{ .RedirectTo }}` before code entry can work end-to-end.

## Supabase references

- User sessions: https://supabase.com/docs/guides/auth/sessions
- Email sending and SMTP: https://supabase.com/docs/guides/auth/auth-smtp
- Auth email rate limits: https://supabase.com/docs/guides/auth/rate-limits
- Email confirmation templates and OTP: https://supabase.com/docs/guides/auth/auth-email-templates
- Email testing restrictions: https://supabase.com/docs/guides/auth/testing-auth-flows
