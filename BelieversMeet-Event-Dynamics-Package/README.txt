BELIEVERSMEET — EVENT REGISTRATION & DYNAMICS REVIEW PACKAGE

Scope
- Staging branch only. Installer refuses to run unless the current Git branch is exactly: staging
- Replaces the page's direct INSERT into public.events with public.create_event_secure(...)
- Adds a SECURITY DEFINER migration candidate that calls the existing can_create_event(...) authorization function
- Makes Church Admin event controls consistent with the database authorization model
- Fixes the Volunteer Roster / Events quick-toggle to use the actual page section IDs
- Treats cancel_event_registration=false as a failed/no-op cancellation, not a success
- Aligns the page's archived-event cutoff to the database trigger's UTC midnight-after-event-day rule
- Replaces the ineffective postgres_changes subscription with 45-second refreshes through existing privacy-filtered RPCs

Install
1. Extract this ZIP.
2. Open PowerShell in the BelieversMeet repository root (the folder containing events.html and supabase\migrations).
3. Confirm the current Git branch is staging:
     git branch --show-current
4. Run the installer from the extracted package folder:
     .\Install-Event-Dynamics-Refinement.ps1 -RepoRoot 'C:\Users\user\believersmeet-staging'
5. Review the changed files and the migration candidate. Nothing is staged, committed, pushed, deployed, or applied to Supabase by this installer.

Database review
- Migration file: 20261128150000_secure_event_creation_rpc.sql
- The migration is only copied into supabase\migrations. It is NOT executed.
- Before applying it, review it in full and confirm the Staging project's project reference is namosoubpvwbspuczzqj.
- Do not apply this migration to Production.

Rollback before SQL is applied
- Restore events.html from the backup path reported by the installer.
- Remove the new migration file from supabase\migrations.

Important notes
- Registration rows remain protected by the existing RLS policies, unique(event_id, profile_id) constraint, coupon-protection trigger, and ended-event trigger.
- This package does not grant direct SELECT/INSERT/UPDATE/DELETE privileges on events or event_registrations.
- It does not add any tables to supabase_realtime. Periodic refresh is intentional: Postgres Changes would otherwise require changing publication/privileges and could expand data access.
- The page still contains a legacy window.toggleAttendance helper that writes to event_attendees. It was not changed because no callsite was found in the inspected events.html; verify any external callers before removing it.
