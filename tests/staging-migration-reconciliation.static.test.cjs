const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (relativePath) => fs.readFileSync(path.join(root, relativePath), 'utf8');

test('forward reconciliation migration restores four shared updated_at triggers', () => {
  const sql = read('supabase/migrations/20270102020000_staging_updated_at_trigger_reconciliation.sql');

  assert.match(sql, /BEGIN;[\s\S]*SET LOCAL lock_timeout = '5s'/);
  assert.match(sql, /SET LOCAL statement_timeout = '30s'/);
  assert.match(sql, /to_regprocedure\('public\.update_updated_at_column\(\)'\)/);

  for (const table of ['churches', 'events', 'prayer_requests', 'business_directory']) {
    assert.match(sql, new RegExp(`to_regclass\\(format\\('public\\.%I', v_table\\)\\)`));
    assert.match(sql, new RegExp(`table_name = '${table}'`));
    assert.match(sql, new RegExp(`DROP TRIGGER IF EXISTS trg_${table}_updated_at ON public\\.${table}`));
    assert.match(sql, new RegExp(`CREATE TRIGGER trg_${table}_updated_at[\\s\\S]*?ON public\\.${table}[\\s\\S]*?EXECUTE FUNCTION public\\.update_updated_at_column\\(\\)`));
  }

  assert.match(sql, /COMMIT;\s*$/);
});

test('PostgreSQL 17 runtime test verifies behavior and idempotent replay', () => {
  const sql = read('tests/migration-reconciliation.postgres.sql');

  assert.equal((sql.match(/\\ir \.\.\/supabase\/migrations\/20270102020000_staging_updated_at_trigger_reconciliation\.sql/g) || []).length, 2);
  for (const table of ['churches', 'events', 'prayer_requests', 'business_directory']) {
    assert.match(sql, new RegExp(`UPDATE public\\.${table} SET `));
  }
  assert.match(sql, /Expected exactly four canonical updated_at triggers/);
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

  assert.ok(
    roleAccess.indexOf('CREATE OR REPLACE FUNCTION public.can_access_group_chat')
      < platformUx.indexOf('CREATE OR REPLACE FUNCTION private.can_access_group_chat'),
    'the first group-chat policy must precede the private UX authorization layer'
  );
  assert.ok(
    platformUx.indexOf('CREATE OR REPLACE FUNCTION private.can_access_group_chat')
      < integration.indexOf('CREATE OR REPLACE FUNCTION public.can_access_group_chat'),
    'the canonical public delegate must be installed after both source functions'
  );
  assert.ok(
    integration.indexOf('CREATE OR REPLACE FUNCTION public.can_access_group_chat')
      < m2Groups.indexOf('CREATE OR REPLACE FUNCTION public.can_access_group_chat'),
    'M2 branch-scoped group authorization must replace the legacy church-scoped gate later'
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
