const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (relativePath) => fs.readFileSync(path.join(root, relativePath), 'utf8');

test('forward reconciliation migration restores four shared updated_at columns and triggers', () => {
  const sql = read('supabase/migrations/20270102020000_staging_updated_at_trigger_reconciliation.sql');

  assert.ok(sql.includes("BEGIN;\n\nSET LOCAL lock_timeout = '5s';"));
  assert.ok(sql.includes("SET LOCAL statement_timeout = '30s';"));
  assert.ok(sql.includes("to_regprocedure('public.update_updated_at_column()')"));
  assert.equal((sql.match(/ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT pg_catalog\.now\(\)/g) || []).length, 4);
  assert.ok(sql.includes('UPDATE public.business_directory'));
  assert.ok(sql.includes('ALTER COLUMN updated_at SET NOT NULL'));

  for (const table of ['churches', 'events', 'prayer_requests', 'business_directory']) {
    assert.ok(sql.includes(`'${table}'`), `preflight table list is missing ${table}`);
    assert.ok(sql.includes(`DROP TRIGGER IF EXISTS trg_${table}_updated_at ON public.${table}`));
    const triggerStart = sql.indexOf(`CREATE TRIGGER trg_${table}_updated_at`);
    assert.notEqual(triggerStart, -1, `missing trigger for ${table}`);
    const triggerDefinition = sql.slice(triggerStart, triggerStart + 260);
    assert.ok(triggerDefinition.includes(`BEFORE UPDATE ON public.${table}`));
    assert.ok(triggerDefinition.includes('EXECUTE FUNCTION public.update_updated_at_column()'));
  }

  assert.ok(sql.trimEnd().endsWith('COMMIT;'));
});

test('PostgreSQL 17 runtime test applies all three real Staging migrations twice', () => {
  const sql = read('tests/migration-reconciliation.postgres.sql');

  assert.equal(sql.split(String.fromCharCode(10)).filter((line) => line.trim() === '\\ir ../supabase/migrations/20270102020000_staging_updated_at_trigger_reconciliation.sql').length, 2);
  assert.equal(sql.split(String.fromCharCode(10)).filter((line) => line.trim() === '\\ir ../supabase/migrations/20270102030000_staging_volunteer_archive_reconciliation.sql').length, 2);
  assert.equal(sql.split(String.fromCharCode(10)).filter((line) => line.trim() === '\\ir ../supabase/migrations/20270102040000_staging_business_directory_status_reconciliation.sql').length, 2);
  for (const table of ['churches', 'events', 'prayer_requests', 'business_directory']) {
    assert.ok(sql.includes(`UPDATE public.${table} SET`));
  }
  assert.match(sql, /Expected exactly four canonical updated_at triggers/);
  assert.match(sql, /Anonymous volunteer board must hide archived\/past slots/);
  assert.match(sql, /An authenticated member was able to sign up for an archived slot/);
});

test('forward volunteer archive migration restores the Kampala archive and signup contract', () => {
  const sql = read('supabase/migrations/20270102030000_staging_volunteer_archive_reconciliation.sql');
  assert.ok(sql.includes('ADD COLUMN IF NOT EXISTS is_archived boolean NOT NULL DEFAULT false'));
  assert.ok(sql.includes('ADD COLUMN IF NOT EXISTS archived_at timestamptz'));
  assert.ok(sql.includes('private.archive_past_volunteer_slot_before_write()'));
  assert.ok(sql.includes('public.archive_past_church_volunteer_slots()'));
  assert.ok(sql.includes('trg_archive_past_volunteer_slot_before_write'));
  assert.ok(sql.includes('roster.is_archived IS FALSE'));
  assert.ok(sql.includes('is_archived IS FALSE'));
  assert.ok(sql.includes("AT TIME ZONE 'Africa/Kampala'"));
  assert.ok(sql.includes('bm-archive-past-volunteer-slots'));
  assert.ok(sql.includes('get_volunteer_slot_summaries(uuid[])'));
  assert.ok(sql.trimEnd().endsWith('COMMIT;'));
});


