# BelieversMeet — Admin Panel UI and Whole-Application Functionality-Overlap Audit

**Audit date:** 6 December 2026  
**Repository:** adon-cyber/believersmeet-app  
**Review branch:** work/admin-panel-ui-overlap-audit-20261206  
**Baseline:** 9e22a7d7cbdabf82dfad0acc50d09fa0d454cdd3  
**Status:** Audit only. No implementation is approved by this document.

---

## 1. Executive summary

The repository contains several dedicated feature pages, but the Admin Console has grown into a multi-feature operations workspace that overlaps with the standalone Church Dashboard and feature-specific pages. Some overlap is a genuine duplicate implementation; some screens are complementary because they serve different actors or expose different data; some code is legacy or partially wired. The distinction matters: consolidating user interfaces must not collapse permission boundaries, remove capabilities, or broaden access to private data.

The source supports this target architecture, subject to the blockers and parity checks in this report:

1. **Admin Panel:** a lean church administration overview, summary dashboard and task launcher.
2. **Church Dashboard:** the canonical home for church-scoped profile, location, programme, member and church-setting operations.
3. **Dedicated feature pages:** own their member-facing journeys and their feature-specific authorised admin workflows.
4. **Super Admin:** retains platform-wide user/role controls, church approvals, moderation, platform announcements, subscription reporting, billing and trial extensions.

### Priority findings

| Priority | Finding | Required response |
|---|---|---|
| P0 | Staging has a pricing-aware ten-argument create_event_secure function matching events.html, plus validated Free/Paid pricing constraints. However, the recorded migration history omits the relevant event-creation, invitation and ticket migration versions, while the tracked 20261128150000 candidate defines a seven-argument function. The deployed implementation's migration provenance is unresolved. | Reconcile the live function, pricing constraints and related event objects to an authoritative tracked migration chain. Do not replay the seven-argument candidate or change Staging until the source-of-truth plan is reviewed and approved. |
| P1 | admin.html and church-dashboard.html both implement church profile, programmes, members and location functions. | Make Church Dashboard canonical only after feature parity and permission tests. Admin becomes a launcher. |
| P1 | Pesapal settings appear in both Admin and Church Dashboard. | Keep one settings surface while retaining test connection, IPN/callback diagnostics, pending-payment protection, server-side secret handling and authorization. |
| P1 | Global user/role management appears in Admin and Super Admin. | Move global controls to Super Admin; keep church-level member/role management scoped to the church. |
| P1 | The legacy Schedule New Event form in admin.html directly inserts only title, date, church and creator; pricing_type is NOT NULL with no default, and authenticated clients have no direct events INSERT privilege in Staging. | Do not grant direct table INSERT to revive this form. Redirect it to the canonical events.html creation workflow or retire it after link/feature-parity review. |
| P1 | Event attendee roster UI/removal logic is implemented in both inline Admin code and js/admin-events.js. | Consolidate the roster implementation; preserve CSV export, statistics, invitations and server-side roster/removal permissions. |
| P1 | Member-facing volunteer roster/sign-up is duplicated between volunteer.html and events.html; Admin has multiple manager renderers. | Choose one member board and one manager implementation; preserve manager-only contact detail RPCs. |
| P1 | Navigation labels directory.html as People although it is a Business Directory; Finance can see an Admin Panel link even though admin.html redirects Finance to accounting.html. | Rename to Business Listings and send Finance directly to Accounting. |
| P2 | Duplicate tab logic, unused document markup, debug volunteer renderer and direct event scheduler are legacy candidates. | Confirm callers and cover with tests before removing anything. |

### Findings that are not duplicates

- Prayer Wall and Testimonies intentionally have different purposes and use the is_testimony flag to distinguish workflows.
- Donation transaction review and donor history are not the double-entry Accounting workflow.
- Business Listings and business approval/moderation are separate.
- Church-wide event invitations and individual-member invitations are separate.
- Member viewing/downloading and administrative upload/publish tasks are complementary.
- Public/member-safe volunteer slot information and manager-only signup contact details are deliberately different security surfaces.

### Scope and confidence

This report is based on committed repository source, migration files, tests, API source and navigation references at the stated baseline. It does not claim that every repository migration is currently applied to Staging. No live database introspection, browser Preview test, role impersonation or Production access was performed. Where source and deployed state may differ, the result is explicitly marked for live verification.

---

## 2. Current application feature inventory

| Feature/workspace | Main page(s) | Current responsibility |
|---|---|---|
| Entry/member home | index.html, feed.html, member-menu.html | Public entry, authenticated feed/launchpad and member shortcuts. |
| Church operations | church-dashboard.html, admin.html | Church profile, members, location, programmes, announcements, operational summaries and settings; overlapping responsibilities. |
| Church Admin Console | admin.html | Multi-tab console: overview/global controls, embedded church dashboard, counselling, documents, volunteer roster, Pesapal, prayer, business approvals, finance/transactions and event registrations. |
| Platform operations | super-admin.html, js/super-admin.js, js/super-admin-billing.js | Platform users, church approvals, moderation, platform announcements, billing/subscriptions and trial extensions. |
| Events | events.html, admin-events.html, js/admin-events.js | Discovery, registration, creation, pricing UI, coupons, ticketing, invitations and attendee management. admin-events.html is a redirect alias. |
| Programmes | programmes.html, admin.html, church-dashboard.html | Member discovery/RSVP plus duplicated church programme management. |
| Sermons/media | sermons.html, admin.html | Member browsing/player/notes and two upload paths that write to sermons. |
| Volunteer | volunteer.html, events.html, admin.html, church-dashboard.html | Member board and signup, event-embedded board, church management summaries and multiple admin renderers. |
| Prayer/Testimonies | prayer-wall.html, testimonies.html, Admin Prayer tab | Separate member experiences and moderation, sharing prayer_requests/prayer_responses with is_testimony distinction. |
| Gallery | gallery.html, admin.html | Member gallery view and Admin image upload. |
| Business Listings | directory.html, Admin Business Approvals tab | Member business/service listing and separate moderation. |
| Documents | documents.html, admin.html | Member Resource Library and admin publication/management. |
| Counselling | counseling.html, admin.html, admin-counseling.html | Member appointment request/history, church-admin review; alias redirects to Admin. |
| Giving | giving.html, giving-history.html, Admin Finance & Giving tab | Donation checkout, status, donor history/receipts and church-scoped transaction review. |
| Accounting | accounting.html, accounting-team.html | Double-entry workflows, accounts, funds, periods, journals, budgets, reports and financial role assignment. |
| Community | groups.html, chat.html, group-chat.html, video-call.html, group-video-call.html, member-profile.html | Member groups, messages/calls, connections and profiles. |
| Member account | profile.html, edit-profile.html, settings.html, join-church.html, church-status.html | Member identity, preferences and church membership journey. |
| Payment completion | payment-success.html, event-payment-success.html | Giving and ticket payment status/result journeys. |
| Shared shell | js/workspace-nav.js, css/workspace-nav.css, css/believersmeet-brand.css, css/style.css | Common authenticated navigation, header/sidebar, role-based link rendering and responsive layout. |

