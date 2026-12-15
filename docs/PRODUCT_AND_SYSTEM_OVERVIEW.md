# BelieversMeet — Product and System Overview

**As at:** 15 December 2026  
**Product baseline:** Staging source commit c56312f9340277c75a2ca2aa6114f67e72340f8e.

## 1. Product purpose

BelieversMeet is a church-centred digital community and operations platform. It is designed to help churches present a public identity, connect with members and visitors, organise faith and community activities, communicate with congregations, host events, receive giving, coordinate people and manage church administration and finances.

The product has two connected sides:

- **Community and ministry:** public church discovery, member profiles, posts, connections, direct and group conversations, prayer, sermons, testimonies, groups, events, volunteer activity and video calling.
- **Church operations and stewardship:** church registration and approval, member onboarding, church identity, programmes and media, event management, giving administration, leadership routing, finance permissions, accounting, budgets, subscriptions and platform governance.

The platform is multi-tenant. A single BelieversMeet deployment serves multiple churches, while church-specific content, membership, administration and financial records remain scoped to the appropriate church and authorised roles.

## 2. Main actors

| Actor | Responsibilities | Access boundary |
|---|---|---|
| Guest / visitor | Browses public information, starts a church application and may make a permitted public donation. | Public pages and server-validated public operations only. |
| Member | Maintains an account, joins a church, connects with others, participates in community features, registers for events and gives. | Own account plus records allowed by membership, relationship and feature policies. |
| Church Admin | Represents and administers a church workspace and manages church content and membership operations. | One church, subject to server/database authorisation. |
| Church ministry leader | Manages assigned ministry work, responds to routed requests and participates in groups and activities. | Assigned church/department or request scope. |
| Finance-role holder | Performs finance tasks such as reading accounts, preparing journals or managing budgets according to assigned permissions. | Fine-grained church-scoped financial permissions. |
| Pastor / Deacon / designated leader | Receives and acts on church requests routed by the leadership workflow. | Assigned request and church role; public visibility is separate from private contact details. |
| Platform Super Admin | Oversees platform-wide church applications, user/role governance, moderation, subscriptions and operations. | Platform allowlist and privileged database/API checks. |
| External provider | Pesapal processes payments; Agora supplies RTC infrastructure; YouTube supplies search results. | Provider credentials remain server-side and provider operations are validated by the application. |

A Church Admin and a platform Super Admin are different authorities. A Church Admin is attached to a church and manages that church within delegated permissions. A platform Super Admin is separately allowlisted for platform-wide actions.

## 3. Church and member lifecycle

### Church registration

1. A visitor opens the public church registration page and enters church details and the first Church Admin account details.
2. The email address is normalised and checked against the existing Supabase Auth account. A duplicate account is directed to sign-in, password recovery or verification rather than silently creating a second identity.
3. Church Admin email ownership is verified using a one-time six-digit OTP. The app link opens the verification page; the OTP is the proof of email ownership.
4. Once the authenticated application is submitted, it enters the Super Admin review process. Private supporting documents may be attached.
5. Super Admin reviews the application, requests changes, rejects it or approves it. Approved status permits the next church activation and join-code workflow.
6. The church's public identity is church-owned. The church logo/name is used in the church workspace and church-branded materials; the public homepage retains the BelieversMeet platform identity.

The exact state of an individual church application is held in the database. A registration screen does not mean an application has been approved.

### Member registration and church joining

Ordinary member sign-up uses the member signup path and join-code model. The Staging account-security design intentionally does not require ordinary members to receive a confirmation email. A member's Supabase Auth UUID is the canonical identity and links to the matching profiles row. A join code is an entry control, not an alternative to authenticated membership checks.

### Church subscription lifecycle

The working commercial rules are a 60-day trial, followed by member-count pricing: UGX 30,000 per month for up to 100 active members, then UGX 150 per additional active member. A 20% annual discount has been proposed for annual billing. Registration and billing code is designed around approved pricing/currency data rather than trusting a browser-submitted price.

These figures describe the working product agreement, not proof that every invoice, recurring charge, annual discount and provider collection process is fully automated or active in Production. Current tariff records and billing configuration must be checked in the target environment before quoting a church.

## 4. Product areas

### Public experience
- Homepage, product/how-it-works information and legal pages.
- Approved Public Church directory and individual church pages.
- Church-owned public identity, published programmes, events/activity, leadership information and giving instructions.
- Church registration, member sign-up, login and account recovery.

### Member experience
- Member feed and profile management.
- Church discovery, joining and cross-church connections.
- Direct and group chat, notifications and video-call entry points.
- Prayer, reflections, sermons, sermon notes, testimonies, groups and community activity.
- Events, registrations, tickets/passes and volunteer opportunities.
- Giving and giving history.
- Documents, gallery, programmes and church content.

### Church workspace
- Church dashboard and administrative workspace.
- Membership and join-request administration.
- Church profile, logo and public information.
- Events, registration, invitations, coupons/passes and admission workflows.
- Giving configuration and church-finance visibility.
- Groups, ministry assignments, volunteer roster and leadership/request workflows.
- Accounting workspace and assigned finance-role administration.

### Platform governance
- Church application review and approval.
- User and role governance.
- Announcements and moderation/violation reports.
- Church subscription and trial oversight, reporting and trial-extension workflow.
- Platform-level auditability and operational review.

## 5. Design and identity principles

- BelieversMeet is the platform brand. A church's approved logo and identity should lead within that church's authenticated workspace and appear on appropriate church-owned receipts and event passes.
- When a church logo is absent or unusable, the interface falls back to church initials rather than a broken image.
- Public platform entry pages retain the BelieversMeet logo.
- Authenticated workspaces share a header and expandable sidebar. On narrow screens, the sidebar becomes a slide-out drawer.
- The visual direction is a clean white/light-grey workspace with BelieversMeet blue and indigo accents.
- UI visibility is convenience only; permission checks belong in server-side code and the database.

## 6. Commercial and financial principles

- Churches are billed as organisations, using active member count as the working size measure.
- Giving belongs to a receiving church and a donor. An affiliated member's church is the default/authoritative recipient; a guest or member without an affiliation may choose an approved public church, subject to server verification.
- A church's own Pesapal merchant setup is used for that church's payments.
- Accounting is intended to make financial operations auditable through accounts, funds, departments, accounting periods, double-entry journals, review/approval/posting, reversals, budgets and reports.
- A completed payment and an issued event ticket are not the same state. Ticket issuance is held until the required accounting outcome is accepted.
- Currency support requires approved currency metadata, a compatible provider account and a supported accounting routine. ISO catalogue availability alone does not prove provider/accounting support.

## 7. System boundaries

BelieversMeet integrates with Supabase Auth, PostgreSQL, Storage, Pesapal, Agora and YouTube; it does not replace those services. The application determines who may initiate an operation, validates church/user ownership and interprets provider responses before updating business state.

The current Production website is older than the documented Staging baseline. Some enhancements exist only in draft branches or Preview deployments; see [Implementation status and roadmap](IMPLEMENTATION_STATUS_AND_ROADMAP.md).