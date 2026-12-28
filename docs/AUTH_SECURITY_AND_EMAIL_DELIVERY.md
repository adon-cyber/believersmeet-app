# BelieversMeet account security and confirmation-email delivery

**Updated:** 16 December 2026  
**Environment:** BelieversMeet-Staging unless explicitly stated otherwise

> This guide records the intended identity/security behaviour and the current Staging review state. It supersedes older statements that ordinary member signup should be auto-confirmed. Do not use this document as authorisation to change Production.

## 1. Identity and account rules

- Supabase Auth is the source of identity. Every `public.profiles.id` must correspond to the same UUID as `auth.users.id`.
- Normalise email addresses using `trim().toLowerCase()` before Auth operations.
- Do not create duplicate profiles or a second Auth account to work around an existing identity.
- Do not trust a browser flag, hidden form, local storage value or UI state as proof that an email is verified.
- Member and Church Admin onboarding must require verified ownership of the email address before a protected church-joining or church-application action is completed.

## 2. Member signup — OTP required

Staging's former `member-signup` Edge Function version 12 used the privileged Auth admin API with `email_confirm: true`. That marked the address confirmed without proving mailbox ownership, and the old browser flow then linked the profile to a church. This was a verified authentication bypass. It has been superseded by Staging Edge Function version 13, which performs eligibility/rate-limit preflight only and does not create or auto-confirm Auth users.

The corrected implementation on the current review branch follows this sequence:

1. The browser submits full name, normalised email, password and church join code to the `member-signup` Edge Function.
2. The Edge Function validates input, applies the existing IP rate limit and checks the approved church join code. It is an eligibility preflight only; it must not create an Auth user.
3. The browser calls normal Supabase `auth.signUp()`. Supabase sends the confirmation email through the configured Auth SMTP server.
4. The member enters the six-digit code. The browser calls `auth.verifyOtp({ email, token, type: 'email' })`.
5. Only after successful verification does the browser call the existing `join_church_by_code` RPC. That RPC revalidates the church join code on the server.

The member signup function must not use `auth.admin.createUser()` with `email_confirm: true`, and the browser must not sign in and join the church before OTP verification.

**Staging deployment status (16 December 2026):** Edge Function `member-signup` version 13 is deployed to BelieversMeet-Staging and has been verified to return the eligibility preflight response without calling `auth.admin.createUser`. The member OTP browser flow is present in the READY Preview at commit `83a35d763096f9b0143d023eae67b1ba6a725976` (`https://believersmeet-d3d84gd0e-adoniakasango-3522s-projects.vercel.app`). The real inbox/browser acceptance test is still outstanding. The current PR #46 head `9b0c4cb9d94fa307c013ec8d22ff0bc661c5e4db` has no separate exact-SHA Preview because Vercel has returned the daily build-rate-limit status.

## 3. Church Admin registration — OTP required

Church Admin registration also uses an OTP-first journey:

- Supabase sends a six-digit `{{ .Token }}`.
- The app link should use `{{ .RedirectTo }}` to open the Staging-hosted `register-church.html?verify=1` code-entry page. This is navigation to the app, not proof of verification.
- The applicant enters the code; the app calls `auth.verifyOtp({ email, token, type: 'email' })`.
- The verified email must match the email on the saved non-sensitive registration draft.
- The church application is submitted only after verification and normal application validation.

**Previously reported bypass and Staging remediation:** the browser previously reused a recent OTP timestamp from an earlier login. PR #46 first fixed that UI bypass by resetting registration verification state on each page load. Live Staging review then found that the server RPC guard also needed to bind the signed OTP timestamp to a challenge created specifically for the registration attempt.