### Infrastructure inventory reviewed

- Relevant API paths include Pesapal settings, giving checkout/IPN/verification and event-ticket checkout/verification.
- Relevant migrations cover platform-admin allowlisting, volunteer access, event management and invitations, prayer/privacy, business moderation, billing, and Accounting.
- Existing CI workflow: .github/workflows/staging-static-checks.yml checks tracked JavaScript syntax with Node 24.
- package.json defines a build script and no dedicated unit/e2e test script.
- The inspected SQL integration test is supabase/tests/accounting_trial_balance_behavior.sql. It explicitly requires a fresh disposable database, says it has not been executed by the reviewer, and must not be run against Staging or Production.

---

## 3. Admin Panel versus Church Dashboard

### 3.1 Admin Panel scope

admin.html currently contains tabs for Global System Admin, Church Dashboard, Counseling Requests, Document Manager, Volunteer Roster, Pesapal Settings, Prayer & Ministry, Business Approvals, Finance & Giving, and Event Registrations. It also contains upload forms, announcements, an older direct event scheduler and a Super Admin-only profile management section.

The active tab flow is switchAdminTab. window.switchAdminView defines a second mapping for the same views; no call to it was found in the inspected admin.html. Treat it as a dead-code candidate pending whole-repository reference search.

The page does more than provide an overview: it owns feature-level CRUD and renders several other workflows. This increases the chance that features are maintained twice.

### 3.2 Direct overlap

| Task | Admin implementation | Standalone implementation | Determination |
|---|---|---|---|
| Church profile/details | loadChurchProfileEditor, saveChurchProfile, loadChurchDetails | church-dashboard.html profile/details controls and loaders | Overlapping church-scoped task; verify field parity. |
| Programmes | addProgramme, loadChurchProgrammes, deleteChurchProgramme | addProgramme, loadProgrammes, deleteProgramme | True duplicate: both operate on programmes. |
| Member list | loadChurchMembers | loadMembers | True duplicate: both list profiles in church context. |
| Location | updateLocation, detectAndSaveLocation | saveChurchLocation, updateLocation, detectAndSaveLocation | True duplicate coordinate workflow. |
| Volunteer | loadChurchVolunteerSlots, renderVolunteerList | Volunteer card and openCreateSlotModal action | Partial overlap; the standalone page references a button handler not found in its inspected script. |
| Announcements | mountChurchAnnouncementsWorkspace, loadAnnouncements | Church Dashboard announcement presentation/workspace | Potential overlap; distinguish display from publish/edit before consolidation. |

**Recommended canonical home:** church-dashboard.html for church profile, location, member summary/management and programme operations. Port missing capabilities first. The current embedded Admin dashboard must not simply be deleted: it may contain profile edit, church switcher, announcements, volunteer and member features that are not yet at parity in the standalone page.

### 3.3 Recommended Admin role

Make Admin a concise operational overview:
- status and pending-task cards;
- church profile and membership summary;
- shortcuts to Events, Volunteer, Documents, Counselling, Business Listings, Giving/transactions and Accounting Team as authorised;
- payment configuration health status without credentials;
- link to Super Admin only for an allowlisted platform admin;
- no second full editor, roster manager, global user manager or duplicate attendee list.

---

## 4. Super Admin responsibility assessment

super-admin.html with js/super-admin.js and js/super-admin-billing.js already provides a distinct platform workspace: church approvals, platform users, moderation, announcements, subscription/billing reporting and trial-extension controls.

The global user/role flow is duplicated:
- admin.html loadAllMembers and updateUserRole support platform-wide profile loading for isSuperAdmin and church-scoped assignment for Church Admin;
- updateUserRole dispatches to super_admin_update_user_role for Super Admin and assign_profile_role for Church Admin;
- Super Admin also has its own Platform Users table and role update control.

**Recommended division**
- Super Admin: platform-wide profile/role changes, account moderation/blocking, church approvals, global announcements, billing and trial history.
- Church Dashboard: church-scoped member list and only the church roles permitted by server-side functions.
- Accounting Team: finance-department role assignment via its dedicated permission model.

Preserve private.platform_admins, is_platform_admin(), is_super_admin(), assign_profile_role and super_admin_update_user_role. UI hiding is not an authorization boundary. Never hardcode a Super Admin UUID or accept client-side role claims as authority.

---

## 5. Whole-application overlap matrix

Classification: **TRUE DUPLICATE** means same task materially implemented twice; **COMPLEMENTARY** means different users, scope or data; **LEGACY CANDIDATE** means possible stale implementation; **UNCERTAIN** means runtime/schema confirmation required.

