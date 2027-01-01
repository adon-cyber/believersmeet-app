# Benevolence & Community Outreach — Foundation Slice

Status: candidate workstream on work/benevolence-community-outreach-foundation-20270101, stacked on the Discipleship PR #173 line. Not applied to Staging or Production.

## Outcome

Give each church branch a confidential, auditable workflow to coordinate practical assistance and community outreach while preserving beneficiary dignity, separating casework from Finance and preventing sensitive case details from leaking into general church administration.

## First-slice workflow

1. A current active branch member submits a support request against an active branch programme.
2. An authorized Branch Admin or Pastor can create an external community referral, assign an active branch member as caseworker and review the branch queue.
3. The assigned caseworker or branch manager records a structured assessment and prepares one or more support awards.
4. A different authorized Branch Admin or Pastor approves or declines the assessed case. The applicant, referrer and latest assessor cannot decide their own case.
5. Approved non-cash support is distributed and recorded with recipient confirmation or an active branch witness.
6. Approved financial support creates an anonymous Finance handoff. An assigned Finance user processes it through the existing Accounting journal workflow, posts the journal, and links the posted journal using the non-sensitive case reference.
7. A case becomes fulfilled when every approved award has been fully delivered.

## Permission contract

- All beneficiary and case records are stored in the private schema with RLS enabled and forced, and no direct table grants to PUBLIC, anon, authenticated or service_role.
- Every browser operation goes through an authenticated SECURITY DEFINER RPC.
- Branch Admins and Pastors may manage the branch programme, refer cases, assign caseworkers, assess/approve as distinct actors, and supervise branch case records.
- A caseworker may see only cases explicitly assigned to them (unless they separately hold a Branch Admin/Pastor role).
- An applicant may see only their own case references and status summary.
- An active branch member can be assigned as a caseworker by an authorized Branch Admin or Pastor. Assignment is explicit and auditable.
- Organization-level Owner, Administrator, Auditor, and Finance Viewer status alone does not grant access to beneficiary case details.
- Finance handoff listing requires the branch's Accounting journal and fund read permissions.
- Linking a posted journal requires the branch's accounting.journals.post permission.
- Finance handoff RPCs return only an anonymous case reference, approved amount/currency, Accounting fund/department labels and handoff state. They never return beneficiary name, contact, applicant profile, case summary, assessment notes, assignment roster or case ID.

## Accounting integration contract

- A financial award must use the branch's configured functional currency, a currently supported ISO currency precision and an active fund belonging to the same branch.
- A selected department must belong to the same branch and requires its own Finance read permission.
- Approval creates an anonymous Finance handoff; it does not create a journal, initiate a provider call or send funds.
- Finance must create, approve and post a journal through the existing Accounting workflow.
- Journal linking verifies that the journal belongs to the same branch, is posted, uses the handoff currency, contains the anonymous case reference in its description, and carries an expense debit for the selected fund equal to the approved amount.
- The handoff is marked ledger_recorded, not paid. A separate distribution record is still required to confirm actual delivery.
- No Pesapal or other payment integration is invoked in this slice.

## Privacy and safeguarding

- The UI explicitly excludes medical/clinical records, child-protection/safeguarding disclosures, counselling notes, emergency reports, identity-document images and highly sensitive unnecessary details.
- There are no file uploads in this slice.
- Case summaries and restricted assessment notes are visible only to the applicant (status summary only), the assigned caseworker and authorized Branch Admins/Pastors. Finance never sees them.
- Distribution records capture quantity/amount, method, recipient confirmation or an active branch witness, optional short note, actor and timestamp.
- An append-only private audit table captures programme, submission, assignment, assessment, award, decision, distribution and Finance journal-link actions. Audit metadata contains IDs/categories/references, not beneficiary narratives.
- No AI assistant, moderation classifier, public profile, member directory, pastoral-care module or organization-intelligence RPC receives Benevolence case data.

## Candidate data model

- private.benevolence_programmes — branch-owned programme and active/paused/archived status.
- private.benevolence_cases — member request or staff referral, beneficiary contact fields, category, urgency, summary and lifecycle.
- private.benevolence_case_assignments — explicit branch caseworker assignments and revocation history.
- private.benevolence_assessments — structured recommendation, eligibility basis and restricted notes.
- private.benevolence_awards — proposed/approved cash or non-cash assistance.
- private.benevolence_finance_handoffs — anonymous Accounting handoff with a posted journal link.
- private.benevolence_distributions — partial/full goods, service or financial delivery confirmations.
- private.benevolence_audit_log — append-only action history.

Composite foreign keys keep programmes, cases, awards, funds, departments, distributions and journal references within the same church branch.

## RPC surface

- benevolence_list_programmes / benevolence_create_programme
- benevolence_submit_request / benevolence_create_referral
- benevolence_list_my_cases / benevolence_list_staff_cases / benevolence_list_caseworkers
- benevolence_assign_caseworker / benevolence_assess_case / benevolence_create_award
- benevolence_decide_case / benevolence_list_case_awards / benevolence_record_distribution
- benevolence_list_financial_options / benevolence_list_finance_handoffs / benevolence_link_posted_journal
- benevolence_close_case

## Explicitly deferred

Recurring grants, eligibility scoring/automation, cash-payment provider integrations, inventory procurement, donor/beneficiary matching, attachments/document storage, multi-branch pooled funds, external partner portals, analytics and AI recommendations require separate design, consent, financial controls and acceptance.

## Candidate files

- Migration: supabase/migrations/20270101110000_benevolence_community_outreach_foundation.sql
- Member/manager/Finance workspace: benevolence.html
- Browser client: js/benevolence.js
- Static contract: tests/benevolence-community-outreach.static.test.cjs
- PostgreSQL 17 runtime: tests/benevolence-community-outreach.postgres.sql
- Workflow: .github/workflows/benevolence-community-outreach-postgres17.yml
