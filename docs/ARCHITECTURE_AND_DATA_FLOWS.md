# BelieversMeet — Architecture and Data Flows

## 1. Architectural style

BelieversMeet is a multi-page application (MPA). Its user interface is made from standalone HTML pages in the repository root, with vanilla JavaScript modules and shared CSS. It is not a client-side SPA framework. A user moves between page URLs such as feed.html, events.html, giving.html, accounting.html and super-admin.html; each page loads the shared Supabase client and relevant feature scripts.

Vercel serves the static application and executes Node.js serverless functions in api/. Supabase provides hosted authentication, PostgreSQL, Row Level Security (RLS), object storage and Deno Edge Functions. External providers supply payment processing, real-time audio/video and YouTube search.

## 2. High-level architecture

```mermaid
flowchart TB
  User[Guest / Member / Church Admin / Super Admin] --> Browser[Browser: HTML pages + vanilla JS + CSS]
  Browser -->|Public key and user JWT| Auth[Supabase Auth]
  Browser -->|RLS-scoped queries and RPCs| DB[(Supabase PostgreSQL)]
  Browser -->|Authorised object access| Storage[Supabase Storage]
  Browser -->|JWT-protected invocation| Edge[Supabase Edge Functions]
  Browser -->|HTTPS requests| Vercel[Vercel static host + API functions]
  Vercel -->|Server-side admin client / user context| DB
  Vercel -->|Payment API and status verification| Pesapal[Pesapal]
  Edge -->|Short-lived RTC tokens| Agora[Agora RTC]
  Edge -->|Search proxy| Vercel
  Vercel -->|Server-side API key| YouTube[YouTube Data API]
  DB --> Realtime[Supabase Realtime]
  Realtime --> Browser
```

## 3. Frontend layers

### HTML pages
Root-level HTML files are page entry points. Major examples include index.html, login.html, signup.html, register-church.html, feed.html, profile.html, church-dashboard.html, admin.html, super-admin.html, events.html, giving.html, accounting.html, groups.html, chat.html, group-chat.html, video-call.html and group-video-call.html.

### JavaScript
- js/supabase-config.js creates the shared browser client and exposes window.supabaseClient and window.sbClient compatibility aliases.
- js/auth-guard.js waits for client setup, reads the Auth session, retrieves the canonical profile and checks platform Super Admin status through a database RPC before applying page-routing rules.
- js/workspace-nav.js renders the common authenticated workspace shell and builds the menu from profile, church-content-management and accounting permission checks.
- js/church-branding.js applies the current church identity and provides an initials fallback.
- js/notifications.js provides the notification bell, unread count, read-state updates and realtime subscription behavior.
- Feature files such as feed.js, public-church.js, super-admin.js, super-admin-billing.js, accounting-journals.js and accounting-budgets.js contain domain-specific browser behavior.

### Styling and libraries
Tailwind CSS is loaded from its CDN on pages that use it. The site also retains shared custom CSS, some legacy Bootstrap utilities/components, icon/font libraries and page-specific styles. This is a gradual multi-page codebase, so style conventions are not completely uniform across all pages.

## 4. Build and runtime

package.json declares ES module mode and @supabase/supabase-js. The Vercel build command runs npm run build, which calls scripts/generate-supabase-config.js. That script requires VERCEL_ENV to be preview or production, selects the matching public Supabase URL and publishable key, validates the URL against the expected project for that environment, and writes the browser configuration file.

The generated browser configuration contains a publishable Supabase key, not the service-role key. Publishable keys are intended for browser use; the database must still protect data with RLS and safe server/database operations. Service-role credentials are server-side only.

