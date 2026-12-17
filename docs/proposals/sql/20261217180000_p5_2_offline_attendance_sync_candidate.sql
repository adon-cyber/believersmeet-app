# P5.2 SQL candidate — superseded by the applied migration

The reviewed P5.2 SQL has been promoted to the active migration path:

- `supabase/migrations/20261217180000_p5_2_offline_attendance_sync_idempotency.sql`

That migration file is now the single source of truth for the P5.2 schema change. The validation evidence remains in `docs/proposals/P5_2_OFFLINE_ATTENDANCE_IDEMPOTENCY_TEST_PLAN.md`.

Do not apply this proposal note. Use the active migration file and the Staging migration history for future reconciliation.
