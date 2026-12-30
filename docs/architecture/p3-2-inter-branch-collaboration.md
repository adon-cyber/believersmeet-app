# P3.2 — Inter-Branch Collaboration

Status: P3.2-A backend candidate on \`work/p3-2-inter-branch-collaboration-20261230\`, based on P3.1 candidate commit \`d17f9eeee5fb6367e2c23088bcd8bb4858b1fd2d\`. Not applied to Staging or Production. Not deployed.

## Outcome

Give branches in the same organization a controlled way to propose and coordinate a shared ministry initiative without making branch records visible or editable across the network.

The first slice is a metadata-only Branch Collaboration Hub. Supported categories:

- Joint worship services.
- Community outreach.
- Ministry training.
- Shared ministry programmes.
- Voluntary resource-sharing proposals.

A host branch can invite between one and nineteen partner branches. A partner branch must explicitly accept or decline. A proposal becomes active after at least one partner accepts. If all partners decline, the proposal closes as declined. The host can cancel a pending/active proposal or complete an active proposal with a reason.

## Permission contract

- Uses the existing M2 organization, branch membership and role assignment tables. It does not create a second identity or role model.
- The signed-in actor must be active, unblocked and have current organization/branch eligibility snapshots.
- An Organization Owner may oversee and originate organization-wide collaboration metadata for an approved branch.
- An Organization Administrator must have an explicit active Branch Admin assignment in the exact branch where they act.
- Branch Admin, Pastor, Deacon, Group Leader and Event Manager can create, view or close collaboration metadata only when they are explicit active and approved members of a participating branch.
- Accept/decline requires an explicit active branch membership and branch role in the exact invited branch. An Organization Owner cannot accept for a branch whose leaders have not responded.
- A participant in one branch cannot respond for another branch.
- A member with no branch leadership assignment cannot view or respond to collaboration proposals.

## Data and security boundaries

- Collaboration and participant records live in the private schema, use forced RLS, and have no direct table grants to browser or service roles.
- Browser operations are exposed only through SECURITY DEFINER RPCs with an empty search path.
- The read projection returns collaboration title, summary, category, schedule, branch names and response state only.
- No member lists, member transfers, donor data, donations, accounting journals, payment records, settlement data, Pastoral Care cases or confidential follow-up notes are copied or exposed.
- Every create, partner response, completion and cancellation writes a metadata-only event to the existing private organization audit log. P3.1 governance history remains permission-filtered and does not expose arbitrary audit JSON.
- Organization and branch IDs are checked against the same organization. A cross-organization invitation is rejected.
- The maximum partner count is bounded at nineteen and list pages are bounded to 100 rows.

## Candidate files

- Migration: \`supabase/migrations/20261230140000_p32_inter_branch_collaborations.sql\`
- PostgreSQL 17 fixture: \`tests/p3_2_inter_branch_collaboration.postgres.sql\`
- Static security contract: \`tests/p3-2-inter-branch-collaboration.static.test.cjs\`
- CI workflow: \`.github/workflows/p3-2-inter-branch-collaboration-postgres17.yml\`

## Release gates and next slices

P3.2-A is backend foundation only. Before calling the feature user-ready:

1. Pass the PostgreSQL 17 runtime fixture and static security contract on GitHub Actions.
2. Add the responsive Branch Collaboration workspace and navigation in a separate P3.2-B slice, using only the four RPCs.
3. Add browser acceptance for host, invited branch leader, ordinary member, blocked account and cross-organization denial.
4. Keep P3.1 and the M2 migrations as candidate dependencies until their own Preview and release gates pass.
5. Do not apply migrations to Staging or Production without separate explicit authorization.

This work does not change the existing Event, Finance, Giving, Attendance, Groups or Pastoral Care record ownership and permissions.
