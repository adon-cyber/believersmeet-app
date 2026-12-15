# BelieversMeet — Feature Catalogue and User Workflows

This catalogue describes the principal page/module families visible in the Staging source baseline. A page may exist without every role path, provider integration or browser test being complete.

## 1. Public website and discovery

**Main pages:** index.html, system-flow.html, public-church.html, directory.html, terms-of-use.html, privacy-notice.html, register-church.html, login.html, signup.html.

Capabilities:
- Explain BelieversMeet and how churches and individuals use it.
- Show approved churches through a controlled public directory.
- Present a church-owned public profile and published public content.
- Show public giving information only where the church has published relevant payment instructions.
- Let a visitor start a church application or member/guest account journey.

The approved directory and public giving surfaces use controlled database views/RPCs rather than treating every church table field as public. Public profile information must not expose private leader contact information or internal church records.

## 2. Authentication, profiles and membership

**Main pages:** signup.html, login.html, forgot-password.html, reset-password.html, change-password.html, join-church.html, register-church.html, church-status.html, profile.html, edit-profile.html, member-profile.html, public-profile.html, settings.html.

Capabilities:
- Member account creation, sign-in/out, password reset/change and session handling.
- Canonical member identity in Supabase Auth and the matching profile row.
- Church joining using the approved membership/join-code flow.
- Member profile and privacy-related settings.
- Church application status and Church Admin registration.

Staging account-security design keeps one email/one Auth account and applies a maximum of two refreshable Auth sessions per user. Ordinary member sign-up is intentionally distinct from Church Admin OTP verification.

## 3. Member feed and social connections

**Main pages:** feed.html, profile.html, member-profile.html, public-profile.html, chat.html, group-chat.html, groups.html.

Capabilities include posts, comments/reactions, member identity, direct/group conversations, church and member discovery, connection requests and group participation. A user's profile name/photo should resolve consistently whether the person participates as a member or as a church administrator.

A newer branch proposes replies that quote a specific message and additional profile/connection behavior; this work is in draft PR #32 and is not part of the Staging integration until reviewed and merged.

## 4. Church workspace and administration

**Main pages:** church-dashboard.html, admin.html, admin-bulletins.html, admin-counseling.html, admin-events.html, leadership-inbox.html, leadership-routing.html, accounting-team.html.

Capabilities:
- Church workspace overview and church-scoped administrative tools.
- Membership and join-request handling.
- Church details, public profile and church logo.
- Ministry/group assignment and role-aware visibility.
- Church content, programmes and public information management.
- Routed leadership and ministry requests with assignment and activity history.
- Assigned Finance Administrator and church accounting role administration.

The authenticated workspace menu is built from the signed-in user's profile and database permission checks. The Super Admin interface is a separate platform-governance surface and must retain its platform-administration responsibilities.

## 5. Super Admin and platform governance

**Main pages:** super-admin.html, admin.html; scripts include js/super-admin.js and js/super-admin-billing.js.

Platform governance capabilities represented in Staging include:
- Allowlist-verified platform administrator access.
- Church application queue and approval/rejection/request-for-changes actions.
- User/profile role governance through controlled RPCs.
- Platform announcements and church-targeted announcements.
- Violation reports/moderation and church/user oversight.
- Billing and subscription views, trial/period reporting and trial-extension workflow.
- Operational review and audit history.

Platform-wide authority must be derived from the private database allowlist and checked again by sensitive RPCs/API routes. A super_admin profile string is not by itself sufficient authority.

## 6. Events, registration, tickets and admission

**Main page:** events.html, with event-payment-success.html and church/admin workspace entry points.

Staging capabilities include:
- Event creation and management.
- Free and paid event pricing fields.
- RSVP/registration and member invitations.
- Attendee and coupon/pass information.
- Ticket reference lookup and admission check-in.
- Event accounting preflight and deferred-revenue handling.
- Church-scoped event management and registration permissions.

Individual member invitation functionality and church-to-church participation are different concepts. Event records can identify invited church IDs, and individual event invitations are supported by database routines. A church-level invitation inbox, acceptance/decline workflow and coordinated timezone-aware volunteer scheduling are the subject of draft PR #38; the associated new database structures were not present in the Staging database during the 15 December review. Do not assume an invited church has a fully operational participation workflow.

Paid ticket checkout is feature-gated to Preview and requires explicit checkout/accounting readiness flags. Supported ticket accounting currencies are narrower than the global ISO catalogue; the reviewed helper supports UGX and USD. Ticket fulfilment must wait for verified payment and accepted accounting outcome.

## 7. Giving and donor history

**Main pages:** giving.html, giving-history.html, payment-success.html, public-church.html.