| Feature | Relevant HTML / JS and functions | Tables, RPCs and storage | Roles / permissions | Classification, risks and canonical destination |
|---|---|---|---|---|
| Church profile/programmes/members/location | admin.html: loadChurchProfileEditor, saveChurchProfile, addProgramme, loadChurchProgrammes, deleteChurchProgramme, loadChurchMembers, updateLocation, detectAndSaveLocation. church-dashboard.html: addProgramme, loadProgrammes, deleteProgramme, loadMembers, saveChurchLocation and location helpers. | churches, profiles, programmes, church_directory, get_authorized_church_details | Church Admin on own church; Super Admin may select a church only through explicit authorised path. | **TRUE DUPLICATE.** Canonical Church Dashboard. Risk: losing profile fields, church selector, validation or programme permissions. Tests: cross-church denial, CRUD, coordinates, member role scope. |
| Pesapal settings | admin.html loadPesapalSettings and submit handler; church-dashboard.html settings load/save/test functions. | churches Pesapal fields, /api/pesapal-settings, transactions pending-payment check, IPN registration. | API verifies bearer session, active/unblocked profile, same-church admin or is_super_admin; approved church required; Preview Sandbox-only. | **TRUE DUPLICATE UI; complementary diagnostics.** Canonical settings surface in Church Dashboard or linked Payments Settings. Keep test connection, IPN/callback status, location update and pending-payment guard. Never return actual secret to browser. |
| Global/church user roles | admin.html loadAllMembers/updateUserRole; super-admin.html Platform Users; js/super-admin.js render/update user role. | profiles, private.platform_admins, is_super_admin, assign_profile_role, super_admin_update_user_role. | Platform allowlist for global action; Church Admin limited to own church/permitted roles. | **TRUE DUPLICATE global controls; complementary church controls.** Move global controls to Super Admin; keep church member operations scoped. Test direct RPC attacks across churches/roles. |
| Sermon/media upload | admin.html music-upload-form handler; sermons.html openUploadModal and handleUploadMediaSubmit. | sermons; Storage music-uploads in Admin path. | Church content managers; Super Admin must select target church; DB grants and Storage policies remain authoritative. | **OVERLAPPING WRITE TARGET / DIFFERENT CAPABILITY.** Canonical sermons.html after adding real file upload and matching category/media metadata. Risk: losing local audio/video upload or bucket use if Admin form removed too early. |
| Gallery | Admin gallery-upload-form; gallery.html loadGalleryMemories/renderAnimatedGallery. | gallery_images; Storage gallery. | Upload requires authorised church context; member view constrained by access policies. | **COMPLEMENTARY reader/uploader.** Keep gallery display in gallery.html; move upload controls to feature-owned authorised editor. |
| Documents | Admin document-upload-form and loadAdminDocuments; documents.html loadDocuments and signed URL download. An additional form/container is explicitly named legacy-unused. | important_documents; Storage documents; publish_important_document. | Publisher/manager authority; private download via signed URLs. | **COMPLEMENTARY plus legacy markup.** Keep reading in documents.html, one secure publish/manage UI. Remove legacy IDs only after reference scan. |
| Volunteer member board | volunteer.html loadVolunteerSlots/renderSlots/handleVolunteerSignup/cancelOrChangeShift; events.html fetchRosterData/loadVolunteerRoster/renderFallbackRoster and signup/cancel functions. | volunteer_roster, security-invoker view church_volunteer_roster, volunteer_signups, get_volunteer_slot_summaries. | Members see safe slots, count and own state; signup RLS restricts user to own row. | **TRUE DUPLICATE member experience.** Canonical volunteer.html; link from Events. Preserve member signup/cancel behavior. |
| Volunteer management | admin.html loadAdminRosterSlots/create/delete slot, loadChurchVolunteerSlots/renderVolunteerList/viewSlotMembers; church-dashboard.html volunteer controls reference. | get_admin_volunteer_roster, get_admin_church_volunteer_signups, get_admin_slot_volunteer_signups, volunteer_roster, volunteer_signups. | can_manage_church_content for church scope; NULL scope requires is_super_admin; contact data returned only through manager RPCs. | **OVERLAPPING MANAGER PRESENTATION; different from member view.** One manager UI in Church Dashboard or Volunteer manager mode. Never expose full signup details to members. |
| Volunteer view semantics | volunteer.html and events.html query church_volunteer_roster. | Migration 20261106190000 creates church_volunteer_roster as a security_barrier, security_invoker view over volunteer_roster. | View grants only safe columns; public/member summaries separated from manager data. | **INTENTIONAL VIEW, NOT A MISSING TABLE.** Do not replace with broad direct table reads or delete underlying roster table based on naming. |
| Event creation | events.html handleCreateEvent calls create_event_secure with pricing_type, ticket_price and currency; admin.html old Schedule New Event form inserts directly into events with title/date/church/creator only. | events, create_event_secure, can_create_event and pricing fields/options. | Authenticated event manager; server must derive ownership from actor and authorize church scope/platform allowlist. | **LEGACY + P0 UNCERTAINTY.** One secure creation path in events.html. Direct Admin insert must be retired only after route parity. Pricing must be server-enforced. |
| Event attendee roster | admin.html loadAdminEventRegistrationsSection/selectEventForRoster/get_event_roster/filter/CSV/remove; js/admin-events.js fetchEventRegistrationsDetailed/openAttendeesModal/removeAttendeeRegistration. | get_managed_events, get_event_registration_stats, get_event_roster, remove_event_registration, event_registrations. | Authorised event manager and RPC-scoped roster/removal. | **TRUE DUPLICATE roster/removal UI.** Consolidate one module; preserve search, status, CSV export, attendance counts and permissions. |
| Church invitations | js/admin-events.js inviteChurchToEvent and invite selector/rendering. | invite_church_to_event, invited_church_ids, get_event_invitable_churches. | Event management RPC. | **COMPLEMENTARY.** Keep distinct church recipient workflow. |
| Individual invitations | js/admin-events.js searchAdminEventInvitableMembers/inviteMember. | search_event_invitable_members, invite_member_to_event. | RPC controls eligibility and event authorization. | **COMPLEMENTARY.** Keep distinct selected-member workflow; do not merge with church invitations or RSVPs. |
| Ticket checkout | events.html and event-ticket API handlers. | event_ticket_orders, transactions, event_ticket_create_order, event-ticket accounting/fulfilment RPCs. | Buyer owns order; payment and ticket verification, currency precision, release gates and church payment setup. | **COMPLEMENTARY to RSVP/coupons and Giving.** Keep paid-ticket processing distinct; do not enable before deferred-revenue Accounting/release approval. |
| Prayer Wall/Testimonies | prayer-wall.html writes false; testimonies.html reads/writes true; each has distinct UI. | prayer_requests, prayer_responses, get_church_prayer_moderation. | Owner, church manager, member visibility/private rules. | **COMPLEMENTARY.** Keep separate purposes and workflows even though they share tables. |
| Counselling | counseling.html requests/views own appointments; admin.html review/status; admin-counseling.html redirects. | counseling_appointments, update_counseling_appointment_status. | Active, unblocked assigned Church Admin; Admin code rejects Super Admin and Finance for the counselling queue. | **COMPLEMENTARY member request/reviewer queue.** Preserve confidentiality and role checks. |
| Business Listings/moderation | directory.html listing/submit; Admin loadPendingBusinesses/updateBusinessStatus. | business_directory and moderation/notification functions. | Member submission/listing vs authorised moderator. | **COMPLEMENTARY.** Rename nav to Business Listings; moderation remains separate. |
| Giving/Accounting | giving.html, giving-history.html, Admin loadFinanceTransactions; accounting.html/accounting-team.html. | transactions and donation configuration vs accounting accounts, funds, periods, journals, budgets, financial roles. | Church-scoped transaction permissions vs dedicated financial permission keys and RPCs. | **COMPLEMENTARY.** Do not merge donor payment review/history into double-entry Accounting. |
| Announcements | Church Dashboard/Admin church announcements; Super Admin platform announcements. | announcements and church/platform scoped access. | Church publisher vs platform allowlisted admin. | **COMPLEMENTARY scope.** Retain separate audience, ownership and notification semantics. |
| Admin aliases | admin-events.html, admin-counseling.html, admin-bulletins.html redirect to Admin query tabs. | No separate data model. | Destination page performs access checks. | **LEGACY/COMPATIBILITY.** Keep until inbound links/bookmarks are migrated and a deprecation decision is approved. |

