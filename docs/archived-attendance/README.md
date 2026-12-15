# Archived Attendance migration evidence

This folder contains historical SQL copies for provenance and review. Every SQL archive uses the \`.sql.disabled\` extension and lives outside \`supabase/migrations/\`. Do not rename these files into the executable migration directory or replay them.

## 20261213182044 — original applied Staging foundation

\`20261213182044_church_service_and_group_attendance_original.sql.disabled\` is an exact copy of the statement text stored in the live Staging row:

- Live ledger version: \`20261213182044\`
- Ledger migration name: \`church_service_and_group_attendance\`
- Recorded SQL length: 40,005 characters
- MD5 of the recorded statement text: \`53148d59d422bf5a0c54247db019c6a7\`
- Model: private \`church_attendance_schedules\`, \`church_attendance_sessions\`, \`church_attendance_records\`, and \`church_attendance_audit_log\` with RPC-based access.

This recovered applied SQL differs from PR #32's revised migration file \`supabase/migrations/20261213190000_church_service_and_group_attendance.sql\`.

## 20261213213200 — archived alternative design

\`20261213213200_church_service_and_group_attendance.sql.disabled\` is a different alternative design preserved from a prior source commit. It uses the series/entries model (\`church_attendance_series\` and \`church_attendance_entries\`). It is **not** the schema recorded in the live Staging migration ledger.

## Review boundary

The original applied SQL was read from Staging migration metadata only. No migration was applied, replayed, repaired or altered. This archive is evidence for future source reconciliation and is not an instruction to deploy either design.
