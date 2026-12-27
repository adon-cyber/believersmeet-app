# Pastoral Care retention scheduler — Staging runbook

## Scope and current state

This runbook applies to **BelieversMeet-Staging** only. Production has not been changed.

The database-owned retention runner is `public.run_pastoral_care_retention_job()`. Its EXECUTE permission is revoked from `PUBLIC`, `anon`, `authenticated` and `service_role`; it is owned by `postgres`. The runner temporarily supplies the service-role claim only for the two internal retention RPCs, restores the request claims before returning, and performs a bounded purge of up to 2,000 expired requests.

No service-role key is stored in frontend code, SQL text, a URL, or a GitHub secret.

## Applied, versioned migrations

| Version | Migration |
|---|---|
| `20261226063628` | `pastoral_care_intake_foundation` |
| `20261226063641` | `pastoral_care_retention_scheduler_runner` |
| `20261226063704` | `pastoral_care_retention_cron_job` |

These filenames must remain aligned with the versions in `supabase_migrations.schema_migrations`. The Cron job is already registered by the third migration. Do not manually call `cron.schedule` again in Staging; the job name is case-sensitive and duplicate registration can replace the existing schedule.

## Staging schedule

- Job: `believersmeet-pastoral-care-retention`
- Schedule: `0 */6 * * *` — 00:00, 06:00, 12:00 and 18:00 UTC.
- Database timezone: GMT/UTC.
- Job role: `postgres`.
- Job state at rollout: active.

The job calls `public.run_pastoral_care_retention_job()`. The runner uses row locking with `SKIP LOCKED`; each run is bounded to 2,000 records and can continue with the next batch in the following six-hour window.

## Initial heartbeat verification

The first manual invocation of the trusted runner completed successfully and returned `0` expired requests purged. It attested the scheduler and refreshed the readiness heartbeat at **2026-12-26 06:37:11 UTC**. The database readiness check is true and the count of enabled church intake policies is zero.

To verify readiness without selecting case data:

```sql
SELECT is_configured, last_successful_run_at,
       last_successful_run_at >= statement_timestamp() - interval '48 hours' AS heartbeat_fresh,
       public.is_pastoral_care_retention_ready() AS retention_ready
FROM public.pastoral_care_retention_scheduler_state
WHERE id = 1;

SELECT jobname, schedule, username, active
FROM cron.job
WHERE jobname = 'believersmeet-pastoral-care-retention';

SELECT d.status, d.start_time, d.end_time
FROM cron.job j
JOIN cron.job_run_details d ON d.jobid = j.jobid
WHERE j.jobname = 'believersmeet-pastoral-care-retention'
ORDER BY d.start_time DESC
LIMIT 5;

SELECT count(*) AS enabled_church_intake_policies
FROM public.pastoral_care_intake_policies
WHERE is_enabled IS TRUE;
```

The initial direct invocation verifies the database-owned runner and heartbeat. The recurring job's own first scheduled execution should also be checked in `cron.job_run_details` after its next schedule boundary; do not report an automatic Cron run as successful until that row shows `succeeded`.

## Church intake activation

A fresh scheduler heartbeat only satisfies the technical readiness gate; it does **not** enable member intake. Each church remains disabled until its own authorized Church Admin has reviewed the consent text, retention period and active same-church Pastor recipients, then explicitly enables the policy. Do not enable a church as a deployment smoke test.

The initial Staging rollout has no configured Pastor routes and no pastoral-care case data. Browser/mobile acceptance of the matching Preview branch is also still required before calling the member workflow ready.

## Fail-closed behaviour

- Missing job or heartbeat older than 48 hours: member intake is masked as disabled and the server rejects new submissions.
- First successful run after a missing/stale heartbeat: all previously enabled church policies are forced off; each Church Admin must explicitly re-enable after reviewing the policy and routes.
- Scheduler disablement: clears readiness and disables all church intake policies.
- Failed purge: does not refresh the heartbeat; readiness closes when the last successful run becomes older than 48 hours.

Do not test purge deletion using real Staging pastoral-care data. The disposable PostgreSQL 17 runtime fixture covers deletion eligibility, per-request retention snapshots, metadata-only audit and role isolation.


## P2.2 appointment and reminder schedule — Staging

P2.2 migration `20261226073500_pastoral_care_p2_2_appointments_reminders_notes.sql` is applied to **BelieversMeet-Staging**. It creates four RLS-enabled tables for appointments, restricted follow-up notes, reminder queue entries and metadata-only workflow audit. Direct table access is revoked from application roles. The six user-facing RPCs are executable by authenticated users and enforce exact active assignment, membership, church and role checks inside the database.

The database-owned reminder worker is `public.run_pastoral_care_appointment_reminder_job()`, owned by `postgres`, with EXECUTE revoked from PUBLIC, anon, authenticated and service_role. Cron job:

- Name: `believersmeet-pastoral-care-appointment-reminders`
- Schedule: `*/15 * * * *` (every 15 minutes)
- Job role: `postgres`
- Payload: invokes only the database-owned worker; no browser endpoint or service-role key is involved.

Confirmed appointments can create generic in-app reminders for the active requester and currently assigned Pastor. Optional email/browser push flows through the existing notification preference system. The reminder text never includes the case category or note body. One-day and one-hour reminders are skipped when the booking happens too late for that offset to be useful.

P2.2 verification after migration showed: four tables present with RLS enabled, twelve new functions, six triggers, active Cron job, worker owned by postgres, worker execution denied to anon/authenticated/service_role, note and appointment table SELECT denied to application roles, zero appointment rows, zero note rows, zero reminder rows, zero enabled Pastoral Care policies, zero P2.1 request rows, and a healthy P2.1 retention heartbeat.

**Read-only runtime check — 27 December 2026 (BelieversMeet-Staging):** the job remained active with schedule `*/15 * * * *` and database owner `postgres`. The five most recent rows in `cron.job_run_details` were all `succeeded` (17:15, 17:30, 17:45, 18:00 and 18:15 UTC). Counts remained at zero for appointments, restricted follow-up notes and appointment reminders, with zero enabled church intake policies. This confirms the scheduler is executing without creating pastoral records; it does not substitute for authenticated browser/mobile acceptance. No writes or test case data were created during this check.

Check the actual automated Cron execution separately from migration registration. Do not claim the reminder job has successfully executed on schedule until `cron.job_run_details` contains a `succeeded` row for this job. No Staging test appointment or case data should be created as a smoke test.

Example verification query:

```sql
SELECT jobname, schedule, username, active
FROM cron.job
WHERE jobname = 'believersmeet-pastoral-care-appointment-reminders';

SELECT status, start_time, end_time
FROM cron.job_run_details
WHERE jobid = (
  SELECT jobid FROM cron.job
  WHERE jobname = 'believersmeet-pastoral-care-appointment-reminders'
)
ORDER BY start_time DESC
LIMIT 5;

SELECT
  (SELECT count(*) FROM public.pastoral_care_appointments) AS appointment_rows,
  (SELECT count(*) FROM public.pastoral_care_follow_up_notes) AS note_rows,
  (SELECT count(*) FROM public.pastoral_care_appointment_reminders) AS reminder_rows,
  (SELECT count(*) FROM public.pastoral_care_intake_policies WHERE is_enabled IS TRUE) AS enabled_church_intakes;
```

The database feature is installed, but the authenticated role-based UI is not accepted yet. Deploy and test the exact Preview with a Member, assigned Pastor, unassigned Pastor and Church Admin before calling P2.2 fully ready. Production is untouched.
