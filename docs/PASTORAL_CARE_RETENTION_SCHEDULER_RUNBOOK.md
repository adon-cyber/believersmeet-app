# Pastoral Care retention scheduler — Staging runbook

## Purpose

P2.1 intake is fail-closed until a trusted, recurring retention purge is installed and producing a successful heartbeat. The scheduler entry point is public.run_pastoral_care_retention_job().

The entry point is owned by postgres and has no EXECUTE grant to PUBLIC, anon, authenticated or service_role. It temporarily sets a transaction-local service-role claim only while it invokes the two service-role-only retention RPCs, then restores the caller's previous claims. The Supabase pg_cron job must run as postgres. No service-role key is copied into SQL, a URL, a browser or a GitHub secret.

## Staging schedule

The approved schedule is every six hours, at 00:00, 06:00, 12:00 and 18:00 UTC:

```sql
SELECT cron.schedule(
    'believersmeet-pastoral-care-retention',
    '0 */6 * * *',
    'SELECT public.run_pastoral_care_retention_job();'
);
```

Create the job only after the P2.1 foundation migration and scheduler-runner migration have both applied. Run the schedule creation from the Staging SQL Editor as postgres. Confirm in cron.job that the job is active and owned by postgres; do not select or expose cron command text in routine status reports.

## Initial heartbeat and verification

After the job is installed and its ownership/schedule verified, invoke the entry point once from the Staging SQL Editor:

```sql
SELECT public.run_pastoral_care_retention_job() AS expired_requests_purged;
```

Then verify the state without exposing case data:

```sql
SELECT is_configured, last_successful_run_at,
       last_successful_run_at >= statement_timestamp() - interval '48 hours' AS heartbeat_fresh
FROM public.pastoral_care_retention_scheduler_state
WHERE id = 1;

SELECT jobname, schedule, username, active
FROM cron.job
WHERE jobname = 'believersmeet-pastoral-care-retention';
```

The heartbeat is refreshed only after the bounded purge completes successfully. The job processes at most 2,000 expired requests per run. Its SQL function uses row locking with SKIP LOCKED, so it does not hold up concurrent work. Each six-hour execution can process the next batch.

## Fail-closed behaviour

- No job or stale heartbeat: member intake is unavailable and the server rejects new submissions.
- A successful run after a missing/stale heartbeat: all previously enabled church intake policies are forced off. Each Church Admin must review routes, consent and retention and explicitly enable intake again.
- Scheduler disablement: clears readiness and disables every church's Pastoral Care intake.
- A failed purge: does not refresh the heartbeat; the 48-hour readiness gate eventually closes intake.

Do not enable any church's intake until the scheduler ownership, active schedule and successful heartbeat have all been verified. Do not use test case data in Staging to prove purge behaviour; the disposable PostgreSQL 17 runtime fixture covers deletion and audit semantics.
