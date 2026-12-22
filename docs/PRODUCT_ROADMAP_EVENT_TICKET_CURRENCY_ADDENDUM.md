# Product Roadmap Addendum — Event Ticket Native Multi-Currency

**Date:** 22 December 2026  
**Status:** Staging migration applied; feature release remains Draft pending Preview/browser acceptance  
**Branch:** `work/events-native-multicurrency-20261222`

## Direction

Allow each church to publish an event and set its own ticket currency, independently of the church's BelieversMeet subscription currency. Reuse the current Accounting ISO catalogue, church currency enablement, approved FX selection and functional-currency accounting. Preserve the event's published price and each ticket order's immutable amount/currency/ISO precision snapshot.

## Delivery

- Keep event currency selection scoped to currencies enabled in that church's Accounting settings.
- Remove the event checkout's fixed UGX/USD-only source-currency restriction; keep functional ledger currency policy and accounting readiness unchanged.
- Add a private per-church Pesapal currency capability, verified by Super Admin against the receiving church's own merchant and recorded with written evidence reference and audit reason.
- Check the capability server-side before transaction attachment, Pesapal authentication or submission. Fail closed if missing, disabled, stale or inaccessible.
- Keep church-owned event merchant settlement separate from the platform-owned subscription merchant.
- Retain approved manual/offline venue payment workflows for supported events when online provider currency is not enabled.
- Update Terms of Use, How It Works and BelieversMeet AI Help so users understand per-event currency and the separate merchant gate.

## Acceptance gates

1. PostgreSQL 17 migration/runtime contract: two-church isolation, audited enable/disable, RLS/ACLs, Admin-only mutations and service-role-only checkout check.
2. Static and JavaScript syntax/regression checks on the exact branch head.
3. Fresh Preview browser checks for event creation, native price display, precision by ISO currency, blocked and verified checkout, manual/offline approval, paid ticket issuance and check-in.
4. Staging schema/trigger/grant/migration preflight and completed encrypted backup restore drill.
5. Staging migration `20261222092730_event_ticket_pesapal_currency_capabilities.sql` was applied on 22 December 2026 after explicit approval. The repository migration filename matches the Staging ledger; no church merchant currency was enabled.

No event merchant currency was enabled by the Staging migration. No live Pesapal transaction or Production deployment has been performed. Keep the PR Draft until remaining CI and authenticated Preview browser acceptance are complete.
