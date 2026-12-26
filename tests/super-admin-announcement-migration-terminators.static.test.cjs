'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const migrationPath = path.join(
    process.cwd(),
    'supabase/migrations/20261212144638_secure_super_admin_announcement_management_and_audit.sql'
);
const migration = fs.readFileSync(migrationPath, 'utf8');

test('every platform-announcement function statement terminates before ALTER FUNCTION', () => {
    const functionClosures = [...migration.matchAll(/\$function\$/g)];
    const alterStatements = [...migration.matchAll(/\bALTER FUNCTION public\.super_admin_/g)];
    const correctlyTerminated = [...migration.matchAll(/\$function\$;\s*ALTER FUNCTION public\.super_admin_/g)];

    assert.equal(functionClosures.length, 14, 'Expected seven complete function bodies');
    assert.equal(alterStatements.length, 7, 'Every announcement function should have an ownership change');
    assert.equal(
        correctlyTerminated.length,
        alterStatements.length,
        'Each function body must terminate with a semicolon immediately before ALTER FUNCTION'
    );
});
