# P4.5 — Discipleship Leadership and Progress Intelligence

**Status:** Implementation candidate; draft PR only.  
**Parent:** P4.4 Discipleship Pathways and Learning Progression.  
**Release rule:** No Staging/Production migration, deployment, merge or stable-alias change is authorized by this tranche.

## Purpose

Give a church's authorized branch leadership a clear view of how published discipleship pathways are progressing, without turning the Academy into a member surveillance or spiritual-ranking system.

## Report scope

- One selected, approved branch at a time.
- Only an active Branch Admin or Discipleship Coordinator can access the report.
- Fixed rolling 90-day reporting window, avoiding user-selectable overlapping windows.
- Only pathway enrolments created during that window and still eligible in the exact branch are included.
- Archived pathway publications remain reportable for existing learners' history; the report never joins across branches.

## Metrics

For each pathway publication/version with at least ten currently eligible learners enrolled in the reporting window, leaders see:
- eligible learner count;
- active and completed pathway learner counts;
- pathway completion percentage;
- ordered milestone totals, including started/completed aggregate learner counts and milestone completion percentage.

Pathway cohorts below ten eligible learners return only pathway title/version, suppressed=true, and the minimum cohort threshold. No pathway counts or milestone breakdowns are returned for those cohorts.

## Privacy boundaries

The report never returns member IDs, names, email/phone, individual course enrolments, lesson records, assessment answers, assessment score details, mentor relationships, group participation or pastoral/counselling notes.

The threshold follows the Academy's existing P4.3-B aggregate-reporting rule. These figures describe learning activity only; they do not represent faith, spiritual maturity, leadership suitability or a ranking of members/churches.

## Governance and security

- Branch scope is resolved server-side from the requested approved branch.
- Access is restricted to the exact branch's current Branch Admin/Discipleship Coordinator assignment.
- auth.uid() is the only actor source.
- Reporting RPC is SECURITY DEFINER with an empty search path, and is executable only by authenticated.
- No private tables are granted to browser roles and no new data table is introduced.
- The UI renders only aggregate RPC data and follows the selected active branch.

## Acceptance gates

1. Full M2 → P3 → P4.0 → P4.4 → P4.5 PostgreSQL 17 replay passes.
2. Branch manager can read the exact branch report.
3. Blocked/unassigned account is rejected.
4. Cohorts below ten current eligible learners have all metric and milestone counts suppressed.
5. No member identifiers, names, contact data, assessment answers or mentorship/pastoral data appear in output.
6. Anonymous access is denied; authenticated-only function grant is verified.
7. Static tests verify empty search path, SECURITY DEFINER, branch permission, 90-day fixed window, suppression and safe DOM.
8. Leadership dashboard updates when active branch context changes.

## Not in scope

- Individual learner monitoring or lists of who has/has not completed a pathway.
- Member-level intervention queues, attendance scoring, faith/spiritual maturity scores or predictive rankings.
- Organization-wide or network roll-ups.
- Assessment-answer, average score or mentor relationship reporting.
- Public reporting, downloadable member records or public leaderboards.
- Automated nudging or messaging. Those require their own consent and pastoral-governance design.

## Release controls

This candidate is isolated in its own draft PR stacked on P4.4. No P4.5 migration is applied to Staging or Production. No deployment, stable alias, hosted configuration or secret is changed.