The Vercel configuration uses the repository root as the output directory. Root HTML/CSS/JS/assets are served as the static web application; api/*.js are Vercel API routes.

## 5. Backend layers

### Supabase Auth
Auth owns user identity and sessions. auth.users.id is the canonical UUID referenced by public.profiles.id. Browser sessions are obtained through the Supabase client. Server endpoints that act for a user must verify the bearer token and preserve the user's authorization context where the database RPC requires auth.uid().

### PostgreSQL
The database owns persistent business records and authoritative permission logic. Important patterns include:
- Foreign-key relationships connecting users, churches and business records.
- RLS policies for direct browser data access.
- Narrow RPCs for sensitive transitions such as church approval, role changes, membership, event registration, event check-in and accounting journal workflow.
- Private schemas for privileged allowlists, rate-limit material and internal check-in data.
- Triggers for user-profile creation, audit history, status timestamps, updated-at values and workflow enforcement.

### Supabase Storage
Storage contains uploaded and published media/document objects. Access is governed by bucket configuration and Storage object policies. Church application evidence and sensitive event-attendee photos require private authorization paths; a Storage policy should not directly bypass RLS by making an unsafe read of a restricted churches table.

### Supabase Edge Functions
The configured functions include:
- member-signup — member registration path with request/origin controls and server-side privileged Auth creation.
- agora-token — authorises a direct-call participant and creates a short-lived Agora RTC token.
- group-agora-token — authorises a group-call participant/session and produces a short-lived token.
- youtube-search — authenticated search proxy path that forwards a bounded query to the Vercel YouTube API route.

### Vercel API routes
The api/ folder contains:
- pesapal-checkout.js — donation checkout.
- pesapal-verify.js — donor-initiated transaction status verification.
- pesapal-ipn.js — Pesapal server notification handling and verification.
- pesapal-settings.js — authorised church/platform configuration and merchant IPN setup.
- pesapal-event-ticket-checkout.js — gated paid event-ticket order creation.
- pesapal-event-ticket-verify.js — gated provider verification, accounting capture and ticket fulfilment.
- youtube-search.js — YouTube Data API proxy; its API key remains server-side.

## 6. Trust boundaries

```mermaid
flowchart LR
  subgraph Client["Untrusted client boundary"]
    UI[Browser and submitted form fields]
  end
  subgraph Server["Server-controlled application boundary"]
    API[Vercel API routes]
    EF[Supabase Edge Functions]
  end
  subgraph Database["Database-controlled boundary"]
    RLS[RLS policies and SQL RPCs]
    Priv[Private schema and privileged routines]
  end
  Provider[External providers]
  UI -->|User JWT and request| API
  UI -->|Authenticated invocation| EF
  API --> RLS
  EF --> RLS
  RLS --> Priv
  API <--> Provider
  EF <--> Provider
```

A browser-supplied church ID, role, amount, payment status or permission flag must not be trusted just because the UI displayed it. The server/database re-derives identity and authority, validates target church and permitted amount/currency, and controls irreversible actions. Secrets and privileged provider credentials stay server-side.

## 7. Main data flows

### A. Sign-in and page access
1. The browser Supabase client restores or obtains the Auth session.
2. The shared auth guard retrieves the user's profiles row.
3. Platform Super Admin status is obtained through is_super_admin(); a browser-side role label alone is insufficient.
4. The page guard applies routing/visibility behavior.
5. Database RLS and RPC checks still protect data and writes. A permitted menu item is not the security boundary.

### B. Church application
1. A guest enters church details and the Church Admin email.
2. The verification process establishes the authenticated identity using the one-time OTP.
3. The application submission RPC validates the authenticated applicant and records the pending application.
4. Optional evidence documents are stored through the application-specific Storage authorization path.
5. Super Admin review RPCs perform approval, rejection or request-for-changes transitions.
6. Approval enables the church-approved lifecycle and appropriate membership/join-code workflow; review history and notifications provide a trace.

### C. Donation payment

```mermaid
sequenceDiagram
  participant Donor
  participant Browser
  participant API as Vercel Pesapal API
  participant DB as Supabase DB
  participant Pay as Pesapal
  Donor->>Browser: Select receiving church and amount
  Browser->>API: Checkout request plus optional user JWT
  API->>DB: Verify donor, recipient, church approval and merchant setup
  API->>Pay: Authenticate and submit order
  Pay-->>API: Tracking ID and payment redirect
  API->>DB: Save transaction reference and pending state
  API-->>Browser: Redirect URL and transaction reference
  Pay->>API: IPN with transaction identifiers
  API->>Pay: Verify provider status and transaction identity
  API->>DB: Update verified status and eligible accounting capture
  Donor->>Browser: Return and request status check
  Browser->>API: Verify tracking ID
  API-->>Browser: Pending / completed / failed / reversed / provider review
```

For donations, an affiliated member's church is authoritative. A guest or member with no church affiliation can select an approved receiving church, but the API validates approval and that church's own Pesapal setup. A browser-supplied alternate church cannot override an existing member affiliation.

### D. Paid event ticket
The event-ticket path is separate from donation checkout. The server uses a request-scoped database client with the verified member JWT when invoking the checkout-order RPC. It checks release flags, event/ticket identity, price/currency precision, merchant configuration and accounting readiness before submitting to Pesapal. The verified provider result is saved and passed through the deferred-revenue accounting outcome. A ticket is issued only after payment and the required accounting outcome are accepted. Ambiguous post-submission timeouts must not cause a duplicate payment order.

The current Staging source restricts paid event-ticket checkout and verification to Vercel Preview and explicit server-side release flags. This is not evidence of Production availability.

### E. Accounting journal workflow
1. The browser reads church-scoped accounting records under RLS.
2. It retrieves effective permission keys for the signed-in user and church.
3. Journal changes use database RPCs rather than direct browser table writes.
4. The database enforces the workflow: draft, submitted, approved, posted, reversed or voided as allowed.
5. Posted journals are protected from arbitrary mutation; reversal is a distinct controlled operation.
6. Budget and period workflow is similarly permission-controlled.

### F. Video calling
The browser requests a call invitation/session and invokes the appropriate JWT-protected Edge Function. The function checks identity, invitation/session membership and relevant state, derives a provider channel/UID, and signs a short-lived Agora token. The Agora app certificate is never returned to the browser. A local camera preview is not proof that remote audio/video is working.

## 8. Realtime behavior

Supabase Realtime is used where a live experience is required, including notification changes and chat/call-related updates. Realtime subscriptions are a delivery mechanism, not an authorization substitute: underlying table policies, membership checks and call-session RPC/token checks remain decisive.

## 9. Architecture constraints and trade-offs

- The MPA is straightforward to host and change page-by-page, but shared scripts and contracts must remain compatible across many HTML files.
- Shared navigation is assembled dynamically; individual pages may still contain legacy navigation or older CSS conventions.
- Tailwind CDN reduces build complexity but is not a bundled production CSS pipeline.
- There is no evidence in package scripts of a full frontend bundler, TypeScript app build or end-to-end test harness for the HTML application.
- Database functions and policies carry significant business logic. SQL migrations must be reviewed and reconciled with the target environment before application.
- A successful API response, browser callback or static test is not a substitute for provider verification, database state validation or manual browser acceptance.

For exact request fields, methods, auth modes and response contracts, use API_CONTRACT_CATALOG.md. The live Staging Edge Function versions and current database function grants are captured there and in RPC_CATALOG.md.