**Challenge-bound source implementation on PR #46 (not yet deployed):**
- Before every Church Admin signup, existing-account OTP sign-in, and resend, `register-church.html` calls the server-side `church-registration-otp-challenge` Edge Function. It does not send the Auth OTP unless the challenge request succeeds.
- The Edge Function uses an allowlist limited to the Staging alias and Vercel Preview deployment origins (not the general app domain), validates the email and Cloudflare client-IP header, HMACs the IP using a server-side key, and invokes the challenge issuer using the Supabase service-role credential. The service-role key is never sent to the browser.
- Migration `20261216170039_bind_church_application_otp_to_registration_challenge.sql` creates `private.church_registration_otp_challenges` with RLS enabled and all direct API-role privileges revoked. Challenges expire after 15 minutes; requests are limited to one per email per 60 seconds and 12 per HMAC IP fingerprint per 15 minutes. A new valid request invalidates any earlier unused challenge for that email.
- The public-schema issuer is SECURITY DEFINER with an empty search path, but EXECUTE is revoked from PUBLIC, `anon` and `authenticated`; only `service_role` can call it. The Edge Function is the intended browser-facing path and has `verify_jwt = false` because it must support a new applicant before an Auth session exists.
- The private `assert_recent_email_otp()` guard requires `auth.users.email_confirmed_at`, a signed JWT `amr` method of `otp`, `email/signup` or `magiclink` within the previous 15 minutes, and an OTP timestamp at or after the latest unconsumed challenge for the same normalized Auth email. It locks and consumes that challenge once in the same transaction as the submit/resubmit RPC. A replay, expired challenge, absent challenge or OTP that predates challenge issuance is rejected.
- Challenge issue time is rounded to whole-second precision because JWT `amr.timestamp` values are Unix seconds; this avoids false rejection when an OTP is verified immediately after a challenge is issued.
- The registration page issues challenges before `auth.signUp()`, `auth.signInWithOtp()` and both resend paths. The existing confirmed-email check and prior-session browser reset remain in place.

**Deployment and acceptance boundary (16 December 2026):** the challenge migration has now been applied to BelieversMeet-Staging. Supabase recorded version `20261216170039` as `bind_church_application_otp_to_registration_challenge`; the repository migration file uses that exact version to keep the CLI history aligned. The `church-registration-otp-challenge` Edge Function is ACTIVE at version 1 with `verify_jwt = false`, as required for a new applicant before an Auth session exists. Live database checks confirm the private challenge table has RLS enabled, no policies and no direct table privileges for `anon`, `authenticated` or `service_role`; the issuer is SECURITY DEFINER with an empty search path and is executable only by `service_role`. The private OTP guard remains non-executable directly by API roles and is invoked through the protected application RPC. The disposable PostgreSQL 17 runtime suite previously passed prior-OTP rejection, valid single-use consumption, replay rejection, email mismatch, expiry, rate limits and privilege/privacy checks. These checks do not replace live browser acceptance: confirm the sign-up and existing-account email templates, actual inbox delivery, registration-bound OTP, stale OTP rejection and replay rejection using a controlled Staging test account. Keep P0.1 open until that acceptance is recorded.

## 4. Guest registration and session handling

The Church Registration page is public. A visitor with no Auth session must be allowed to complete the guest form. Check `auth.getSession()` first; call `auth.getUser()` only when a session exists. A missing session is a normal guest state, not an error.

A local registration draft may preserve non-sensitive church details needed to resume the application. Never persist the password, App Password, service-role key, access token or file bytes in browser storage.

An existing signed-in account must not be silently substituted for the person whose details are being registered. Explain which account is signed in and provide a safe local sign-out/account-switch journey.

## 5. Email confirmation template

The Supabase Confirm sign up template should be OTP-first.

**Recommended subject**
`Verify your BelieversMeet account`

**Required template variables**
- `{{ .Token }}` — the one-time code entered in the app.
- `{{ .RedirectTo }}` — app navigation to the code-entry page, such as `register-church.html?verify=1` or the corresponding member page.

For the OTP-first flow, do not replace the app-navigation link with `{{ .ConfirmationURL }}`: that is a direct confirmation URL and changes the interaction by confirming through the link instead of taking the user to the code-entry page. Keep the template wording generic enough for both members and Church Admin applicants.

The email template preview showed the logo image as broken on 16 December. The logo URL must be publicly reachable over HTTPS from an external email client; test the exact URL independently and then inspect a real received email. Supabase's template preview showing `{{ .Token }}` literally is not proof that the delivered message will contain the literal placeholder; the actual send must be tested.

Do not add link-tracking or URL-rewriting to Auth confirmation emails unless specifically tested with the OTP-first redirect flow.

### Existing-account OTP sign-in template

Church applicants who are already signed in must prove current mailbox access too. The app uses `signInWithOtp({ email, options: { shouldCreateUser: false, emailRedirectTo } })` and then `verifyOtp({ email, token, type: 'email' })`. This uses the separate **Magic link or OTP** email template, not the **Confirm sign up** template.

Configure the Magic link or OTP template to include `{{ .Token }}` for the six-digit code and `{{ .RedirectTo }}` for the app's `register-church.html?verify=1` code-entry link. Keep the copy clear that the code verifies mailbox access for a Church Admin application. Do not use `{{ .ConfirmationURL }}` as the app-entry button for this OTP-first flow.