### 5.1 Event creation contract and migration-source discrepancy

The repository-side comparison and the live Staging inspection now establish two different facts that must not be conflated:

- events.html calls create_event_secure with ten named inputs, including p_pricing_type, p_ticket_price and p_currency_code.
- The tracked candidate supabase/migrations/20261128150000_secure_event_creation_rpc.sql defines a seven-argument function and inserts no pricing fields. Its header says it is a Staging candidate and is not executed by the installer.
- Live Staging has one public.create_event_secure overload with ten required arguments. Its function body validates Free/Paid pricing, enabled currency and supported precision, then inserts all three pricing fields.
- Staging's migration ledger does not contain 20261128150000, 20261128160000 or 20261130231700; the targeted event-name lookup returned no event-named migration rows. The cause of this discrepancy has not been established.

**Revised determination:** the suspected seven-versus-ten argument mismatch is not present in the currently deployed Staging RPC. The unresolved P0 is migration provenance and reproducibility: the live pricing-aware implementation and related event objects are not explained by the event migration versions currently recorded in Staging and the inspected tracked candidate file.

The legacy admin.html Schedule New Event form separately performs a direct table insert with only title, event_date, church_id and created_by. Staging reports no direct INSERT privilege for authenticated; pricing_type is NOT NULL and has no default. The form therefore is not a viable event creation path in the inspected Staging configuration. Do not grant direct table INSERT merely to make this legacy form work.

The following read-only verification was performed against BelieversMeet-Staging (namosoubpvwbspuczzqj, PostgreSQL 17.11) on 6 December 2026. Full object definitions and the recommended reconciliation sequence are in docs/reviews/EVENT-CREATION-MIGRATION-SOURCE-OF-TRUTH-RECONCILIATION-PLAN-20261206.md.

**Required before implementation:** establish the authoritative source for the live ten-argument function, pricing constraints and related event objects; reconcile the migration chain without replaying an incompatible candidate; then redirect or retire the legacy Admin form. Retain database enforcement: every new event must be explicitly Free or Paid, Free must be zero, and Paid must be positive with a supported currency precision. Do not treat UI validation as the enforcement boundary.

---

## 6. Complementary workflows that must remain separate

### Prayer Wall and Testimonies
Prayer Wall creates prayer requests with is_testimony=false, generally pending and optionally private. Testimonies creates praise reports with is_testimony=true. Migration 20261109090000_secure_prayer_requests_and_responses.sql explicitly distinguishes flags, statuses, ownership and visibility. Keep separate pages and moderation meaning.

### Giving and double-entry Accounting
Giving supports donor checkout, payment callbacks/status, receipts, donor history and church giving configuration. Admin transaction review is church-scoped payment operations. Accounting owns accounts, funds, periods, journals, approval/posting/reversal, budgets and reports. Keep the workflows separate and reconcile them through approved accounting processing functions.

### Business Listings and moderation
directory.html is member-facing business/service discovery and submission. Admin approval is a moderator workflow. Rename navigation to Business Listings; do not relabel this page as member People directory.

### Church and individual invitations
Church invitation targets a church; individual invitation searches for and selects a person. Recipient selection, privacy and authorization differ. Retain both.

### Member and manager Volunteer data
Members should get safe roster information and their own signup state. Managers may see contacts and all signups only for their authorised church using dedicated RPCs. Do not broaden table SELECT grants to simplify UI rendering.

### Member feature and admin management
Gallery browsing vs image upload; document downloads vs publication; counselling request vs review; sermon playback vs publishing; profile display vs platform account management are complementary surfaces.

---

## 7. Dead code and legacy implementation candidates

These are candidates only; none is approved for deletion.

| Candidate | Source evidence | Required checks and risk |
|---|---|---|
| window.switchAdminView in admin.html | Duplicate tab mapping; no call found in that page. switchAdminTab is the active route. | Search all tracked source and any injected scripts before removal. |
| document-upload-form-legacy-unused and matching IDs | Explicitly named legacy-unused; active code binds different form/container IDs. | Search selectors and external integrations. |
| window.forceLoadVolunteerSlots in volunteer.html | Debug raw view fetch and test-style renderer. | Confirm no support/operator dependency; then remove or isolate as development diagnostics. |
| renderVolunteerSlotsWithState in volunteer.html | Second renderer beside renderSlots; no call identified in inspected page. | Search all callers/dynamic references first. |
| openCreateSlotModal() references | Church Dashboard Volunteer card calls it; no matching definition found in inspected page script. | Verify any other script/global implementation; repair or remove the broken action without losing slot creation. |
| Events volunteer render fallback | fetchRosterData checks renderVolunteerSlots, otherwise renderFallbackRoster; duplicated board and multiple legacy container IDs exist. | Browser verify before retiring Events board; check links and user habits. |
| Multiple Admin volunteer renderers | loadAdminRosterSlots, loadChurchVolunteerSlots/renderVolunteerList and slot modal use the same signup model differently. | Consolidate presentation while retaining all authorised RPC data. |
| Legacy direct event scheduler | admin.html inserts events directly with minimal fields. | Remove only after routing users to the secure event create path and proving pricing enforcement. |
| admin-events-review.txt | Source copy/review artifact; not a runtime script include in inspected HTML. | Keep as review/history unless explicitly archived. |
| admin-events.html, admin-counseling.html, admin-bulletins.html | Redirect aliases to admin.html query tabs. | Keep until inbound links/bookmarks/notifications updated and deprecation approved. |

---

## 8. Navigation and role-access findings

### Finance route mismatch
js/workspace-nav.js includes finance in canSeeAdmin, so Finance users may see Admin Panel. admin.html then redirects non-Super-Admin Finance profiles to accounting.html. Remove the misleading Admin link for Finance; preserve Accounting permission checks.

### “People” points to Business Directory
js/workspace-nav.js labels directory.html “People”. The target page is titled Business Directory and describes a Church Business & Skills Directory; it queries business_directory. Change label and shortcut to **Business Listings**. Do not infer that it is a member directory. Identify a distinct People/member directory route separately if needed.

