# Member signup: OTP and church-code hand-off

## User experience requirement

Member signup continues to require email OTP verification. The member enters the approved church join code once, enters the six-digit email verification code, and BelieversMeet automatically completes the church link. The member should not be asked to re-enter a church code already supplied for that pending signup.

## Recovery behavior

- The pending church code is stored locally with the member email and a 30-minute expiry.
- The value is never placed in a URL.
- If the page reloads before OTP verification, the OTP panel is restored in the same browser.
- If OTP verification creates a session and the page reloads before church linking completes, initialization retries the join using the saved code, but only when the signed-in email matches the pending signup email and the profile is an unlinked ordinary member.
- The saved value is cleared only after the church-link RPC succeeds, or when the account is already linked.
- If browser storage is unavailable, the in-memory flow still works; a reload cannot be recovered in that browser.

## Security boundaries

- OTP verification remains required.
- The existing server-side member-signup preflight continues to validate the approved church code and rate-limit signup attempts.
- The existing `join_church_by_code` RPC remains the authority for linking a member to a church.
- A stored code is short-lived and scoped to the browser; it does not grant account access or bypass OTP.

## Acceptance tests

- A valid join code is submitted once before OTP.
- OTP succeeds and the same join code is used for the church-link RPC.
- A page reload while awaiting OTP restores the OTP panel and original code.
- A page reload after OTP but before linking resumes the link only for the matching signed-in email.
- A failed link leaves the code prefilled for retry.
- Successful linking clears the pending value.
- OTP remains mandatory.