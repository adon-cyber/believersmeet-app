# BelieversMeet member email verification (no custom domain required)

## Recommended first SMTP option: a dedicated Gmail account

BelieversMeet can use a normal Gmail address as the SMTP sender. A custom BelieversMeet domain is not required for this initial low-volume setup.

Use a dedicated account for application email (rather than a personal mailbox used for everyday correspondence).

1. Sign in to the dedicated Google account and enable Google 2-Step Verification.
2. Open Google's App Passwords page and create an app password for BelieversMeet. Google may not show this option for accounts enrolled in some security programmes or managed work/school accounts.
3. In **BelieversMeet-Staging** Supabase Dashboard, open **Authentication → SMTP Settings** (the label may appear under Auth settings depending on the Dashboard layout) and enable custom SMTP.
4. Configure:
   - Sender name: `BelieversMeet`
   - Sender email: the dedicated Gmail address
   - SMTP host: `smtp.gmail.com`
   - SMTP port: `465` (SSL) or `587` (STARTTLS)
   - SMTP username: the full Gmail address
   - SMTP password: the Google App Password (not the normal Google account password)
5. In **Authentication → Sign In / Providers → Email**, keep **Confirm email** enabled. Do not enable unverified-email sign-in for member accounts.
6. In the confirmation email template, include the six-digit OTP variable `{{ .Token }}` so the member can paste the code into the BelieversMeet form. The confirmation URL can also be included as a fallback.
7. Ensure the Auth redirect allow-list includes the Staging URL ending in `/join-church.html?verify=1`. Keep Production redirects and settings unchanged during Staging testing.

## Limits and cautions

- Supabase's built-in sender is test-only and only sends to authorised team addresses. Custom SMTP is needed to email ordinary church members.
- Google imposes account-specific daily sending limits and may block unusual or spam-like sending. This is suitable as a low-volume starting point, not a bulk-mail platform.
- Keep the App Password only in Supabase's SMTP settings. Never put it in browser JavaScript, GitHub, or Vercel frontend environment variables.
- If a Gmail App Password is unavailable or Gmail SMTP is unreliable, use an SMTP provider such as Resend/Brevo later; those providers generally require an authenticated sending domain for reliable delivery.
- Configure and test this in **Staging only** before changing Production.

## Current code path

The member-signup Edge Function now performs eligibility checks and IP rate limiting only. The browser then calls Supabase Auth `signUp()`, which must send the confirmation email through the configured SMTP provider. The member enters the OTP and is then linked by the existing `join_church_by_code` RPC, which revalidates the church join code.

This is intentionally separate from Church Admin registration and does not remove that existing verification flow.