### Navigation is not authorization
workspace-nav.js correctly states sidebar visibility is navigation only; destination pages and DB authorization remain authoritative. Preserve that model and test direct URL/RPC access.

### Admin deep links
admin.html reads query parameters and recognises registrations, counseling and dashboard tabs. The admin-events, admin-counseling and admin-bulletins redirect pages target those routes. Retain compatibility until all inbound links are checked.

### Existing shared workspace shell
js/workspace-nav.js already provides a desktop hamburger, hide/show preference under bmWorkspaceSidebarHidden, mobile-open state, topbar shortcuts, feature launcher and role-aware link rendering. The UI direction is therefore an extension and consistent adoption of an existing shell, not a separate navigation replacement. Check every authenticated page uses the shell and CSS as intended.

### Role summary to preserve

| Role | Expected access |
|---|---|
| Member | Member pages, own account, own giving history, own RSVP/signup records. No Admin or Super Admin actions. |
| Finance | Accounting according to dedicated financial permissions; should not enter Admin Panel. |
| Church Admin | Own-church operations and permitted church-scoped management; no platform-wide user/role or billing controls. |
| Platform Super Admin | Platform actions only via is_super_admin/private allowlist and explicit server-side function checks. |
| Anonymous visitor | Public approved-church content and narrowly granted public submissions only. |

This is an intended access summary, not a substitute for a live RLS/RPC review.

---

## 9. Recommended future application information architecture

### Member workspace
Launchpad/feed; member directory if confirmed; Business Listings; Events; Programmes; Sermons & Media; Prayer Wall; Testimonies; Gallery; Volunteer; Giving/History; Documents; Groups, Inbox, Profile and Settings.

### Church Dashboard
Church profile/contact/logo/location; church status; programmes management; church member list and permitted church-level roles; announcements; payment configuration health and secure settings shortcut; volunteer management shortcut/status; task links to feature pages. Avoid embedding each feature's full CRUD interface.

### Admin Panel
Lean Admin Overview/task launcher:
- pending church-admin tasks;
- summary status cards;
- church dashboard, Events, Volunteer, Documents, Counselling, Business Listings, Giving/transactions and Accounting Team shortcuts as authorised;
- payment health summary without credentials;
- Super Admin link only for an allowlisted platform admin.
No second full programme/member/location/Pesapal/media/attendee/roster/user-management implementation.

### Super Admin
Platform users/roles, church onboarding/approvals, billing/subscriptions/invoices/trial extensions/audit, moderation, account restrictions and platform announcements.

### Feature-owned operational controls

| Page | Member task | Admin task retained with feature |
|---|---|---|
| events.html | Discover/register | Create/edit, invitations, attendee roster, coupons/tickets |
| sermons.html | Browse/play/notes | Publish/edit media, including file upload after parity is added |
| volunteer.html | Browse/sign up/cancel | Slot management and authorised contact details, linked to church context |
| documents.html | Download resources | Secure publish/archive/manage |
| gallery.html | Browse memories | Authorised upload/moderation |
| directory.html | Browse/submit listings | Moderation remains separate |
| counseling.html | Request/view own | Church Admin review/status |
| giving.html/giving-history.html | Donate/view own | Payment configuration/transaction operations |
| accounting.html/accounting-team.html | Finance operations | Permission-driven accounting and financial role assignment |

---

## 10. Proposed UI consolidation plan

Follow BelieversMeet's requested identity: white/light-grey workspace; deep blue/indigo header and navigation; consistent headings, cards, forms, tables, spacing and empty/loading/error states; responsive desktop sidebar that fully hides/shows; mobile slide-out; sermons.html as visual reference; no Churchible branding.

Principles:
1. One canonical home per task. Summary cards link to the workflow; they do not create competing CRUD implementations.
2. Page visibility is not permission. Retain server RPC, RLS, ownership and church-scope enforcement.
3. Make platform scope and church scope unmistakable in the interface.
4. Reuse workspace-nav.js and shared CSS rather than creating another page-specific shell.
5. Keep UI consolidation separate from schema/API/security changes unless a separately approved fix is required.
6. Retain functional parity: CSV export, invitations, event pricing, media file upload, Pesapal diagnostics, signed document URLs and manager-only contact visibility.

---

## 11. Phased implementation roadmap

### Phase 0 — verification blockers
- Inspect Staging create_event_secure signatures and events pricing constraints/triggers.
- Reconcile repository migrations with Staging history.
- Verify volunteer view/RPC grants and RLS.
- Test Admin, Church Dashboard and Super Admin access with separate role accounts.
- Verify Pesapal GET secret safety, Preview Sandbox enforcement and pending payment protection.

**Exit:** P0 event/payment/access contracts are verified.

### Phase 1 — information architecture/navigation
- Define Admin overview cards and task launchers.
- Remove Finance from Admin navigation; retain Accounting link subject to permission.
- Rename People link to Business Listings.
- Verify shared shell adoption and role-specific deep links.
- Retain compatibility aliases during migration.

**Exit:** all navigation resolves to valid role-authorised destinations.

### Phase 2 — Church Dashboard
- Make standalone Church Dashboard canonical for church profile, location, programmes and members.
- Port missing capabilities before retiring embedded Admin views.
- Preserve Super Admin church selector where supported by authorised functions.
- Choose one Pesapal settings location and preserve diagnostics.
- repair or retire broken Volunteer action only after canonical workflow decision.

**Exit:** church-admin Preview regression tests pass and cross-church access is denied.

### Phase 3 — feature-owned workflows
- Add full media upload parity to Sermons before retiring Admin uploader.
- Make Volunteer the single member-facing roster board.
- Consolidate manager roster and signup-detail rendering.
- Consolidate attendee roster/removal while preserving church/member invitations and CSV.
- Replace direct Admin event insert with secure event create path after pricing fix.
- Keep distinct documents, gallery, counselling and moderation scopes.

**Exit:** each task has one canonical UI with former links redirected and permissions tested.

### Phase 4 — Super Admin separation
- Move global profiles/role controls out of Admin.
- Keep church roles in the church-scoped workspace.
- Keep billing, approvals, moderation and platform announcements in Super Admin only.
- Test direct URL/RPC denial for other roles.

**Exit:** no platform action is exposed through a church-level workspace.

### Phase 5 — legacy cleanup and visual consistency
- Remove only approved dead/legacy code after reference scans and coverage.
- Standardise layout, spacing, cards, tables and mobile states against sermons.html.
- Run static, browser, role and DB security regression suites.
- Retain compatibility redirects where external inbound links remain.

