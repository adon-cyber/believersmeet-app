'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const migrationPath = path.join(
    __dirname,
    '..',
    'supabase',
    'migrations',
    '20261209131714_fix_church_approval_role_assignment.sql'
);
const migration = fs.readFileSync(migrationPath, 'utf8');

test('church approval role assignment migration terminates its function before COMMIT', () => {
    assert.match(
        migration,
        /END;\\s*\\$function\\$;\\s*COMMIT;\\s*$/i,
        'The CREATE FUNCTION statement must end with a semicolon before COMMIT.'
    );
});
