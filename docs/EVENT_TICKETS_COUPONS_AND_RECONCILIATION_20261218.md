# Event Tickets, Coupons and Payment Reconciliation

**Updated:** 18 December 2026 (Africa/Kampala)  
**Repository:** `adon-cyber/believersmeet-app`  
**Implementation:** Draft PR #54 — `work/event-guest-manual-payment-20261217`  
**Release state:** Not merged; no Supabase migration applied; no Production change.

## Purpose

Keep admission evidence and financial evidence distinct while making the relationship between them visible. A free coupon proves eligibility for a zero-value admission. A completed paid-ticket transaction proves that money was received. An issued ticket and a check-in record prove separate operational steps. These measures must not be collapsed into one count.

## Admission paths

- **Free event coupon:** an event-scoped coupon is issued on a Free event, carries zero financial value, and is redeemed once through `event_ticket_check_in`. It creates no paid transaction or paid ticket order.
- **Paid member ticket:** a member order is linked to the real Auth/profile identity, a matching completed transaction, and an issued ticket. Check-in validates the event, church, amount, currency, merchant reference, order and transaction state.
- **Paid guest ticket:** a guest receives a private event-only identity; no Auth user or synthetic member profile is created. Check-in requires the issued guest ticket and independently approved manual payment evidence.

## Manual venue payment controls

Supported methods are cash, mobile money, bank transfer, cheque, POS/card and other. Payment evidence remains pending until an independently assigned Finance Approver approves or rejects it. A maker cannot approve or reject their own entry. Evidence fields are immutable, payment decisions are one-time, and audit history is append-only. Approval is the gate that completes the transaction and allows paid-ticket fulfilment. Pesapal verification and provider reversal remain separate.

The initial permission map is:
- Accountant and Finance Administrator: record manual payment evidence.
- Finance Administrator, Financial Approver and Treasurer: approve/reject another user's evidence.
- Accountant, Finance Administrator, Financial Approver, Financial Viewer and Treasurer: read authorised event payment reconciliation.

Database RPCs remain the authority; hiding a browser action is not a substitute for database authorization.

## Reconciliation contract

The `get_event_ticket_admission_summary` RPC reports separate measures:

| Measure | Meaning |
|---|---|
| Free coupons issued / redeemed / unused | Valid zero-value coupons and one-time free-coupon check-ins. Financial value is always zero. |
| Paid orders total / member / guest | Order population, independent of whether payment or ticket fulfilment is complete. |
| Paid orders completed | Orders whose payment state is completed and ticket state is issued. Completed member and guest counts are broken out separately. |
| Paid orders pending / failed / not issued | Unfinished or failed order states that should not be counted as issued admissions. |
| Completed transactions by method and currency | Completed `event_ticket` transactions joined to their event's ticket orders, grouped without converting source currencies. |
| Member / guest / free-coupon check-ins | One-time admission scans, separated by admission type. |
| Awaiting manual approval | Payment evidence awaiting an independent Finance Approver decision. |
| Accounting review | Event-ticket source events that require financial investigation. |

The Events UI displays completed payments beside issued tickets and orders not yet issued. A difference is an investigation signal, not an instruction to silently change the transaction, ticket or check-in record. Free coupons are deliberately excluded from paid transaction totals.

## Runtime acceptance

The disposable PostgreSQL 17 contract checks:
1. A member paid ticket checks in only against a completed transaction, issued order and approved manual payment evidence.
2. A guest paid ticket checks in into the private guest ledger without creating a member profile.
3. A Free-event coupon is redeemed exactly once; a repeat scan returns `already_checked_in`.
4. Two issued free coupons with one redemption report issued = 2, redeemed = 1, unused = 1 and financial value = 0.
5. A mixed paid-event fixture reports completed issued member/guest orders separately from a pending not-issued order, two completed payment transactions by method/currency, both paid check-in types, one pending approval and one accounting-review item.
6. Free coupons do not create paid event orders or completed transactions.

The fixture uses a disposable database and narrow authorization stubs; it is not a production-equivalent recreation of the complete Supabase security model. Browser acceptance with real member, guest, Event Manager and Finance-role accounts is still required.

## Release and safety boundary

- PR #54 is Draft and unmerged.
- The migration is a source candidate only; it has not been applied to BelieversMeet-Staging or Production.
- The current work branch is intentionally ignored by Vercel's Ignore Build Step. No deployment bypass or branch promotion is used.
- Browser acceptance requires an eligible Preview for the exact integrated commit. The general Preview deployment is currently behind this feature source.
- Production remains untouched.
- Manual refund/reversal is not included and requires a separately reviewed workflow.
