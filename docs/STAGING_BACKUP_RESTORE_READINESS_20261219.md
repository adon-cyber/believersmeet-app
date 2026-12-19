# BelieversMeet Staging backup and restore readiness — 19 December 2026

## Decision

**Do not apply new migrations to the shared Staging database yet.** The organization is on Supabase Free, so automatic daily backups are not part of the current plan. A manual, no-cost application-schema snapshot can be made using the local Windows PostgreSQL 17 client tools. The snapshot has not yet been generated because the database connection string and local client tools are available only in the user's Windows environment.

## 1. Verified account and project state

- Supabase organization: `believersmeet`.
- Organization plan: **Free** (`tier_free`).
- Project: `BelieversMeet-Staging` (`namosoubpvwbspuczzqj`).
- Project status: `ACTIVE_HEALTHY`.
- PostgreSQL server: `17.11.0.011`.
- Region: `eu-west-1`.
- Applied migration history: 108 versions; latest `20261218094850`.
- Supabase Development Branches view currently shows only the default non-persistent `main` branch (`with_data=false`). It is not an independent, data-bearing restore copy.

Supabase's published backup documentation says Free projects do not receive automatic daily database backups; daily backups are included on Pro, Team and Enterprise plans. It recommends regularly exporting Free-plan databases with the Supabase CLI and keeping off-site backups. PITR is a paid add-on for paid plans. No plan upgrade or PITR add-on is being requested here.

## 2. What is and is not verified

- **Automatic daily backups:** not expected on the Free plan.
- **Manual backup already held by the account:** not verified. The connected Supabase tools available to this session do not expose the database-backup listing endpoint, so no claim is made that a current manual backup exists or does not exist.
- **Data-bearing restore target:** not available in the Staging Development Branch list. Do not treat the default empty `main` preview branch as a restore copy.
- **Local logical export:** not yet run. It requires the database connection URI from the Staging Dashboard and local PostgreSQL 17 `pg_dump`/`pg_restore` tools.
- **Restore drill:** not completed. `pg_restore --list` validates the archive table of contents; it does not prove a complete restore. Do not describe the project as fully restore-tested until a separate isolated restore has been completed.

## 3. No-cost local snapshot helper

Script: `scripts/backup-staging-application-db.ps1`.

The helper is designed for Windows PowerShell 5.1 or newer and a native PostgreSQL 17-or-newer client installation. It does not require Docker. It exports **both object definitions and table data** for the selected application schemas, including private operational records. The resulting archive is sensitive and must remain on encrypted, access-controlled storage. It:

- Prompts for the Staging database URI using hidden secure input and validates the endpoint fields: either `db.namosoubpvwbspuczzqj.supabase.co` with user `postgres`, or a Supabase Session Pooler hostname with user `postgres.namosoubpvwbspuczzqj`; it also requires database `postgres` and port `5432`.
- Uses the native `pg_dump` client with SSL required.
- Exports object definitions and table data from application-owned schemas `public`, `private` and `supabase_migrations` into a custom-format archive.
- Writes an archive contents listing, SHA-256 hash and manifest.
- Restricts the output directory to the current Windows account and does not upload or commit the archive.
- Makes no database changes.

### Run it from the BelieversMeet repository root

First check whether the required native tools are installed:

```powershell
Get-Command pg_dump, pg_restore -ErrorAction SilentlyContinue | Select-Object Name, Source
if (Get-Command pg_dump -ErrorAction SilentlyContinue) { pg_dump --version }
if (Get-Command pg_restore -ErrorAction SilentlyContinue) { pg_restore --version }
```

Both tools should be PostgreSQL 17 or newer. If they are missing, install the PostgreSQL 17 command-line tools from the official Windows PostgreSQL installer and add the `bin` directory to PATH. A local PostgreSQL server is not required for this export.

