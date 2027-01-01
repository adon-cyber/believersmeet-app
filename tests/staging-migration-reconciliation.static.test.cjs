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
