# Event Ticket Refunds — Payout Account Decision

**Decision date:** 26 December 2026 (Africa/Kampala)  
**Applies to:** BelieversMeet Event Ticket Refund V2  
**Status:** Recommended default adopted for design; provider funding/settlement mechanics must be verified against merchant statements and the applicable merchant agreement before live enablement.

## Decision

For refunds initiated and executed through Pesapal's `RefundRequest` API, the default refund disbursement credit account is the receiving church's **Pesapal merchant clearing account in the original payment currency**.

Do not switch the credit side to the church's bank or wallet merely because the original ticket payment was previously settled out of Pesapal. Refund accounting follows the actual channel that funds and disburses the refund, not the historical settlement status of the receipt.

Use the church's bank/wallet account only when the church itself makes a separate, directly evidenced reimbursement outside the Pesapal refund flow. That is a separate manual/offline reimbursement lane; it must not be represented as a Pesapal refund.

## Why this is the safest default

Pesapal's API 3.0 refund documentation says:

- A refund is returned to the card or mobile-money wallet used for the original payment.
- The API requires the original payment's `confirmation_code`.
- A response with status `200` means Pesapal accepted the request; it does **not** mean the money has moved. The merchant account must approve the refund before Pesapal pays it back.
- Only completed payments are eligible. Card refunds may be partial or full; mobile-money refunds are full-only. The refund is in the original currency and returns to the same card or wallet.

Source: https://developer.pesapal.com/api/refund/ (Pesapal API 3.0 Refund; documentation last updated 18 December 2026).

Pesapal's Uganda business FAQ says collected funds are held in a trust account until the merchant requests settlement to its bank account. Its merchant support documentation separately describes withdrawals/settlements to the merchant's nominated bank account. This supports keeping provider-collected funds and provider-executed refunds traceable through the merchant clearing account, rather than assuming every refund is a direct bank debit.

Sources:
- https://www.pesapal.com/ug/business/faqs
- https://www.pesapal.com/support/business-account/how-to-update-bank-account-details-on-your-merchant-account

## Posting and lifecycle rules

1. **Do not post on request acceptance.** A successful RefundRequest response is only an accepted request. Keep it pending until there is authoritative evidence that the merchant approved the refund and Pesapal actually returned the funds to the original payment instrument.
2. **Pesapal-funded refund:** credit the matching church/merchant/currency Pesapal clearing account. Reconcile the credit against Pesapal refund/merchant-statement evidence. The church's separate merchant account must remain isolated from other churches.
3. **Direct church reimbursement:** where the church separately pays the customer from a bank or wallet, credit that exact bank/wallet account only after independently verified payout evidence. Record this in the manual/offline reimbursement workflow, not as a completed Pesapal RefundRequest.
4. **No inferred bank debit or future-settlement offset.** Public Pesapal API documentation establishes the refund destination and merchant approval gate, but does not fully specify in every merchant configuration whether the funding debit is taken from an available Pesapal balance, a later settlement, or another merchant funding arrangement. Do not assume an automatic future-settlement offset or direct bank debit. Reconcile the actual merchant statement/settlement evidence and the church's merchant agreement.
5. **Currency:** the refund request and recipient refund are in the original payment currency. Keep clearing sub-ledgers separated by merchant account and currency. Never silently convert the refund to the church's functional currency or use a current FX rate to invent the provider cash movement.
6. **Fees and FX:** do not guess fee reversals, refund fees, conversion spreads, functional-currency basis, or realized FX gain/loss. Keep finalization blocked until the approved policy and actual provider evidence define these treatments.
7. **Revenue side remains separate:** whether the debit is deferred ticket revenue or a contra-ticket-revenue/refund account depends on whether the original revenue-recognition journal has posted. Preserve the original receipt and posted journals; never mutate them.
8. **Atomic finalization:** only after verified refund execution and all account, fee, FX, journal, actor-separation, admission and capacity checks succeed may the finalizer atomically post the distinct refund journal and revoke the exact ticket/release capacity. A failed gate leaves the ticket and capacity unchanged and routes the case to Finance reconciliation.

## Configuration contract for V2

The V2 mapping must resolve a required, active, postable refund funding account using the receiving church, Pesapal merchant account and original payment currency. The default semantic role is `pesapal_refund_clearing`; it may not fall back silently to a church-wide generic bank account.

For the Pesapal API lane:
- `refund_funding_channel = pesapal`
- `refund_funding_account = church + merchant + original currency Pesapal clearing account`
- `payout_evidence = independently verified Pesapal refund/merchant statement evidence`

For an approved direct reimbursement lane:
- `refund_funding_channel = direct_church_payout`
- `refund_funding_account = exact originating bank/wallet account`
- `payout_evidence = independently verified bank/wallet debit and customer payout evidence`

Missing or ambiguous mappings, unsupported currency, absent merchant linkage, missing proof of actual customer reimbursement, fee/FX ambiguity, closed periods, or missing original accounting evidence must fail closed.

## Explicit non-decisions

This recommendation does **not** decide:
- The exact contra-revenue/deferred-revenue debit for every recognition state.
- Whether any Pesapal refund fee is charged, returned or absorbed by the church.
- The FX rate source, rounding convention or realized FX treatment.
- The Finance approver/poster role matrix and amount limits.
- Whether partial-card refunds keep a ticket valid or revoke it; this remains a separate admission policy.
- The exact operational funding source used by every Pesapal merchant configuration. The real merchant statement and merchant agreement must settle that question before a live payout is posted.

## Release gate

This decision is design guidance for the current Draft PR only. It does not enable feature flags, make a Pesapal request, write to Supabase Staging or Production, deploy to Vercel, change merchant credentials, assign Finance roles, apply a migration or merge a pull request.
