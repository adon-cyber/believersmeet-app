# Public and Guest Church Giving Journey

**Integrated source branch:** `preview/chat-profile-superadmin-integration-20261216`
**Scope:** Public Church profile, general Giving page, secure Pesapal checkout and donor history
**Status:** Integrated into the shared Staging review candidate; signed-in browser and provider Sandbox acceptance remain outstanding.

## Public Church discovery

A visitor opens `public-church.html`, which lists approved churches from the safe public directory view. The visitor may search by church name or location and open a profile to view published identity, service schedule, location/map, programmes and activities, fellowship gallery, leadership and connection information. Only church details published for public display are shown.

## How a public guest can donate

1. The visitor opens an approved church's public profile.
2. The visitor selects **Continue to Secure Online Giving**. The public profile routes to `giving.html?church_id=<church UUID>`.
3. The shared Giving page preselects that church and explains that the profile's church is the receiving church. The donor can confirm the destination, currency, category and amount before continuing.
4. The visitor enters donor name, email, phone and payer country. A BelieversMeet account or sign-in is not required for guest checkout.
5. The browser sends the checkout request to `/api/pesapal-checkout`. The server validates that the selected church is approved and has completed Pesapal setup, then reserves the attempt through the private idempotency RPC and creates a pending transaction with `user_id = NULL`.
6. The visitor completes payment on Pesapal. BelieversMeet verifies provider status server-side; a browser redirect alone is not proof of a completed payment.
7. When Pesapal returns with a pending state, the donor is told not to submit another payment for the same attempt and can check the same reference again.

## Other Giving entry routes

- The homepage Giving entry opens the public donor experience without preselecting a church; the visitor chooses an approved receiving church.
- A signed-in member with a church association is directed to that church by the server, even if a different church ID is supplied in the browser URL.
- A signed-in user without a church association can choose an approved receiving church.
- Platform Super Admin selection behavior remains separately authorised.
- A guest returning from Pesapal keeps the standalone public donor presentation even though the original `church_id` query may not be present on the callback URL.

## Online checkout versus direct giving

A Public Church profile may show two distinct methods:
- **Secure online giving:** shared Giving page followed by Pesapal. The checkout is created and its status verified by BelieversMeet.
- **Direct transfer:** bank or mobile-money instructions published by the church. This is completed with the church's payment provider and is separate from the Pesapal checkout transaction.

Online Pesapal checkout is only offered when the church has completed its payment setup. If online checkout is not available, the page explains that the donor may use published direct-transfer details or contact the church.

## Guest records and My Giving History

Guest checkout stores donor contact details with the financial transaction but does not attach an Auth user ID. Therefore a guest gift does not appear in a signed-in account's My Giving History. Donors who need account-linked history should sign in before making the gift. The guest-facing page discloses this limitation before checkout.

An email address supplied during checkout is a payer detail; the UI does not promise that an email receipt is automatically sent.

## Eligibility and payment constraints

- Online checkout requires an approved church with configured Pesapal credentials.
- The current online Giving API accepts UGX and USD, validates amount precision and requires donor contact information.
- The phone calling-code selector and payer-country field are separate. The supported payer-country codes are UG, US, GB, CA, AU, DE, FR, NL, IE, ZA, KE, TZ, RW, NG and GH.
- Guest payments remain pending until provider verification confirms a final status.
- Pending or review-required attempts must not cause duplicate checkout submissions.
- Payment credentials and service-role secrets remain server-side.

## Release and acceptance boundary

The public church directory, How It Works page, Guest Giving UX, and supporting regression tests are included in the integrated PR #46 review branch. The current change adds UI and guidance while preserving the idempotent checkout reservation, provider status verification, transaction ownership and existing RLS boundaries.

The Staging migration for member-owned Giving History is separate and already applied as `20261216172750_giving_history_member_read_policy`. Guest records with NULL `user_id` remain outside personal Giving History.

Still required: sign-in/browser review of the public directory and guest giving journey; a real guest Sandbox payment; a member Sandbox payment; Pending, Completed, Failed, Reversed and retry checks; verification that a guest Pesapal callback returns to the standalone public donor shell; and confirmation that no guest transaction is shown as an account-linked donation.