Then run:

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\scripts\backup-staging-application-db.ps1
```

When prompted, paste the **Session Pooler** connection URI copied from the `BelieversMeet-Staging` Dashboard's **Connect** panel. The script hides the input. Check that the URI belongs to project `namosoubpvwbspuczzqj`. Do not paste the connection string or database password into chat, source control, issue comments or workflow logs.

The archive is written under `backups\staging-manual\staging-<UTC timestamp>`. Keep it on an encrypted local drive. It contains private operational data; do not commit it to the public repository or upload it as an unencrypted GitHub Actions artifact.

## 4. Snapshot scope and restore limitations

The helper intentionally exports both schema definitions and table data from only the application-owned `public`, `private` and `supabase_migrations` schemas. This includes RLS policies, functions, triggers on application tables, application rows (including private operational records), and the migration ledger. Treat the archive as sensitive production-like data even though it is from Staging. It is **not a full Supabase project backup**.

It does not export Supabase-managed `auth` or `storage` schemas, Auth user records, Storage object file contents, extension-owned schemas/definitions, project settings, API keys/secrets, Auth provider configuration, Realtime settings or Edge Function deployments. Supabase's CLI backup documentation also notes that managed schemas and Storage objects need separate handling.

Three custom triggers on managed Auth tables were verified on Staging and their attachment/function definitions are already represented in version-controlled migrations:

- `auth.users.on_auth_user_created` → `public.handle_new_user()` — `20261105180000_foundation_v4.sql`.
- `auth.sessions.trg_believersmeet_two_auth_sessions` → `private.enforce_two_active_auth_sessions()` — `20261211172024_enforce_two_auth_sessions_per_user.sql`.
- `auth.users.on_auth_user_signup_attribution` → `private.capture_signup_attribution()` — `20261213054241_add_signup_referral_attribution.sql`.

The source migrations preserve the trigger definitions for replay, but the local application-schema archive does not include Auth user rows or the trigger attachments on the managed Auth tables. Those are explicit remaining full-project recovery items.

## 5. Restore-readiness gate

Before a Staging rollout can be called backup-protected:

1. Generate the local application-schema archive with the helper.
2. Verify the archive's SHA-256 manifest and successful `pg_restore --list` output.
3. Keep the archive and manifest outside Git and on encrypted storage.
4. Arrange an isolated Supabase-compatible PostgreSQL 17 restore target. Do not restore over the live Staging project.
5. Complete a restore test that accounts for Auth users/custom Auth trigger attachments, extension requirements, Storage object files and project settings. Record which items are restored from SQL versus reconstructed from source/configuration.
6. Only then authorize the separately reviewed Subscription Checkout, Benevolence and other feature migrations, one at a time.

## 6. Other current Staging release observations

Supabase's current issue checks returned five warning groups: 7 anonymous-executable `SECURITY DEFINER` RPCs, 276 authenticated-executable `SECURITY DEFINER` RPCs, leaked-password protection disabled, one RLS initialization-plan performance finding, and 10 tables with multiple permissive policies. These are lint groups, not a conclusion that every listed RPC is vulnerable; review function-by-function and do not mass-revoke RPC grants.

Current code release position:

- PR #63 Benevolence W1/W2 remains Draft, open and unmerged. Its latest exact-head `Benevolence W2 workflow security tests` and `Subscription checkout and renewal runtime` workflows passed.
- PR #67 Subscription Checkout preflight remains Draft, open and unmerged. Its latest exact-head Subscription Checkout workflow passed: 7/7 focused tests, 504/504 repository Node tests, explicit incomplete-database rejection, and positive PostgreSQL 17 runtime contract.
- No Staging migration has been applied, repaired or pushed as part of this backup/readiness work. Production was not accessed.

## 7. Source-helper validation results

On the final PR #68 head (`8e4bddd8ca054ba24adc4ba24b267c7e7145b5f5`), the following GitHub Actions pull-request workflows completed successfully:

- Backup helper safety contract: 6/6 checks passed.
- PowerShell parser: passed; the export script was not executed.
- JavaScript syntax: passed.
- Subscription Checkout PostgreSQL 17 runtime contract: passed.
- Event Guest / Manual Payment PostgreSQL 17 runtime contract: passed.
- Super Admin profile-verification PostgreSQL 17 contract: passed, including the full repository Node regression suite.

Vercel marked the PR preview deployment as skipped. No new Preview deployment was produced by this recovery PR.

These checks validate source/test code only. They do not mean a local backup archive exists or that the live Staging project has been restored.

## 8. Official references
- Supabase Database Backups: https://supabase.com/docs/guides/platform/backups
- Supabase Backup and Restore using the CLI: https://supabase.com/docs/guides/platform/migrating-within-supabase/backup-restore
- Supabase CLI `db dump` reference: https://supabase.com/docs/reference/cli/supabase-db-dump
- Supabase CLI v3 change: hosted commands now require an explicit `--remote` target; v3 is local by default: https://supabase.com/changelog/supabase-cli-v3

**Current gate:** source and schema tests are green; shared Staging rollout remains blocked until the local application-schema snapshot is generated and its recovery scope is acknowledged, with a full isolated restore drill still outstanding.