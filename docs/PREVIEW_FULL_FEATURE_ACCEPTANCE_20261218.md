# BelieversMeet integrated Preview acceptance candidate — 18 December 2026

## Included work

This isolated Preview candidate combines the exact reviewed sources for:
- P1 visitor management and attendance recovery (PR #47).
- P2.1 adult, non-clinical Pastoral Care foundation (PR #48).
- P5.1 conservative installable PWA/offline shell (PR #49).
- P5.2 idempotent first-time attendance sync and private operation receipts (PR #50).
- P5.3 opt-in IndexedDB attendance queue (PR #51).
- Member signup OTP church-code recovery (PR #52) and guest/member event ticket/manual payment reconciliation (PR #54), already present in the base commit.

## Integration choices

- Attendance HTML and JavaScript use the final P5.3 stacked PR head so the offline queue is integrated with the attendance workspace.
- Shared workspace navigation uses the PR #48 head, including role-gated Pastoral Care links.
- Product roadmap files from the individual feature branches are not overwritten; this addendum preserves their separate review records.
- PR #50's Staging migration version 20261217164838 is recorded as applied on BelieversMeet-Staging. The private receipt table was empty after application in the recorded check.
- P1 candidate migrations and the Pastoral Care migration remain subject to separate Staging schema/provenance review and explicit rollout approval. This Preview source integration does not apply database migrations.
- Pastoral Care intake must remain disabled until trusted retention scheduler attestation and a fresh purge heartbeat are configured and verified. This source package does not install that scheduler.
- The P5.3 queue remains opt-in and default-off. Enable only for controlled browser acceptance with the documented query flag; it is not an authorization boundary.

## Required acceptance

1. Member signup: one-time church-code entry, email OTP, same-tab reload, email verification return, failed link retry and successful linking.
2. Attendance online: timezone boundaries, member/manual check-in, QR check-in, session closure/cancellation, reporting and audit boundaries.
3. Visitor management: public consent intake, church scoping, assignment, return visit, member linking, retention health and stale scheduler fail-closed behavior.
4. Offline attendance: opt-in, first manual mark saved locally, reload/restart, duplicate target lock, two-tab lease, account switching, quota/storage failure and discard behavior.
5. Reconnection: same operation ID and payload replay, online sync, server-side reauthorization, success/conflict/rejection recovery and attendance/audit/receipt counts.
6. Pastoral Care: member consent, request/status, same-church Pastor routing and assignment-only access; verify intake is blocked while retention prerequisites are unhealthy.
7. Events: free coupon single-use, member/guest paid admissions, manual payment maker-checker, check-in and completed transaction/order reconciliation.
8. Responsive access: desktop and mobile layouts, shared navigation and role visibility.

## Release constraints

- This branch is an isolated Preview candidate, not the general Preview alias.
- No merge to Git staging, Production deployment, Production database change, real payment or real attendee/case writes are authorized by this source integration.
- Browser/mobile acceptance, live Staging dependency checks and any separately approved database/Edge Function/scheduler rollout remain release gates.