**Exit:** tests pass and remaining exceptions are documented.

---

## 12. Files likely to change during implementation

Planning list only; no changes are approved here.

**Core Admin/navigation**
- admin.html
- church-dashboard.html
- super-admin.html
- js/workspace-nav.js
- css/workspace-nav.css
- css/believersmeet-brand.css
- css/style.css

**Feature pages/modules**
- events.html
- js/admin-events.js
- admin-events.html (only if redirect policy changes)
- sermons.html
- volunteer.html
- gallery.html
- documents.html
- directory.html
- counseling.html
- admin-counseling.html and admin-bulletins.html (only if compatibility routes change)
- giving.html
- giving-history.html
- accounting.html
- accounting-team.html

**Separate API/database work, only if approved**
- api/pesapal-settings.js
- api/pesapal-event-ticket-checkout.js
- api/pesapal-event-ticket-verify.js
- relevant event, volunteer, business, document, counselling and platform-admin migration files
- related Storage policies, grants and RPC execute permissions

No API or migration change is approved by this audit.

---

## 13. Required automated and manual tests

### Automated
- Run existing Staging tracked-JavaScript syntax check (Node 24 / node --check).
- Add HTML/JS reference tests: handlers exist, form IDs exist exactly once, links target valid pages, and no removed ID remains referenced.
- Add static reference checks for switchAdminView, renderVolunteerSlotsWithState, forceLoadVolunteerSlots, openCreateSlotModal and legacy event insert handlers.
- Add route tests for role-based navigation, Admin deep links and compatibility aliases.
- Add browser integration tests for each consolidated workflow; syntax checks alone cannot prove buttons, forms or tabs work.
- SQL fixtures must run only in a fresh disposable database, never Staging/Production.

### Role-based browser matrix
Use isolated Member, Finance, Church Admin and allowlisted Super Admin accounts.

| Operation | Member | Finance | Church Admin | Super Admin |
|---|---|---|---|---|
| Member pages/own records | Allowed by page policy | Same | Same | Same |
| Church profile/programme/location | Denied | Denied | Own church | Only explicit authorised selected-church flow |
| Church members/roles | Denied | Denied | Own church/permitted roles | Platform roles only in Super Admin |
| Platform user roles/moderation | Denied | Denied | Denied | Allowlisted only |
| Volunteer signup | Own signup | Own signup | Own signup plus manager access | Only explicit authorised manager RPC path |
| Volunteer contact details | Denied | Denied | Own church manager RPC | Explicit RPC scope only |
| Event creation/invitations/roster | Denied | Denied unless separately granted | Authorised event/church | Explicit platform RPC path only |
| Pesapal settings | Denied | Denied | Approved assigned church | Allowlisted target church |
| Giving history | Own records | Own records | Own records | Own records |
| Church transaction review | Denied | According to permissions | Own church policy | Existing Admin loader explicitly prevents Super Admin transaction retrieval |
| Accounting | Permission-based | Dedicated financial permission | Only when assigned required permission | Platform role does not substitute for finance permission |
| Counselling review | Denied | Denied | Active, unblocked assigned Church Admin | Admin code rejects Super Admin |
| Business moderation | Denied | Denied unless granted | Explicit scoped moderator | Explicit platform authority |
| Private prayer moderation | Owner/member policy | Denied unless granted | Own church moderation RPC | Only where server allows |

### Feature regression cases

**Church Dashboard:** profile save, programme CRUD/RSVP, manual and GPS location, Super Admin church switching, cross-church denial.

**Pesapal:** GET never returns secret; returns secret_configured flag only; blank secret preserves existing secret; Preview Live rejected; IPN/callback diagnostics safe; pending transactions block credential/environment changes; unapproved church and inactive/blocked/non-assigned user rejected.

**Sermons/Gallery:** authorised upload, storage object and metadata linkage, actual audio/video file support, YouTube URL support, failure cleanup, no unauthorised mutation.

**Volunteer:** safe member slot view; own signup/cancel; capacity concurrency check; manager sees own-church contact details only through manager RPC; cross-church manager access denied; NULL church scope requires explicit Super Admin branch.

**Events:** explicit Free/Paid; Free amount zero; Paid strictly positive; currency precision validated; direct RPC rejects omitted/invalid pricing; church ownership derived server-side; both invitation types independently tested; RSVP/coupon behavior; paid checkout release flags, accounting and provider currency gates; roster removal, filters and CSV.

**Prayer/Testimonies/Business/Documents/Counselling:** maintain flag/status/privacy separation; preserve business submission vs moderation; signed document expiry/private bucket access; church-scoped counselling status updates and denial for other roles.

**Giving/Accounting:** pending payment handling, callback/status checks and own history; church-scoped transactions; dedicated journal, approval, Trial Balance, budget and financial-role permissions.

---

## 14. Database and security verification requirements

Before source consolidation, inspect the actual Staging database and compare it with migrations.

### Platform roles
- Verify private.platform_admins RLS and write authority.
- Verify is_platform_admin() and is_super_admin() privileges and fail-closed behavior.
- Verify assign_profile_role enforces same-church and permitted role limits.
- Verify super_admin_update_user_role protects platform roles and requires allowlisted authority.

### Church scope
- Verify can_manage_church_content, can_access_feed_church, can_view_event, can_create_event and page-specific policies.
- Test malicious RPC calls using another church UUID.
- Ensure target church is not trusted from client input without server authorization.

### Pesapal
- Retain api/pesapal-settings.js session validation, active/unblocked profile requirement and same-church or platform allowlist check.
- Preserve approved-church payment configuration requirement and Vercel Preview Sandbox-only restriction.
- Keep Consumer Secret server-side; GET returns key/environment and booleans, not secret.
- Keep IPN/callback origin consistency and pending-payment guard.
- Never expose service role key or Pesapal secret in frontend JS.

### Volunteer
- Confirm church_volunteer_roster is the safe-column security-invoker view.
- Confirm volunteer_roster and volunteer_signups RLS and column grants.
- Confirm get_volunteer_slot_summaries reveals counts/current-user state only.
- Confirm get_admin_volunteer_roster, get_admin_church_volunteer_signups and get_admin_slot_volunteer_signups enforce church manager scope or explicit Super Admin NULL-scope rule.
- Verify capacity and one-active-slot concurrency at DB/RPC level; client-side pre-checks are not atomic.

