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

function nextSqlCharacterAfterComments(source, start) {
    let index = start;

    while (index < source.length) {
        while (/\s/.test(source[index] || '')) index += 1;

        if (source.startsWith('--', index)) {
            const newline = source.indexOf('\n', index + 2);
            index = newline === -1 ? source.length : newline + 1;
            continue;
        }

        if (source.startsWith('/*', index)) {
            const end = source.indexOf('*/', index + 2);
            index = end === -1 ? source.length : end + 2;
            continue;
        }

        return source[index] || null;
    }

    return null;
}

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

test('all timestamped migrations terminate every PL/pgSQL function statement', () => {
    const migrationFiles = fs.readdirSync(migrationDirectory)
        .filter((file) => /^\d{14}_.+\.sql$/i.test(file));

    assert.ok(migrationFiles.length > 0, 'Tracked SQL migration files must be present');

    const invalidClosures = [];

    for (const file of migrationFiles) {
        const source = fs.readFileSync(path.join(migrationDirectory, file), 'utf8');
        const delimiters = [...source.matchAll(/\$function\$/g)];

        if (delimiters.length % 2 !== 0) {
            invalidClosures.push(file + ':unpaired-$function$-delimiter');
            continue;
        }

        // Function delimiters occur in opening/closing pairs. Inspect only each
        // closing delimiter, never the opening delimiter before SELECT/DECLARE.
        for (let index = 1; index < delimiters.length; index += 2) {
            const closing = delimiters[index];
            const after = closing.index + '$function$'.length;

            if (nextSqlCharacterAfterComments(source, after) !== ';') {
                const line = source.slice(0, closing.index).split('\n').length;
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
