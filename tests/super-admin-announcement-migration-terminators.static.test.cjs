'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const root = process.cwd();
const migrationDirectory = path.join(root, 'supabase/migrations');
const announcementMigration = fs.readFileSync(
    path.join(
        migrationDirectory,
        '20261212144638_secure_super_admin_announcement_management_and_audit.sql'
    ),
    'utf8'
);

test('platform-announcement functions terminate before their ALTER FUNCTION statements', () => {
    const functionClosures = [...announcementMigration.matchAll(/\$function\$/g)];
    const alterStatements = [...announcementMigration.matchAll(/\bALTER FUNCTION public\.super_admin_/g)];
    const correctlyTerminated = [...announcementMigration.matchAll(/\$function\$;\s*ALTER FUNCTION public\.super_admin_/g)];

    assert.equal(functionClosures.length, 14, 'Expected seven complete function bodies');
    assert.equal(alterStatements.length, 7, 'Every announcement function should have an ownership change');
    assert.equal(
        correctlyTerminated.length,
        alterStatements.length,
        'Each function body must terminate with a semicolon immediately before ALTER FUNCTION'
    );
});

test('all tracked migrations terminate PL/pgSQL function statements before following SQL statements', () => {
    const migrationFiles = fs.readdirSync(migrationDirectory)
        .filter((file) => /^\d{14}_.+\.sql$/i.test(file));

    assert.ok(migrationFiles.length > 0, 'Tracked SQL migration files must be present');

    const invalidClosures = [];
    const nextStatement = /\$function\$\s*(?=(?:ALTER|REVOKE|GRANT|CREATE|COMMENT|DROP|UPDATE|INSERT|DELETE|SELECT|WITH|DO\s+\$|COMMIT\b))/g;

    for (const file of migrationFiles) {
        const source = fs.readFileSync(path.join(migrationDirectory, file), 'utf8');
        let match;

        while ((match = nextStatement.exec(source)) !== null) {
            const previousCharacter = source[match.index + '$function$'.length];
            if (previousCharacter !== ';') {
                const line = source.slice(0, match.index).split('\n').length;
                invalidClosures.push(file + ':' + line);
            }
        }
    }

    assert.deepEqual(
        invalidClosures,
        [],
        'Unterminated PL/pgSQL function statements: ' + invalidClosures.join(', ')
    );
});
