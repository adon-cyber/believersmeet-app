# P3.3 — Network Intelligence

Status: P3.3-A candidate on \`work/p3-3-network-intelligence-20261230\`, based on the P3.2/P3.1 candidate chain. Not applied to Staging or Production. Not deployed.

## P3.3-A outcome

Deliver an organization-wide intelligence dashboard for leadership using existing M2 membership, Groups and private Attendance data. It is a read-only aggregate model; it does not create a new reporting warehouse or change any existing data.

The first slice includes:

- Approved branch count.
- Unique active organization members (deduplicated across multiple branch memberships).
- Network group count and distinct approved group participants.
- Distinct active members marked present/late in closed attendance sessions over the last 90 days.
- Present/late share of recorded attendance marks (clearly labelled as a mark share, not a roster attendance rate).
- Six-to-twelve-month trends for active member joiners and attendance participants.

Event participation, finance dashboards and branch-by-branch comparisons are deliberately not included in this initial slice. Event reporting can be added as a separate slice after its source schema and privacy rules are reviewed. No financial amounts or payment data are part of P3.3-A.

## Permission contract

Only active, unblocked Organization Owners, Administrators and Auditors may view organization intelligence. The account must also have active organization membership and current M2.4 eligibility snapshots.

Finance Viewer and branch-only roles do not receive this organization-wide analytics permission. The options RPC and the summary RPC independently enforce the same permission check. A caller cannot substitute another organization's ID.

## Privacy contract

- All metrics are organization-wide; no branch names, IDs or per-branch rows are returned.
- No member IDs, names, emails, group names, rosters, individual attendance rows or free-text records are returned.
- Active members are deduplicated across all eligible branches.
- Membership and group participant counts require at least 10 distinct eligible people to be displayed and are returned in fixed ten-person bands (for example, 20–29), not as exact counts.
- Attendance participant metrics and monthly trend cells require at least 10 distinct eligible attendees; smaller cohorts return a null value and a suppression flag. Visible participant counts are returned in ten-person bands.
- Present/late share is rounded to the nearest five percentage points to make single-mark changes less revealing.
- Group totals are suppressed when fewer than 3 groups exist.
- The dashboard displays the suppression rule to readers; privacy is enforced in SQL, not only in JavaScript.
- No donation, payment, settlement, accounting journal, finance or Pastoral Care data is read.

## Candidate files

- Migration: \`supabase/migrations/20261230150000_p33_network_intelligence_foundation.sql\`
- PostgreSQL 17 fixture: \`tests/p3_3_network_intelligence.postgres.sql\`
- Static privacy/UI contract: \`tests/p3-3-network-intelligence.static.test.cjs\`
- CI workflow: \`.github/workflows/p3-3-network-intelligence-postgres17.yml\`

## Workspace

The P3.3-A dashboard is implemented in:

- `organization-intelligence.html`
- `js/organization-intelligence.js`
- `js/workspace-nav.js` (separate server-backed navigation gate)

The workspace calls only the two read-only analytics RPCs. It does not query profile, group, branch or attendance tables directly. The UI displays people-based results as ten-person bands and marks all suppressed cells explicitly. Attendance mark share is displayed rounded to five percentage points.

## Next release gates

1. Pass static and PostgreSQL 17 tests on GitHub Actions.
2. Add the responsive organization-intelligence workspace and server-gated navigation.
3. Validate the Owner, Administrator and Auditor role matrix, with Finance Viewer, Branch Admin, blocked account, unrelated organization and small-network denial cases.
4. Complete browser acceptance after P3.1/P3.2 dependencies pass and a Preview deployment is available.
5. Apply migrations to Staging only after separate explicit authorization; Production remains untouched.