The database checks the signed JWT `amr` claim and requires an email OTP method within 15 minutes, in addition to `auth.users.email_confirmed_at`. The browser's OTP timestamp is only a user-experience hint; the database claim check is authoritative. **Important limitation identified by live Staging review (16 December 2026):** this guard accepts any qualifying email OTP method from the preceding 15 minutes; it does not establish that the OTP was completed after a server-issued challenge for this specific church registration. A direct caller could potentially reuse a recent OTP-authenticated session from an earlier sign-in. The browser now asks for a fresh registration OTP, but this is not yet a complete server-enforced guarantee. Keep P0.1 blocked until a server-only challenge issuer creates a short-lived, single-use challenge immediately before OTP delivery, binds it to the applicant email/identity, and both application RPCs verify that the signed JWT OTP timestamp is at or after challenge issuance and atomically consume the challenge. Test prior-OTP rejection, account/email mismatch, expiry and replay. No challenge migration has been applied.

## 5A. Password recovery — email OTP

The application password-recovery journey is OTP-first. It uses the Supabase **Reset password** email template; it does not use the Magic link or OTP template.

**Browser flow**
1. `forgot-password.html` normalises the email address and calls `auth.resetPasswordForEmail(email, { redirectTo: reset-password.html })`.
2. Supabase sends a recovery email. The page always displays a generic response so an unknown email address cannot be used to enumerate accounts.
3. The user enters the email address, six-digit code and new password on `reset-password.html`.
4. The browser calls `auth.verifyOtp({ email, token, type: 'recovery' })`. The password is not changed unless Supabase returns a valid recovery session.
5. Only after successful verification does the browser call `auth.updateUser({ password })`. The user must confirm the new password, and the existing eight-character mixed-character password policy remains in force.
6. The temporary local recovery session is signed out after a successful password update.

Resending uses `resetPasswordForEmail()` again, has a 60-second page cooldown, and is also subject to Supabase Auth rate limits. Only the most recently issued code should be used. Do not use `signInWithOtp()` or `verifyOtp({ type: 'email' })` for this flow; the recovery verification type must be `recovery`.

**Repository email template**
- `supabase/templates/recovery.html` displays `{{ .Token }}` and a navigation button using `{{ .RedirectTo }}`.
- `supabase/config.toml` configures the local Auth recovery template at `[auth.email.template.recovery]`.
- The recovery template must use `{{ .Token }}`, not `{{ .ConfirmationURL }}`. The reset page link only opens the code-entry UI; it does not verify the email or grant a recovery session.
- Older recovery links already sent before this change remain accepted by the existing-link compatibility path in `reset-password.html`.

**Hosted project configuration is a separate step.** For each hosted Supabase environment, copy the contents of `supabase/templates/recovery.html` into Authentication → Email Templates → Reset password and set the subject to **Your BelieversMeet password reset code**. Keep the redirect URL allow-list restricted to the correct hosted application origin. The repository config does not automatically alter a hosted project's Auth template. Do not change Production during Staging acceptance.

**Acceptance checks**
- [ ] Staging Reset password template uses `{{ .Token }}` and `{{ .RedirectTo }}`, not `{{ .ConfirmationURL }}`.
- [ ] Staging sends a six-digit code to a real controlled test account.
- [ ] Correct code allows password update; wrong, expired and previously-used codes do not.
- [ ] A request for an unknown email shows the same generic browser message as a valid account.
- [ ] Resend obeys both the page cooldown and Supabase Auth rate limits.
- [ ] A password update cannot occur before `verifyOtp({ type: 'recovery' })` succeeds.
- [ ] Successful recovery ends the local recovery session and sends the user to Login.
- [ ] Previously issued reset links continue to work until they expire.
- [ ] Record the exact Preview commit and Staging test evidence before release.

## 6. Staging SMTP configuration snapshot

The following values were visible in the BelieversMeet-Staging Supabase dashboard screenshots on 16 December 2026:

| Setting | Observed value |
|---|---|
| Custom SMTP | Enabled |
| Sender email | `believersmeeta@gmail.com` |
| Sender name | `BelieversMeet Accounts` |
| SMTP host | `smtp.gmail.com` |
| SMTP port | `465` |
| SMTP username | `believersmeeta@gmail.com` |
| SMTP password | Stored and masked in Supabase |

The Google account also showed an existing App Password named **“BelieversMeet Supabase Staging”**, created on 12 December and last used on 12 December. Its secret is intentionally not recorded here. The screenshots do not prove that the masked Supabase password is identical to that App Password or that a current verification email has been delivered successfully.

