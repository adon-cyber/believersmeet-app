const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const migration = fs.readFileSync(
    path.join(process.cwd(), 'supabase/migrations/20261209104148_optimize_rls_initplans_and_remove_duplicate_journal_line_key.sql'),
    'utf8'
);

test('RLS policy tuning tolerates policies introduced after its migration point', () => {
    const targetPairs = [...migration.matchAll(/\('([^']+)',\s*'([^']+)'\)/g)];

    assert.equal(targetPairs.length, 20, 'Keep the complete set of 20 named policy targets');
    assert.match(migration, /v_found\s+integer\s*:=\s*0/);
    assert.match(migration, /v_found\s*:=\s*v_found\s*\+\s*1/);
    assert.match(migration, /IF\s+v_found\s*=\s*0\s+THEN/);
    assert.doesNotMatch(migration, /v_changed\s*<>\s*20/);
    assert.match(migration, /RAISE NOTICE[\s\S]*v_changed[\s\S]*v_found/);
});

test('RLS tuning retains the narrowly scoped duplicate journal-line constraint cleanup', () => {
    assert.match(
        migration,
        /ALTER TABLE public\.accounting_journal_lines\s+DROP CONSTRAINT IF EXISTS accounting_journal_lines_church_id_id_uq/
    );
});
