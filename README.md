# BelieversMeet

BelieversMeet is a church-centred digital community and church operations platform. Its Staging implementation combines public church discovery, member accounts, church workspaces, community and discipleship features, events, giving, communications, video calling, administration, and church financial management.

## Start here

The maintained system handbook is in [docs/README.md](docs/README.md). It explains the product, architecture, feature areas, data and security model, integrations, deployment operations, and the current release boundary.

## Technical baseline

- Multi-page application: standalone HTML pages, vanilla JavaScript, shared CSS and navigation.
- Hosting and server-side HTTP endpoints: Vercel.
- Identity, PostgreSQL database, row-level security, file storage and Edge Functions: Supabase.
- Payments: Pesapal integration for giving and a separately gated event-ticket flow.
- Video calling: Agora RTC token services.
- Sermon/video discovery: YouTube search integration.
- Accounting: church-scoped double-entry ledger, journal workflows, budgets, periods, currency catalogue and reporting.

## Branch and release discipline

- The Staging branch is the integration branch for active development and verification.
- Main is the release branch; it must not be modified or deployed as part of Staging-only work.
- Production and Staging are separate Supabase projects and separate Vercel environments.
- Documentation or code on a work branch is not automatically a Staging release or a Production release.
- No Production deployment, database migration, data change, or merge is authorised by this documentation.

**Documentation baseline:** Staging source commit c56312f9340277c75a2ca2aa6114f67e72340f8e (12 December 2026), supplemented by explicitly dated deployment and open-work evidence checked on 15 December 2026.

See [the handbook index](docs/README.md).