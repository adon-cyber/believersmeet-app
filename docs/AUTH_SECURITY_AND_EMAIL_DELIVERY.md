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

## BelieversMeet domain and transactional email delivery

The selected public domain is `believersmeet.com`. The intended canonical website address is `https://believersmeet.com`, once the domain is connected to the Vercel project and HTTPS is verified.

Use a dedicated transactional sending subdomain to separate Auth email reputation from the main website:

- **Sending domain to authenticate:** `mail.believersmeet.com`
- **Suggested From name:** `BelieversMeet Accounts`
- **Suggested From address:** `no-reply@mail.believersmeet.com`
- **Private account/technical-owner contact:** `adoniakasango@gmail.com` (not displayed to end users; use for Vercel/domain ownership and technical administration contacts).
- **Public support/Reply-To address:** `believersmeeta@gmail.com` (use for Church Admin replies and support correspondence).
- Do not use either Gmail address as the branded From address. Gmail addresses are not a domain BelieversMeet owns or can authenticate; outgoing authentication email must use the authenticated BelieversMeet domain.
- **Recommended initial provider:** Brevo custom SMTP, subject to the owner creating/authorizing the provider account.

This keeps the public website and transactional sender distinct while keeping both under BelieversMeet's domain. Brevo requires control of the sending domain and supplies the exact verification/DKIM/DMARC records to publish. Do not invent DNS values or replace an existing mail configuration.

### DNS and sender authentication sequence

1. The user's chosen DNS manager is Vercel. Vercel's team-domain inventory was checked: `believersmeet.com` is not yet registered/attached to the current team. Vercel's registration availability lookup reported it available, and a read-only one-year quote returned USD 11.90. No purchase was made. Once registered through Vercel, manage the zone from Vercel Domains/DNS. If the domain is purchased elsewhere instead, change the registrar nameservers to Vercel's assigned nameservers before managing its records in Vercel.
2. Create or select a Brevo account, then open **Settings → Senders, Domains, IPs → Domains → Add a domain** and enter `mail.believersmeet.com`.
3. Prefer Brevo's guided authentication only if it identifies the correct DNS provider and the owner is comfortable authorizing the change. Otherwise choose manual authentication and copy the records Brevo generates for this exact subdomain.
4. Publish the provider-generated ownership TXT record, DKIM record(s) (Brevo may provide one TXT or two CNAME records), and one DMARC TXT policy as instructed by Brevo. The record names and values must come from the live Brevo account.
5. Before changing SPF or DMARC, inspect the existing `believersmeet.com` zone. Keep only one SPF record per hostname and one DMARC record at `_dmarc`; merge or amend an existing record rather than adding a duplicate or overwriting unrelated mail services. Preserve current MX records and any existing Google/Microsoft/other mailbox configuration.
6. Wait for Brevo to report the sending domain as authenticated and verify the sender address. Do not connect Supabase to SMTP before the provider reports authentication success.

### Brevo SMTP values for Supabase

Brevo's documented SMTP relay host is `smtp-relay.brevo.com`. Use port `587` (or `2525` where required by the network), the exact SMTP login shown on the Brevo SMTP page, and an **SMTP key** generated there. Do not use a Brevo API key as the SMTP password. Store the credential only in Supabase Authentication → Emails → SMTP Settings. Never put it in browser JavaScript, GitHub, a migration, or Vercel public environment variables.

Supabase requires a custom SMTP host, port, user, password and default From address. Set the From name/address to the BelieversMeet values above. Keep transactional messages separate from marketing campaigns and disable link-tracking or URL-rewriting for authentication emails.

### Supabase Auth URLs and Confirm sign up template

After `believersmeet.com` is routed to the correct Vercel project and its HTTPS certificate is active:

- Set the Supabase **Site URL** to `https://believersmeet.com`.
- Add the exact confirmation redirect `https://believersmeet.com/register-church.html?verify=1` to the Auth redirect allow list. Add the `www` URL only if the website will actively serve it.
- Keep the current Preview deployment/branch URL explicitly allow-listed for Staging tests. The registration code uses `window.location.origin`, so the redirect must match the host where that registration page is running. Do not use a broad wildcard for all Vercel deployments unless there is a reviewed need.
- Configure **Authentication → Email Templates → Confirm sign up** with the OTP-first template above. Supabase's documented default `auth.email.otp_length` is six digits (configurable from 6 to 10); the current BelieversMeet form is six digits, so confirm the project's setting remains at six before enabling the template.
- The template button uses `{{ .RedirectTo }}` to open the app code-entry page; the code itself comes from `{{ .Token }}`. The app link is not a single-use confirmation token.

### SMTP rollout

The Supabase built-in email service is limited testing infrastructure: it sends only to project-organization team addresses and has a shared quota of two emails per hour while email confirmation is enabled. Custom SMTP allows delivery to normal user addresses and makes the project email rate configurable under Authentication → Rate Limits.

1. Authenticate `mail.believersmeet.com` and verify the From address in Brevo.
2. Configure the Brevo SMTP fields in the **Staging** Supabase project first. Keep credentials only in Supabase project settings.
3. Configure and test the Confirm sign up template with a Church Admin test address. Confirm that ordinary member signup still auto-confirms and sends no email.
4. Test delivery to Gmail, Outlook, Yahoo and commonly used regional providers. Check inbox placement, spam placement, delivery/bounce events, and the code's expiry/resend behavior.
5. Only after Staging tests pass, repeat the approved SMTP/template setup in Production. No Production setting is changed in this work.
6. Use `adoniakasango@gmail.com` for private account-owner/technical notifications and `believersmeeta@gmail.com` for public support replies. Do not expose the private owner address in public website content unless explicitly requested.



### Provider comparison (checked 11 December 2026)

- **Brevo — recommended starting candidate:** Its Free plan includes transactional email and 300 sends/day. Starter is listed from $9/month with 5,000 monthly emails and no daily sending limit. Brevo provides an SMTP relay at `smtp-relay.brevo.com`; its SMTP login and SMTP key are retrieved from its SMTP page. Authenticate the sender domain and verify a sender before connecting it to Supabase.
- **Resend — developer-focused alternative:** Its Free plan lists 3,000 emails/month with a 100/day limit; Pro is $20/month for 50,000/month with no daily limit. SMTP uses `smtp.resend.com`, username `resend`, and an API key as the password.
- **Postmark — transactional-focused paid alternative:** Basic is listed at $15/month for 10,000 emails, and the Developer plan includes 100/month for testing. It is a sensible later option if transactional deliverability/diagnostics become a higher priority than keeping early costs minimal.

For BelieversMeet's early Church Admin confirmation volume, start with Brevo's free allowance and upgrade when sustained volume or delivery requirements justify it. Keep the integration on SMTP so the provider can be changed without rewriting the Auth client. This is a provider recommendation only; no provider account, paid subscription or DNS record has been created.

**Configuration still outstanding:** the intended domain is `believersmeet.com`, managed through Vercel, with `mail.believersmeet.com` planned as the transactional sender domain. Vercel reported the domain available in the selected team and quoted USD 11.90 for one year with auto-renew disabled; the purchase has not been approved or completed. The Brevo account, generated DNS records, SMTP key and Supabase Confirm sign up template have not yet been configured. The current application-side OTP UI is on the review branch; the corrected OTP build must be deployed and Staging tested before Production SMTP/template changes.

## Supabase references

- User sessions: https://supabase.com/docs/guides/auth/sessions
- Email sending and SMTP: https://supabase.com/docs/guides/auth/auth-smtp
- Auth email rate limits: https://supabase.com/docs/guides/auth/rate-limits
- Email confirmation templates and OTP: https://supabase.com/docs/guides/auth/auth-email-templates
- Email testing restrictions: https://supabase.com/docs/guides/auth/testing-auth-flows
- Brevo domain authentication: https://help.brevo.com/hc/en-us/articles/12163873383186-Authenticate-your-domain-with-Brevo-Brevo-code-DKIM-DMARC
- Brevo SMTP relay settings: https://developers.brevo.com/docs/smtp-integration
