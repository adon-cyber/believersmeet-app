'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const root = path.resolve(__dirname, '..');
const workflow = fs.readFileSync(
    path.join(root, '.github/workflows/staging-static-checks.yml'),
    'utf8'
);
const migrationDirectory = path.join(root, 'supabase/migrations');
const rolloutName = '20261218083549_p1_visitor_attendance_reporting_forward_rollout.sql';
const rollout = fs.readFileSync(path.join(migrationDirectory, rolloutName), 'utf8');

const sourceMigrations = [
    '20261216195226_fix_attendance_schedule_local_date_window.sql',
    '20261216190000_church_visitor_management_foundation.sql',
    '20261217083000_add_church_attendance_reporting_rpc.sql',
    '20261217083100_add_church_visitor_reporting_rpcs.sql',
    '20261217083200_add_attendance_report_export_audit.sql',
    '20261217083300_add_visitor_report_export_audit.sql',
    '20261217100000_reject_cancelled_attendance_mutations.sql'
];

test('canonical V4 replay excludes the already-applied Staging-only consolidated rollout', () => {
    assert.match(workflow, /staging_only_rollout="20261218083549_p1_visitor_attendance_reporting_forward_rollout\.sql"/);
    assert.match(workflow, /\[\[ "\$filename" == "\$staging_only_rollout" \]\]/);
    assert.match(workflow, /staging_rollout_excluded_count/);
    assert.match(workflow, /Expected exactly one known Staging-only forward rollout/);
    assert.match(rollout, /Applied only to project namosoubpvwbspuczzqj \(BelieversMeet-Staging\)/);
    assert.match(rollout, /Consolidates the reviewed P1 visitor, attendance reporting and safeguards in dependency order/);
});

test('all original source migrations remain selected individually before the forward-only bundle', () => {
    for (const filename of sourceMigrations) {
        const sourcePath = path.join(migrationDirectory, filename);
        assert.ok(fs.existsSync(sourcePath), 'missing canonical source migration: ' + filename);
        assert.ok(filename < rolloutName, filename + ' must precede the consolidated Staging rollout');
        assert.ok(
            rollout.includes('-- Source: supabase/migrations/' + filename),
            'forward-only rollout no longer documents source migration ' + filename
        );
    }
    assert.match(workflow, /find supabase\/migrations -maxdepth 1 -type f -name '\*\.sql' -print \| sort/);
});
