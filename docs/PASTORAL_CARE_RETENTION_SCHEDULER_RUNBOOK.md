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
