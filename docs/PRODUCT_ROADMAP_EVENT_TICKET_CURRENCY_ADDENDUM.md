# Product Roadmap Addendum — Event Ticket Native Multi-Currency

**Date:** 22 December 2026  
**Status:** Staging migration applied; feature release remains Draft pending Preview/browser acceptance  
**Preview integration:** `work/events-drafts-preview-integration-20261223`

## Direction

Allow each church to publish an event and set its own ticket currency, independently of the church's BelieversMeet subscription currency. Reuse the current Accounting ISO catalogue, church currency enablement, approved FX selection and functional-currency accounting. Preserve the event's published price and each ticket order's immutable amount/currency/ISO precision snapshot.

## Delivery

- Keep event currency selection scoped to currencies enabled in that church's Accounting settings.
- Add a private Save Draft workflow so authorised church administrators can create partially completed event drafts, reopen/edit them, delete them, and publish only after the existing event validation passes. Drafts live outside public.events and cannot be discovered by attendees or used for registrations, ticket orders or checkout.
- Remove the event checkout's fixed UGX/USD-only source-currency restriction; keep functional ledger currency policy and accounting readiness unchanged.
- Add a private per-church Pesapal currency capability, verified by Super Admin against the receiving church's own merchant and recorded with written evidence reference and audit reason.
- Check the capability server-side before transaction attachment, Pesapal authentication or submission. Fail closed if missing, disabled, stale or inaccessible.
- Keep church-owned event merchant settlement separate from the platform-owned subscription merchant.
- Retain approved manual/offline venue payment workflows for supported events when online provider currency is not enabled.
- Update Terms of Use, How It Works and BelieversMeet AI Help so users understand per-event currency and the separate merchant gate.

## Acceptance gates

1. PostgreSQL 17 migration/runtime contract: two-church isolation, audited enable/disable, RLS/ACLs, Admin-only mutations and service-role-only checkout check.
2. Static, JavaScript syntax and PostgreSQL 17 draft-lifecycle tests on the exact branch head, including private storage, two-church isolation, incomplete draft preservation after failed publication, successful publish and cleanup.
3. Fresh Preview browser checks for Save Draft, My Drafts, edit, delete and publish; verify drafts are not visible in attendee listings and cannot be checked out.
4. Fresh Preview browser checks for event creation, native price display, precision by ISO currency, blocked and verified checkout, manual/offline approval, paid ticket issuance and check-in.
5. Verify the existing Staging migration ledger entries `20261222092730` (event Pesapal currency capability) and `20261222091102` (private event drafts). Do not replay either migration. No merchant currency is enabled by this work.
6. Keep Production unchanged. Event merchant currency enablement remains a separate audited Super Admin decision requiring written confirmation for the specific church-owned Pesapal merchant.

No event merchant currency is enabled by this addendum. Drafts remain private until the church administrator explicitly publishes them. No Production database change, live Pesapal transaction or Production deployment is authorised by this Preview integration.