### Events/tickets
- Inspect deployed signatures and permissions for create_event_secure, get_managed_events, get_event_registration_stats, get_event_roster, remove_event_registration, invite_church_to_event, search_event_invitable_members and invite_member_to_event.
- Inspect events pricing columns/defaults/check constraints/triggers.
- Resolve seven-vs-ten argument create RPC mismatch.
- Verify every event has explicit Free/Paid and Paid must have positive price with supported currency precision enforced server-side.
- Verify ticket order ownership, idempotency, event end, currency snapshot, approved church/Pesapal setup and deferred revenue accounting fulfilment.
- Preserve Preview/accounting release gates.

### Giving/Accounting
- Verify transaction policies are church-scoped.
- Keep donation transactions, ticket transactions and accounting journals distinct and linked only through approved processing RPCs.
- Verify financial roles and permission keys through accounting permission functions, not role labels.

### Other features
- Verify document Storage bucket privacy and signed URL generation.
- Verify Gallery upload policies.
- Verify prayer/testimony flag, owner, status and privacy policies.
- Verify Business moderation and notification authorization.
- Verify counselling updates through secure RPC with church scope.

---

## 15. Risks, unknowns and human decisions

### Risks
1. Event creation may fail at runtime or permit an unpriced event if the deployed contract does not match the UI. This is the P0 blocker.
2. UI consolidation can widen access if client role checks replace database authorization.
3. Volunteer signup contacts, private prayer requests, member details and private documents may be exposed by careless shared data loaders.
4. Pesapal settings movement could expose credentials, allow Live in Preview or disrupt pending payment reconciliation.
5. Admin media uploader currently supports direct file upload to music-uploads; Sermons form inspected primarily saves a media URL. Removing Admin form before parity loses capability.
6. Admin aliases may be linked from notifications, emails or user bookmarks.
7. UI work must not silently change event pricing, invitations, Accounting permissions, donation processing, RLS, billing or data models.

### Unknowns requiring live Staging checks
- What approved source, SQL execution record or historical branch produced the live ten-argument create_event_secure definition and validated pricing constraints?
- Why are event-creation, invitation and ticket-related objects present in Staging while the corresponding expected migration versions are absent from supabase_migrations.schema_migrations?
- Are there additional event-related schema changes or grant changes outside the tracked candidate migration that must be captured in a forward reconciliation migration?
- Is openCreateSlotModal supplied by any other script or is the button broken at runtime?
- Is signup capacity concurrency enforced by a DB-level mechanism?
- Are admin-* aliases used externally?
- Do all authenticated pages intentionally use the common shell?
- Are manual operations dependent on current Admin media/volunteer interfaces?

### Human approval required
1. Approve target architecture: lean Admin overview, Church Dashboard for church operations, feature pages for feature workflows, Super Admin for platform-wide tasks.
2. Decide where Volunteer management should live: Church Dashboard or a permission-controlled manager mode in volunteer.html.
3. Decide canonical Pesapal settings location.
4. Decide canonical church member-role management location after separating platform roles.
5. Decide how long to retain redirect aliases.
6. Approve a separate event-pricing API/migration correction only after Staging introspection.
7. Approve each dead-code removal individually after references and tests.

---

## 16. Files inspected

### HTML pages
admin.html; church-dashboard.html; super-admin.html; events.html; admin-events.html; admin-counseling.html; admin-bulletins.html; sermons.html; volunteer.html; gallery.html; documents.html; directory.html; programmes.html; prayer-wall.html; testimonies.html; counseling.html; giving.html; giving-history.html; accounting.html; accounting-team.html; member-menu.html; member-profile.html.

### JavaScript and API
js/workspace-nav.js; js/admin-events.js; js/super-admin.js; js/super-admin-billing.js; api/pesapal-settings.js; api/pesapal-event-ticket-checkout.js; api/pesapal-event-ticket-verify.js.

### Migrations and tests
supabase/migrations/20261104100000_secure_platform_admin_allowlist.sql; 20261106190000_secure_volunteer_roster_access.sql; 20261107110000_secure_church_transaction_access.sql; 20261109090000_secure_prayer_requests_and_responses.sql; 20261118150000_super_admin_billing_dashboard_reporting.sql; 20261119100000_super_admin_trial_extension_workflow.sql; 20261128150000_secure_event_creation_rpc.sql; 20261128160000_event_individual_invitation_access_v2.sql; 20261130231700_event_ticket_checkout_rpc_returns_title.sql; 20261203100000_accounting_trial_balance.sql; supabase/tests/accounting_trial_balance_behavior.sql.

### Configuration and supporting inventory
package.json; .github/workflows/staging-static-checks.yml; admin-events-review.txt; root repository inventory and relevant migration inventory.

### Inspection limitations
Some feature pages were inventoried for their purpose and DB/RPC references rather than exhaustively traced line by line where they did not contain the Admin workflows under review. The following were not performed: live Supabase introspection, Preview browser tests, Vercel deployment, or Production access. Migration filenames alone were not treated as proof of deployed schema state.

---

## 17. Completion and implementation gate

This report remains an audit deliverable; the read-only Staging verification and its separate reconciliation plan do not approve implementation. Before event work begins:
- the live ten-argument RPC and pricing constraints must be mapped to an authoritative tracked migration source;
- the missing event migration-history entries must be explained without manually fabricating ledger history or replaying incompatible SQL;
- the legacy Admin direct-insert form must be redirected or retired through an approved source change;
- the target information architecture must be approved;
- the canonical homes for Volunteer management and Pesapal settings must be chosen; and
- role-based regression and security tests must be agreed.

The initial audit and this follow-up change only Markdown documentation on the review branch. No application code, API source, migration file, database schema, RLS policy, data, Vercel deployment, Staging or Production branch, or parked Singles Corner branch/PR has been changed. The Staging inspection was read-only.

---

## 18. Read-only Staging event verification — 6 December 2026

**Target confirmed:** Supabase project BelieversMeet-Staging, project reference namosoubpvwbspuczzqj, region eu-west-1, PostgreSQL 17.11.0.011. The inspection used catalogue, information-schema, privilege, migration-history and aggregate-read queries only.

### Deployed function

Staging has exactly one public.create_event_secure overload:

```sql
create_event_secure(
  p_title text,
  p_category text,
  p_event_date timestamptz,
  p_location text,
  p_description text,
  p_coupon_color text,
  p_image_url text,
  p_pricing_type text,
  p_ticket_price numeric,
  p_currency_code text
) returns uuid
```

