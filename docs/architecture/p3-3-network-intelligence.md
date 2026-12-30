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

## P3.3-B — Event and Ministry Programme activity

The second slice extends the same read-only dashboard through a separate RPC and additive migration:

- Migration: `supabase/migrations/20261230160000_p33_event_programme_intelligence.sql`
- RPC: `public.get_my_organization_activity_intelligence(uuid, integer)`

### Event measures

- Event records scheduled in the previous 90 days and the upcoming 90 days.
- Distinct currently eligible network members with confirmed registrations for those events.
- Monthly event volume and confirmed member registrants.

A registration counts only when it is a free registration (`is_free = true`) or when its linked ticket order is authoritatively `COMPLETED` and `ISSUED` with an issue timestamp. Pending, failed, reversed, refunded, revoked or otherwise unissued ticket orders are excluded. Registrants must be active, unblocked, currently eligible members of the exact approved branch that owns the event. Guest rows and organization-only users without that branch membership are not included.

These are registration measures, not check-in attendance. Event payment amounts, currency, transaction data, ticket references and attendee identities are never returned.

### Programme measures

- Count of dated upcoming and undated/recurring programmes across approved branches.
- Distinct eligible network members with an `attending` RSVP for those programmes.
- Monthly programme publication volume.

Only a current `attending` RSVP from an active eligible member of the exact programme branch is included. RSVP participant counts are ten-person bands; activity counts below three are suppressed.

The current `rsvps` schema does not contain an RSVP timestamp. The dashboard therefore does not fabricate a monthly RSVP trend from programme creation dates; it reports a separate programme publication trend instead. RSVP counts indicate expressed interest, not proof of attendance.

### Output and privacy

No event or programme IDs, titles, branch IDs/names, member IDs/names/emails, individual registrations, individual RSVPs, payment details or free-text data appear in the RPC response. All output remains organization-wide aggregate data and uses the same Owner/Administrator/Auditor permission check as P3.3-A.

## P3.3-C — Leadership Report Centre

The report-centre slice adds presentation and print controls to the existing read-only aggregate endpoints. It does not add reporting tables, materialized views, exports of source rows or additional permissions.

- Leaders can select a 3-, 6-, 9- or 12-month trend period.
- The selected period is passed to both membership/attendance and event/programme analytics RPCs; the dashboard refreshes all trend panels together.
- The report heading shows the selected organization, reporting period and generation time.
- The Print Leadership Report action calls the browser print dialog for the currently loaded aggregate report. It does not fetch or construct a separate export.
- The A4 print layout hides navigation, filters and action controls, keeps the aggregate report sections, and avoids splitting cards across pages where possible.
- The same privacy thresholds, role checks and server-side suppression apply to screen and print output.
- The print report includes aggregate membership, Groups, attendance, Events and Ministry Programme sections. It contains no individual rows, member information, branch-level comparisons, payments or pastoral content.

A report is enabled for printing only after both read-only report calls return successfully. The print layout is presentation-only; browser acceptance remains gated on a working Preview deployment.

## Next release gates

1. Pass static and PostgreSQL 17 tests on GitHub Actions.
2. Add the responsive organization-intelligence workspace and server-gated navigation.
3. Validate the Owner, Administrator and Auditor role matrix, with Finance Viewer, Branch Admin, blocked account, unrelated organization and small-network denial cases.
4. Complete browser acceptance after P3.1/P3.2 dependencies pass and a Preview deployment is available.
5. Apply migrations to Staging only after separate explicit authorization; Production remains untouched.
