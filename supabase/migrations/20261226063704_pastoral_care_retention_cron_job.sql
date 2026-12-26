-- Schedule the Pastoral Care metadata-retention purge every six hours.
-- This job runs as postgres so only the database-owner-only runner can execute.

SELECT cron.schedule(
    'believersmeet-pastoral-care-retention',
    '0 */6 * * *',
    'SELECT public.run_pastoral_care_retention_job();'
);