The function is owned by postgres, is SECURITY DEFINER, has an empty configured search path, has no default arguments and has execution granted to authenticated (not anon). Its inspected definition:
- requires auth.uid();
- selects an active, unblocked profile for the actor;
- calls public.can_create_event using server-derived actor/profile/church identifiers;
- requires free or paid;
- rejects null/non-finite ticket price and malformed currency code;
- validates that the currency is current, platform-supported and enabled for the church (or platform-authorised Super Admin flow), with minor-unit exponent 0–6;
- checks the price against the currency's allowed precision;
- requires Free price to equal zero and Paid price to be greater than zero; and
- inserts pricing_type, ticket_price and currency_code into public.events.

The inspected can_create_event helper permits the allowlisted platform Super Admin branch or an active, unblocked assigned church admin with the appropriate approval/content-management condition. The create function separately checks the actor profile is active and unblocked.

### Deployed table and access configuration

- public.events.pricing_type is NOT NULL and has no column default.
- ticket_price and currency_code are nullable to support the explicit legacy state.
- The validated events_pricing_type_chk permits only legacy_unpriced, free and paid.
- The validated events_pricing_state_chk permits legacy with null price/currency, Free with zero price and a three-letter currency code, or Paid with positive price and a three-letter currency code.
- Staging has RLS enabled on public.events (not FORCE RLS). The observed policies include anonymous general-event reading, authenticated visible-event reading via can_view_event(id), and an authorised insert policy checking can_create_event and empty invited-church array.
- The effective privilege checks returned false for direct authenticated INSERT and direct authenticated SELECT on public.events; direct anonymous INSERT is also false. Authenticated execution of the ten-argument creation RPC is true; anonymous execution is false.
- No non-internal trigger is attached to public.events.
- An aggregate read found four event rows: one free, two paid, and one legacy_unpriced. The single legacy row has null price and currency; the other three rows have neither null price nor null currency.

### Migration ledger comparison

The current Staging migration listing ends with 20261204195346 (singles_discovery_matching_foundation). It does not list the expected event migration versions 20261128150000, 20261128160000 or 20261130231700. A direct query of supabase_migrations.schema_migrations for those versions and for event-named migration rows returned no matches.

The tracked 20261128150000_secure_event_creation_rpc.sql file at the audit baseline is a seven-argument candidate and does not write pricing columns. Git history shows that commit 00800df (28 November 2026) added this candidate within the Event Dynamics package and the root migration path; its installer copied the file but explicitly did not execute it. The README also says it is not executed. The Events page at that checkpoint called the seven-argument contract. Commit ae199e0 (29 November 2026), titled Add event pricing and simplify member signup, then changed events.html to add Free/Paid UI, currency/precision validation and the ten-argument RPC payload. That commit changed four application/Edge Function files and added no SQL migration. The tracked event migration remained seven-argument. Staging nevertheless has the ten-argument pricing-aware function, pricing columns and validated pricing constraints. A search of the full Staging migration-ledger statement text for create_event_secure, pricing_type, ticket_price and the pricing constraint names returned no matches. Related event/invitation/ticket/accounting functions are also present in the live function catalogue. This proves the deployed SQL is not explained by the tracked event migration chain currently available; it does not establish whether the SQL was run manually, delivered through an untracked artifact or applied through another external workflow.

### Legacy Admin creation path

The tracked admin.html form labelled Schedule New Event submits a direct window.sbClient.from('events').insert(...) containing only title, event_date, church_id and created_by. It omits the mandatory pricing_type and pricing values. Given the current lack of direct authenticated INSERT privilege and the NOT NULL/no-default pricing column, it is not a viable creation route in the inspected Staging state. Do not grant table INSERT to revive it; route it to the secure Events workflow or retire it after approved link/feature-parity review.

### Verification limits

This was a catalogue and aggregate-data inspection, not a live event-creation transaction test under each user role. No test event was inserted. No RPC, table, policy, grant, migration ledger, trigger, row or source file was changed. Function presence and ledger absence establish a provenance/reproducibility discrepancy, but do not establish the historical cause.

## 19. Historical Git provenance investigation — 6 December 2026

The repository history establishes the following sequence:

| Date / commit | Repository evidence | What it establishes |
|---|---|---|
| 28 November 2026 — 00800df53e929f1de19e9fc6b9ffc60160d2d62a | Added the Event Dynamics package, a seven-argument create_event_secure candidate, its PowerShell installer and README. The installer copies the migration into supabase/migrations but does not execute it; the README explicitly says it is not applied. The checkpoint events.html calls the seven-argument RPC. | The candidate package is not evidence that its SQL was installed in Staging. |
| 29 November 2026 — ae199e0b4095ffb639f315485ee8ece9f7c2a12b | Commit titled Add event pricing and simplify member signup. It changes events.html, join-church.html, signup.html and supabase/functions/member-signup/index.ts. Its events.html patch adds Free/Paid inputs, currency option loading, minor-unit validation and the ten-argument RPC payload. It adds or changes no SQL migration. | The frontend adopted the ten-argument pricing contract in Git without a matching SQL migration change in that commit. |
| 6 December 2026 — live Staging inspection | The database contains the ten-argument RPC, validated pricing constraints and pricing-aware event fields; the Staging migration ledger and its stored statement text contain no matching event-pricing SQL. | Live schema/function behavior is ahead of, or sourced outside, the tracked migration history inspected here. |

The Trial Balance/currency-catalogue commits (6e3c36a and 9e22a7d) add the ISO currency catalogue and Trial Balance migration. Their reviewed migration changes do not introduce the event pricing columns, event pricing constraints or create_event_secure RPC.

### Provenance conclusion

The seven-argument Event Dynamics candidate is not the source of the live ten-argument pricing-aware RPC. The 29 November frontend commit explains when the client began depending on pricing arguments, but it does not supply the corresponding server-side SQL. No matching event-pricing SQL was found in the Staging migration ledger statement text.

The historical origin of the live SQL remains **unproven**. Plausible explanations include an untracked SQL Editor execution, a separate artifact/backup or another migration workflow, but none is confirmed. Do not attribute the change to a particular person, tool or deployment without additional evidence.

### Next evidence sources

- Search the user's preserved Staging SQL exports, SQL Editor scripts, event dynamics review ZIPs and deployment backups for the exact ten-argument function body and both pricing constraint definitions.
- Search any archived branches or worktrees not present in the current Git object graph.
- Compare any recovered SQL byte-for-byte and semantically with pg_get_functiondef, constraint definitions, owner/ACL/search_path and dependent currency/authorization functions.
- If no source artifact can be recovered, classify the live event pricing implementation as an untracked deployed change and reconstruct it only as a newly reviewed forward migration after disposable-database validation.