Supabase displayed a warning that Gmail is a personal rather than transactional provider. This is a deliverability caution, not proof that SMTP is broken. Run an actual test to more than one inbox, inspect spam placement and check Auth logs. Gmail sending limits and account safeguards make this a low-volume starting option, not a guaranteed bulk-mail platform.

**Never put the Gmail App Password in frontend code, Git, a migration, a public Vercel environment variable or a support message.** Keep it only in the Supabase SMTP settings. Do not expose or replace it during routine checks.

## 7. Auth redirect configuration

For Staging:
- Keep the Supabase Site URL and redirect allow-list aligned with the actual hosted Staging origin.
- Allow the exact member and Church Admin code-entry URLs used by the deployed review build.
- Avoid broad wildcard redirect rules unless a separate security review approves them.
- Do not change Production Site URL or redirect rules during Staging work.

For future use of `https://believersmeet.com`, first confirm that the domain is connected to the correct Vercel project and HTTPS is active, then add the exact production redirect intentionally. The main website domain is not required to send current Staging test emails through the Gmail SMTP configuration.

## 8. Two active sessions per account

Migration `20261211172024_enforce_two_auth_sessions_per_user` is recorded as applied to BelieversMeet-Staging. An AFTER INSERT trigger on `auth.sessions` serializes concurrent logins per user and keeps the two most recently active, unexpired sessions. Older sessions are deleted; Supabase's foreign key cascades deletion to their refresh tokens. A rollback-only test inserted three synthetic sessions and observed active counts of 1, 2 and 2. The test transaction was rolled back.

This is a two-session cap across all devices and IP addresses, not a geofence. Auth stores connection IP and user-agent, but IP address alone is not a reliable or privacy-safe determination of a person's exact locality. If the product later needs country/city display or alerts for unfamiliar locations, use a trusted server-side IP-geolocation provider, disclose that processing in the Privacy Notice and label results approximate. Never trust a browser-supplied city/country field for security enforcement.

When a third device signs in, the least recently active of the existing sessions is removed. The new session and the most recently active existing session remain.

**Access-token nuance:** deleting an Auth session immediately removes its refresh-token chain, so that device cannot refresh. A JWT access token already issued to that device is stateless and may remain accepted until its configured expiry unless a protected endpoint explicitly checks the JWT `session_id` against `auth.sessions`. Therefore, this enforces a maximum of two refreshable Auth sessions; it is not a zero-second kill switch for every already-issued access token. Keep access-token expiry at a short supported interval and add `session_id` validation to especially sensitive server-side operations when immediate revocation is required.

This policy does not prevent password sharing; use MFA and sign-in notifications for stronger account protection.

## 9. Staging acceptance checklist

- [ ] Confirm Email remains enabled and Email provider remains enabled.
- [ ] Confirm Gmail custom SMTP settings remain enabled without exposing the password.
- [ ] Verify the exact Staging redirect for both member and Church Admin registration.
- [ ] Receive a real email and verify the OTP, expiry and resend behaviour.
- [ ] Verify the email logo loads in the actual received email.
- [ ] Confirm an unverified member cannot sign in or join a church.
- [x] Staging database guard applied to new and resubmitted Church Admin applications; rollback-only claim test rejects password-only auth and accepts recent OTP.
- [ ] Confirm a Church Admin applicant with only a password session cannot submit or resubmit through the browser without a fresh email OTP.
- [ ] Confirm the Magic link or OTP template sends the six-digit code and returns to the correct Staging form.
- [ ] Confirm a stale OTP claim older than 15 minutes is rejected by both application RPCs.
- [ ] Confirm wrong, expired, duplicate and resent codes behave safely.
- [ ] Confirm a verified member joins only the church identified by the valid join code.
- [ ] Test separate clean-browser and already-signed-in-browser scenarios.
- [ ] Record the exact tested commit, Preview URL, Edge Function version and test evidence in the release register.

## 10. References

- Supabase Auth sessions: https://supabase.com/docs/guides/auth/sessions
- Supabase custom SMTP: https://supabase.com/docs/guides/auth/auth-smtp
- Supabase Auth rate limits: https://supabase.com/docs/guides/auth/rate-limits
- Supabase email templates and OTP: https://supabase.com/docs/guides/auth/auth-email-templates
- Supabase email testing restrictions: https://supabase.com/docs/guides/auth/testing-auth-flows
- Google App Passwords: https://support.google.com/accounts/answer/185833
