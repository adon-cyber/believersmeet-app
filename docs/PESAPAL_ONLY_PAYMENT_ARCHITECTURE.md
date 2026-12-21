# BelieversMeet — Pesapal-only payment architecture

## Policy

Pesapal is the sole online payment service provider for BelieversMeet. New online payment products must use Pesapal rather than introducing another gateway. Cash, bank transfer, and other offline/manual payment paths may remain available where the product workflow supports recorded payment and authorised review.

A single provider does not mean a single merchant or a single settlement destination:

- BelieversMeet subscription revenue uses the platform's Pesapal merchant account.
- Church donations and church event-ticket revenue use the receiving church's own Pesapal merchant account, preserving direct merchant ownership and church-level reconciliation.
- Do not route church funds through the platform merchant, create pooled balances, or promise split settlement unless Pesapal has confirmed an approved marketplace/split-settlement arrangement in writing and the legal, KYC, accounting, refund, and payout model has been separately approved.

## Currency gates

The current subscription schema accepts UGX, KES, TZS, and USD. The Staging price catalogue has only UGX enabled and priced (UGX 30,000 monthly base fee plus UGX 150 per additional active member). KES, TZS, and USD remain unpriced and disabled in the shared Staging database. The reviewed feature branch seeds the product-approved starting prices below but keeps those currencies disabled; their presence in a database constraint or a disabled price row is not approval to charge in those currencies.

Approved starting subscription prices (monthly; first 100 active members included):
- Uganda: UGX 30,000 base + UGX 150 per additional active member.
- Kenya: KES 1,500 base + KES 3 per additional active member.
- Tanzania: TZS 40,000 base + TZS 150 per additional active member.
- International: USD 9.99 base + USD 0.05 per additional active member.

All markets retain a 60-day free trial and 20% annual discount. KES, TZS and USD remain gated until the platform Pesapal merchant's API 3/live acceptance, payment methods and settlement arrangements are confirmed in writing and recorded through the Super Admin control.

The Super Admin pricing controls are delivered through `20261220210000_super_admin_subscription_price_catalog_controls.sql`. They use Super Admin-only RPCs, a private before/after audit ledger, ISO-catalogue minor-unit validation, and a database constraint that prevents non-UGX activation without complete Pesapal confirmation metadata. New church approvals snapshot the enabled currency, base fee, 100-member allowance, additional-member fee and pricing version. Subscription price snapshots are immutable on later updates/re-approval; renewal invoices and the Church Admin estimate use that same saved snapshot rather than the live catalogue. Future catalogue prices affect future approvals only. This migration is feature-branch only and must be separately approved before Staging application.

Church registration now maps only the explicitly supported country codes UG → UGX, KE → KES and TZ → TZS. The “Other country” option no longer silently assigns USD: it leaves the currency unset and blocks submission until a verified country-to-currency mapping has been configured. The approved USD price is a price point, not a blanket authorisation to charge every other country. Add a country only after the platform Pesapal merchant's API 3/live country availability, payment methods and settlement currency have been verified and the mapping has been tested end to end.

Before enabling a subscription currency:
1. Obtain an explicit local monthly base price and additional-member price approved by the product owner.
2. Verify API 3.0 acceptance for the actual platform merchant account, including available payment methods, settlement currency, and country-specific restrictions.
3. Confirm ISO 4217 minor-unit precision and carry it consistently into price display, invoice snapshots, Pesapal order submission, verification, and finance reporting.
4. Verify country/currency validation, registration and approval RPCs, invoice generation, annual billing, 20% annual discount, retries, IPNs, and settlement reconciliation in Staging.

RWF and ZMW are not launch currencies yet. Do not add or enable them until Pesapal has confirmed support for the platform merchant account and the corresponding local settlement and payment-method arrangements.

## Subscription billing terms

Church Admins may select 1, 2, 3, 6 or 12 months for the next automatically issued subscription invoice. Invoice totals are calculated from the immutable subscription monthly fee snapshot multiplied by the selected number of months and the active-member count. The existing 20% discount applies only to the 12-month annual term; the 2-, 3- and 6-month terms do not receive an additional term discount.

Saving a term changes only the next-cycle preference. It must not create an invoice, initiate Pesapal checkout, or charge a church. An issued invoice stores the exact term and billing-period start/end dates; checkout and settlement continue to use that invoice as the authoritative amount, currency and entitlement period. Outstanding invoices must be resolved before the next-cycle term can be changed. The multi-month migration is feature-branch only and requires separate Staging approval before deployment.

## Shared Pesapal API foundation

The first implementation slice extracts provider-neutral API transport primitives into `lib/pesapal-api-client.js`: official Sandbox/Live base URL selection, timeout-bounded JSON requests that include response-body reading, and API success-envelope validation. The subscription library consumes the shared transport. Donation checkout, donation verification/IPN, event-ticket checkout/verification, and the subscription library now use the same canonical Sandbox/Live API base URL resolver.

The donation and event-ticket adapters still retain their product-specific authentication/request transport code, merchant credentials, callback/IPN ownership, and accounting decisions. Those remaining provider calls should be migrated incrementally with regression coverage, without changing merchant identity or settlement destination.

## Release boundaries

- Work on a dedicated feature branch and use Vercel Preview plus Supabase Staging only.
- Do not apply currency-enabling database changes until prices and merchant support are approved.
- Do not alter Production credentials, database objects, or deployment settings as part of this work.
- Keep existing payment idempotency, amount/currency/reference verification, IPN retry behavior, maker-checker/accounting controls, and church/platform merchant separation intact.
- Update user-facing payment descriptions, Terms, Privacy Notice, and operational guidance only when the corresponding functionality is actually enabled and accepted.
