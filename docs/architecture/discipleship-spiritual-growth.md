# Discipleship & Spiritual Growth — Foundation Slice

Status: candidate workstream on work/discipleship-spiritual-growth-foundation-20270101, stacked on the M2/P3 Preview QA candidate. Not applied to Staging or Production.

## Outcome

Give each member a voluntary, branch-specific learning journey. A member can browse the pathways published by their currently selected branch, join one, work through ordered steps and privately record completion.

A Branch Admin or Pastor can create draft curriculum and publish it only to the branch they are authorized to serve.

## First-slice functionality

- Branch-published learning pathways with a title and plain-text description.
- Ordered steps of four types: Scripture, teaching, practice and reflection prompt.
- Optional Scripture references; curriculum text is authored by the church.
- Voluntary member enrollment.
- Personal step completion, reopening and automatic pathway completion.
- Draft creation, step authoring and publication by an authorized Branch Admin or Pastor.

Examples of church-authored pathways include new-believer foundations, baptism preparation and Bible-study journeys. These are examples, not automatically seeded programmes or claims of certification.

## Permission contract

- The existing M2 private.m2_finance_branch_member_is_active and private.m2_finance_user_has_branch_role helpers are the authority for current account, branch membership and role status.
- The existing branch subscription-entitlement helper is required for participation and administration.
- Only the exact branch's active branch_admin or pastor role can create, add steps to, publish or manage pathway drafts.
- Active members can list published curriculum and voluntarily enroll only in the branch selected by their current branch context.
- A member can read and update only their own enrollment and step progress.
- Organization-level Owner, Administrator or Auditor status does not grant access to a branch's curriculum or member progress by itself.
- No direct browser table reads or writes are permitted. All access uses narrowly scoped SECURITY DEFINER RPCs.
- Private schema tables have RLS enabled and no direct grants to anon, authenticated or service_role.

## Privacy and safeguarding contract

- Enrollment and step progress are personal spiritual-formation data.
- Individual enrollments, member identities and progress are never returned to branch administrators, Pastors, other members, organization roles or general search.
- No leader-facing individual-progress, roster or per-member completion RPC exists in this slice.
- Reflection is a curriculum prompt only. The application does not collect free-text spiritual journals, prayer disclosures, counselling narratives or private reflections.
- No discipleship records are sent to the BelieversMeet AI assistant, moderation classifier, public profiles, member directory or organization intelligence.
- Curriculum descriptions are displayed as plain text, not interpreted as HTML.
- Progress completion is self-attested by the member; this is not an assessment, accreditation or verified spiritual-outcome measure.
- A user's existing records remain branch-bound. There is no cross-branch transfer or organization-wide enrollment visibility in this slice.

## Explicitly deferred

Mentor matching/relationships, mentor notes, assessments/quizzes, Scripture plan scheduling, baptism approval, certificates, attendance linkage, leader dashboards and aggregate analytics are separate future slices. They require their own consent, privacy, retention and acceptance designs.

## Data model

All records are in the private schema:

- discipleship_pathways: branch curriculum and publication lifecycle.
- discipleship_pathway_steps: ordered church-authored learning steps.
- discipleship_enrollments: one voluntary enrollment per member and pathway.
- discipleship_step_progress: private per-enrollment step completion.

Composite foreign keys bind each step and progress record to the same pathway. Unique constraints prevent duplicate enrollments and duplicate step ordering.

## RPC surface

- discipleship_list_pathways(uuid)
- discipleship_list_managed_pathways(uuid)
- discipleship_create_pathway(uuid,text,text)
- discipleship_add_pathway_step(uuid,integer,text,text,text,text)
- discipleship_publish_pathway(uuid)
- discipleship_join_pathway(uuid)
- discipleship_get_my_pathway_progress(uuid)
- discipleship_set_my_step_progress(uuid,uuid,boolean)

The browser uses only these RPCs for pathway and progress data. Each RPC independently checks the actor, current branch, active membership, entitlement and role/ownership.

## Candidate files

- Migration: supabase/migrations/20270101100000_discipleship_spiritual_growth_foundation.sql
- Member and branch manager page: discipleship.html
- Browser client: js/discipleship.js
- Static contract: tests/discipleship-spiritual-growth.static.test.cjs
- PostgreSQL 17 runtime contract: tests/discipleship-spiritual-growth.postgres.sql
- Workflow: .github/workflows/discipleship-spiritual-growth-postgres17.yml

## Roadmap naming note

The new product proposal supplied for this workstream names Discipleship Academy as P4. The repository's existing docs/PRODUCT_ROADMAP.md currently labels P4 as Ministry and Service Operations. This candidate intentionally uses the feature name rather than changing the existing P4 numbering. The roadmap should be reconciled in a separate, deliberate product decision.
