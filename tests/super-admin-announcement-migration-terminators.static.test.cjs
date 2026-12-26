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

test('all tracked migrations terminate every PL/pgSQL function statement', () => {
    const migrationFiles = fs.readdirSync(migrationDirectory)
        .filter((file) => /^\d{14}_.+\.sql$/i.test(file));

    assert.ok(migrationFiles.length > 0, 'Tracked SQL migration files must be present');

    const invalidClosures = [];
    const delimiter = '$function$';

    for (const file of migrationFiles) {
        const source = fs.readFileSync(path.join(migrationDirectory, file), 'utf8');
        const positions = [];
        let offset = 0;

        while ((offset = source.indexOf(delimiter, offset)) !== -1) {
            positions.push(offset);
            offset += delimiter.length;
        }

        assert.equal(
            positions.length % 2,
            0,
            file + ' contains an unmatched $function$ delimiter'
        );

        for (let i = 0; i < positions.length; i += 2) {
            const closingPosition = positions[i + 1];
            let next = closingPosition + delimiter.length;

            while (next < source.length && /\s/.test(source[next])) {
                next += 1;
            }

            if (source[next] !== ';') {
                const line = source.slice(0, closingPosition).split('\n').length;
                invalidClosures.push(file + ':' + line);
            }
        }
    }

    assert.deepEqual(
        invalidClosures,
        [],
        'PL/pgSQL function statements without a terminating semicolon: ' + invalidClosures.join(', ')
    );
});