Capabilities include:
- Donor entry and receiving-church selection.
- Church-specific giving categories/settings.
- Pesapal checkout and status verification.
- Pending, completed, failed, reversed and provider-review states.
- Donor-facing success/pending messaging and giving history.
- Public display of bank/mobile-money/Airtel details only where the church publishes them.

Recipient rules:
- If an authenticated donor is already affiliated with a church, that affiliation determines the recipient.
- If the donor is a guest or has no church affiliation, the donor can select an approved receiving church.
- The backend checks church approval and merchant setup; it does not trust an arbitrary browser-supplied destination.

A pending payment is not a failed payment. The known Pesapal Sandbox response HTTP 200 with provider status 500 and message Pending Payment is intentionally represented as pending. The donor should not create a duplicate payment while the same reference is being verified.

## 8. Accounting and budgeting

**Main pages:** accounting.html, accounting-team.html. Supporting scripts include accounting.js, accounting-admin-ui.js, accounting-journals.js, accounting-budgets.js, accounting-reports.js, accounting-reconciliation-v2.js, accounting-reconciliation-v4_2.js, accounting-exchange-rates.js, accounting-fx-valuation.js, accounting-financial-position.js and accounting-currency.js.

The Staging source contains:
- Church accounting setup, functional currency, fiscal year and timezone configuration.
- Chart of accounts, funds, departments and accounting periods.
- Double-entry journals and journal lines.
- Draft/submit/approve/post/reverse workflow and posting controls.
- Giving-category-to-ledger mapping and payment-source capture.
- Budget, budget lines, allocations and approval steps.
- Reconciliation, exchange-rate, financial-position and reporting screens.
- Currency catalogue and ISO minor-unit precision handling.
- Finance-role assignments and named permission keys.

Accounting reads are church-scoped through RLS. Journal and budget writes are routed through secured RPCs. Native-currency accounts, multi-currency journal posting, FX positions and period-end valuation need additional implementation and validation; they are not implied by the ISO currency catalogue.

## 9. Faith formation and church content

**Main pages:** sermons.html, programmes.html, prayer-wall.html, counseling.html, testimonies.html, gallery.html, documents.html, volunteer.html.

The Staging source includes:
- Sermons and media links, including YouTube search support.
- Sermon notes and personal reflections.
- Prayer requests, responses and support.
- Counseling appointment requests.
- Church programmes and activity.
- Testimonies and replies.
- Gallery images and important documents.
- Volunteer roster and volunteer sign-ups.
- Community needs and business directory listings.

Private prayer/counselling details and unpublished church documents are not public content. Access is expected to follow church, owner, assignment and publishing controls.

## 10. Notifications and communications

**Main components:** js/notifications.js, chat.html, group-chat.html, leadership-inbox.html, video-call.html and group-video-call.html.

The in-app notification system renders unread counts, recent notifications, mark-read/mark-all-read actions and realtime updates. Chat and call workflows use their own membership/invitation checks. Email and push delivery are separate provider/configuration concerns; an in-app database notification does not prove email or push delivery.

The sender-domain and SMTP configuration plan is documented in docs/AUTH_SECURITY_AND_EMAIL_DELIVERY.md. Provider account creation, domain DNS authentication, templates, delivery monitoring and mobile push credentials are operational dependencies, not merely UI features.

## 11. Video calling

**Main pages:** video-call.html and group-video-call.html; scripts js/video-call.js and js/group-video-call.js; Edge Functions agora-token and group-agora-token.

The browser uses authenticated invitations or sessions and asks the appropriate Edge Function for a short-lived token. Acceptance must test remote audio/video, camera/microphone permissions, leaving/ending, expiry and errors with separate users/devices. A video UI opening or local preview is not a complete acceptance test.

## 12. Retired or non-active areas

Singles Corner was deliberately disabled in Staging and removed from active navigation. Historical SQL and files may remain for traceability; their presence does not make the feature available. Do not restore the module or add it to navigation without a separate product decision.

## 13. Cross-module journey summary

| Journey | Primary sequence |
|---|---|
| New church | Public application → Church Admin OTP → application submission → Super Admin review → approval → church workspace and membership activation. |
| New member | Member sign-up → authenticated profile → join approved church with code → member workspace. |
| Donation | Select eligible receiving church → server validates donor/church/merchant → Pesapal order → IPN/status verification → ledger capture when eligible → giving history. |
| Paid event | Select ticket → accounting/release preflight → Pesapal order → verified payment → deferred-revenue accounting → ticket issue → check-in. |
| Finance operation | Finance role assignment → permission checks → accounting setup → journal/budget action through RPC → review/approval/posting → reports and audit trail. |
| Leadership request | Request/application → routing/assignment → leader inbox → action and status history → notification/archive. |
| Video call | Invitation/session → authorised token request → short-lived Agora token → remote RTC session → leave/end/expiry. |

Use the implementation status register before treating any journey as released or fully accepted.