test('business directory status reconciliation restores NOT NULL without changing authorization', () => {
  const sql = read('supabase/migrations/20270102040000_staging_business_directory_status_reconciliation.sql');
  assert.ok(sql.includes("ALTER COLUMN status SET DEFAULT 'pending'"));
  assert.ok(sql.includes('ALTER COLUMN status SET NOT NULL'));
  assert.ok(sql.includes("WHEN is_approved IS TRUE THEN 'approved'"));
  assert.ok(sql.includes('WHERE status IS NULL'));
  assert.ok(sql.includes('must run as postgres'));
  assert.ok(!sql.includes('CREATE POLICY'));
  assert.ok(!sql.includes('GRANT UPDATE'));
  assert.ok(sql.trimEnd().endsWith('COMMIT;'));
});

test('legacy ministry migrations preserve the ordered volunteer archive and group-chat transition', () => {
  const roleAccess = read('supabase/migrations/20261222140000_role_access_ministry_operations.sql');
  const platformUx = read('supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql');
  const integration = read('supabase/migrations/20261222160000_platform_ministry_integration_hardening.sql');
  const m2Groups = read('supabase/migrations/20261229260000_m2_branch_scoped_groups_attendance.sql');

  assert.ok(roleAccess.includes('ADD COLUMN IF NOT EXISTS is_archived boolean NOT NULL DEFAULT false'));
  assert.ok(roleAccess.includes('ADD COLUMN IF NOT EXISTS archived_at timestamptz'));
  assert.ok(roleAccess.includes('CREATE OR REPLACE FUNCTION private.archive_past_volunteer_slot_before_write()'));
  assert.ok(roleAccess.includes('CREATE TRIGGER trg_archive_past_volunteer_slot_before_write'));
  assert.ok(roleAccess.includes('CREATE OR REPLACE FUNCTION public.archive_past_church_volunteer_slots()'));
  assert.ok(roleAccess.includes('bm-archive-past-volunteer-slots'));
  assert.ok(roleAccess.includes("AT TIME ZONE 'Africa/Kampala'"));

  assert.ok(platformUx.includes('CREATE OR REPLACE FUNCTION private.can_access_group_chat(p_group_id uuid)'));
  assert.ok(platformUx.includes('CREATE OR REPLACE FUNCTION private.can_reply_to_group_message('));
  assert.ok(platformUx.includes('reply_to_message_id'));

  assert.ok(integration.includes("to_regprocedure('private.can_access_group_chat(uuid)')"));
  assert.ok(integration.includes("to_regprocedure('public.can_access_group_chat(uuid)')"));
  assert.ok(integration.includes("attname = 'is_archived'"));
  assert.ok(integration.includes('roster.is_archived IS FALSE'));
  assert.ok(m2Groups.includes('CREATE OR REPLACE FUNCTION public.can_access_group_chat'));

  const migrationOrder = [
    '20261222140000_role_access_ministry_operations.sql',
    '20261222150000_platform_ux_workflow_upgrade.sql',
    '20261222160000_platform_ministry_integration_hardening.sql',
    '20261229260000_m2_branch_scoped_groups_attendance.sql'
  ].map((name) => name.slice(0, 14));
  assert.deepEqual(
    migrationOrder,
    [...migrationOrder].sort(),
    'legacy role access, platform UX and integration must precede M2 branch-scoped chat authorization'
  );
});

test('release workflow composes the M2, affiliation, EAT, P3 and P4.5 PG17 gates', () => {
  const workflow = read('.github/workflows/staging-release-migration-validation.yml');
  for (const workflowName of [
    'm2-full-postgres17-acceptance.yml',
    'm2-organization-affiliations-postgres17.yml',
    'm2-p3-event-eat-schedule-postgres17.yml',
    'migration-reconciliation-postgres17.yml',
    'p3-release-migration-chain-postgres17.yml',
    'p4-5-discipleship-leadership-progress-postgres17.yml'
  ]) {
    assert.ok(workflow.includes(workflowName), `missing reusable gate: ${workflowName}`);
  }
  assert.match(workflow, /needs:/);
});
