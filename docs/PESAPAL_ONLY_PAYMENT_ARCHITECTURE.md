# BelieversMeet — Pesapal-only payment architecture

## Policy

Pesapal is the sole online payment service provider for BelieversMeet. New online payment products must use Pesapal rather than introducing another gateway. Cash, bank transfer, and other offline/manual payment paths may remain available where the product workflow supports recorded payment and authorised review.

A single provider does not mean a single merchant or a single settlement destination:

- BelieversMeet subscription revenue uses the platform's Pesapal merchant account.
- Church donations and church event-ticket revenue use the receiving church's own Pesapal merchant account, preserving direct merchant ownership and church-level reconciliation.
- Do not route church funds through the platform merchant, create pooled balances, or promise split settlement unless Pesapal has confirmed an approved marketplace/split-settlement arrangement in writing and the legal, KYC, accounting, refund, and payout model has been separately approved.

## Currency gates

The subscription catalogue is versioned and stores the commercial price used by each approved church. The current BelieversMeet-Staging catalogue, read-only verified on 21 December 2026, is:

| Currency | Monthly base | Each additional active member | New approvals |
| --- | ---: | ---: | --- |
| UGX | 30,000 | 150 | Enabled |
| KES | 1,500 | 3 | Disabled |
| TZS | 40,000 | 150 | Disabled |
| USD | 9.99 | 0.05 | Disabled |

The first 100 active members are included in the base fee. All markets retain the 60-day introductory trial and the 20% discount for the 12-month term only. Two-, three- and six-month terms use the saved monthly price multiplied by the selected term length, without an additional discount.

Migration `20261220210000_super_admin_subscription_price_catalog_controls.sql` has been applied to BelieversMeet-Staging as version `20261220210000`. It provides Super Admin-only pricing RPCs, a private before/after audit ledger, ISO minor-unit validation, provider-confirmation metadata and immutable subscription price snapshots. The multi-month billing migration `20261221094117_subscription_multi_month_billing_terms.sql` is also applied to Staging. These migrations must not be replayed.

Only UGX is currently enabled for new church approvals. KES, TZS and USD are priced in the Staging catalogue but remain disabled. The non-UGX enablement control records the platform merchant confirmation reference, actor and timestamp; the reference is an audit record of a human verification and is not itself proof that Pesapal has enabled a currency. Do not enable a regional currency until the actual platform-owned merchant's API 3/live account, payment methods, supported payer countries and settlement path have been confirmed in writing.

Church registration maps the currently configured markets explicitly: Uganda (UG) → UGX, Kenya (KE) → KES and Tanzania (TZ) → TZS. The “Other country” route remains blocked. USD is a price point only; it is not a catch-all currency for every other country. A new country requires an explicit product decision, provider confirmation, country/currency mapping, local settlement review and end-to-end acceptance before it can be offered.

**Database enforcement gap being closed:** the existing Staging `churches_country_currency_match_check` still permits an otherwise-valid two-letter country code to be paired with USD. The registration page blocks this route, but direct database/RPC writes could bypass that client-side restriction. The feature branch `work/subscription-country-currency-guard-20261221` adds forward migration `20261221170000_subscription_country_currency_enforcement.sql`, which replaces the catch-all with only UG/UGX, KE/KES and TZ/TZS, allows a country-less legacy row only with UGX, and adds a private SECURITY INVOKER trigger for clear validation errors. A Staging read-only audit found four existing church rows: one legacy null-country/UGX row and three UG/UGX rows, with no country/currency mismatches. The migration is source-only and has not been applied.

Pesapal API 3.0's SubmitOrderRequest accepts an ISO currency code and its transaction-status response reports the currency actually paid. That API contract does not prove that a particular merchant account is enabled for every currency, payment method or settlement route. KES, TZS and USD therefore remain gated until the platform merchant's own API 3/live configuration and settlement arrangements have been confirmed. No exchange-rate-based subscription prices are generated.

Before enabling a subscription currency:
1. Obtain explicit product approval for the local monthly base and additional-member prices.
2. Verify API 3.0 acceptance for the actual BelieversMeet platform merchant, including payer country, available payment methods, settlement currency and country-specific restrictions.
3. Record the confirmation reference through the protected Super Admin control only after verification.
4. Validate the currency's ISO minor-unit precision through price display, subscription snapshots, invoice generation, Pesapal submission and verification, and finance reconciliation.
5. Run Staging acceptance for registration, approval, the 60-day trial, monthly and annual billing, all supported multi-month terms, retries, IPNs, callback return, verified settlement and reconciliation.

RWF and ZMW are not subscription catalogue currencies. Do not add or enable them until the platform merchant's API 3/live support, local payment methods and settlement arrangements are confirmed and separately approved.

## Subscription billing terms

Church Admins may select 1, 2, 3, 6 or 12 months for the next automatically issued subscription invoice. Invoice totals are calculated from the immutable subscription monthly fee snapshot multiplied by the selected number of months and the active-member count. The existing 20% discount applies only to the 12-month annual term; the 2-, 3- and 6-month terms do not receive an additional term discount.

Saving a term changes only the next-cycle preference. It must not create an invoice, initiate Pesapal checkout, or charge a church. An issued invoice stores the exact term and billing-period start/end dates; checkout and settlement continue to use that invoice as the authoritative amount, currency and entitlement period. Outstanding invoices must be resolved before the next-cycle term can be changed. The multi-month migration has already been applied to BelieversMeet-Staging as version `20261221094117`; do not replay it.

## Shared Pesapal API foundation

The first implementation slice extracts provider-neutral API transport primitives into `lib/pesapal-api-client.js`: official Sandbox/Live base URL selection, timeout-bounded JSON requests that include response-body reading, and API success-envelope validation. The subscription library consumes the shared transport. Donation checkout, donation verification/IPN, event-ticket checkout/verification, and the subscription library now use the same canonical Sandbox/Live API base URL resolver.

The donation and event-ticket adapters still retain their product-specific authentication/request transport code, merchant credentials, callback/IPN ownership, and accounting decisions. Those remaining provider calls should be migrated incrementally with regression coverage, without changing merchant identity or settlement destination.

## Release boundaries

- Work on a dedicated feature branch and use Vercel Preview plus Supabase Staging only.
- Do not apply currency-enabling database changes until prices and merchant support are approved.
- Do not alter Production credentials, database objects, or deployment settings as part of this work.
- Keep existing payment idempotency, amount/currency/reference verification, IPN retry behavior, maker-checker/accounting controls, and church/platform merchant separation intact.
- Update user-facing payment descriptions, Terms, Privacy Notice, and operational guidance only when the corresponding functionality is actually enabled and accepted.
