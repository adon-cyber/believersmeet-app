# Public and Guest Church Giving Journey

**Source baseline:** canonical Staging commit `c56312f9340277c75a2ca2aa6114f67e72340f8e`  
**UX clarification branch:** `work/public-guest-giving-clarity-20261215`  
**Status:** Draft source/UI improvement; no database or payment configuration changes.

## How a public guest can donate

1. A visitor opens an approved church's public profile.
2. The visitor selects the online giving action. The public profile routes to `giving.html?church_id=<church UUID>`.
3. The shared Giving page preselects that church. The visitor confirms the receiving church, currency, category and amount.
4. The visitor enters donor name, email, phone and country. No BelieversMeet account or sign-in is required.
5. The browser sends the checkout request to `/api/pesapal-checkout`. When no bearer token is supplied, the API treats the visitor as a guest, validates the selected church is approved and has Pesapal credentials configured, and writes a pending transaction with `user_id = NULL`.
6. The visitor completes payment on Pesapal. BelieversMeet verifies the provider result server-side. A browser redirect by itself is not proof of successful payment.

## Other entry routes

- The homepage Giving entry opens the standalone public Giving experience without preselecting a church. The visitor must choose an approved receiving church.
- Signed-in members with a church association are directed to their own church by the server, even if the browser submits a different church ID.
- Signed-in users without a church association can choose an approved receiving church.
- Platform Super Admin selection behavior remains unchanged.

## Online checkout versus direct giving

The public church profile may show two distinct ways to give:

- **Secure online giving:** the donor is sent to the shared Giving page and then Pesapal. The API creates and verifies a transaction.
- **Direct transfer:** the donor uses bank or mobile-money details published by the church. This is not a Pesapal checkout and does not create the same server-verified Pesapal payment flow.

The UI clarification labels these routes separately so a visitor can understand whether they are starting an online payment or following the church's own transfer instructions.

## Guest records and giving history

Guest checkout stores the donor's contact details with the transaction but does not attach an Auth user ID. Consequently, the gift is not shown in a signed-in account's My Giving History. A donor who needs account-linked history should sign in before making the donation.

The guest-facing copy now discloses this before the donor proceeds. It does not promise that an email receipt is sent; the email is a payer detail supplied during checkout.

## Eligibility and payment constraints

- The destination must be an approved church in the public church directory.
- The church must have completed Pesapal setup; otherwise the API rejects online checkout. The public church profile should make this prerequisite clear before a visitor starts entering donor details.
- The current online giving API accepts UGX and USD and validates amount precision, donor contact fields and allowed payer country.
- The currently accepted payer-country codes are UG, US, GB, CA, AU, DE, FR, NL, IE, ZA, KE, TZ, RW, NG and GH. The phone calling-code selector and payer-country dropdown are aligned to this supported set.
- Guest payments remain pending until the server verifies Pesapal status.
- Pending or review-required payments must not prompt the donor to pay again.
- No payment provider credentials are exposed to the browser.

## UX clarification in this draft

- The public church button explains that no account is required and the church will be preselected.
- The Receiving Church field is named as the beneficiary, with a note explaining when a public-profile church was preselected.
- The general homepage Giving entry explicitly opens the public donor route.
- Guest checkout explains that guest gifts are not linked to My Giving History.
- Phone calling-code selection is distinguished from the country/region payer field.
- Direct transfer instructions are explicitly distinguished from Pesapal checkout.
- Guest return from Pesapal is shown using the standalone public donor shell.
- The shared workspace navigation is suppressed while the Giving page resolves authentication. Public visitors never see the member sidebar; the workspace shell is revealed only for signed-in members using the general Giving route.

## Release boundary

This branch changes only presentation, client-side explanatory logic, static regression tests and this documentation. It does not change payment API behavior, Pesapal merchant setup, Supabase policies, database schema, migration history, feature flags, or Production. Preview/manual acceptance remains required before merge.
