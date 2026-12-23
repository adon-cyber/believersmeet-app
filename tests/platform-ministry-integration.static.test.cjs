const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('integration migration unifies group-chat authorization after both source migrations', () => {
    const role = read('supabase/migrations/20261222140000_role_access_ministry_operations.sql');
    const ux = read('supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql');
    const integration = read('supabase/migrations/20261222160000_platform_ministry_integration_hardening.sql');
    assert.ok(role.includes('CREATE OR REPLACE FUNCTION public.can_access_group_chat'));
    assert.ok(ux.includes('CREATE OR REPLACE FUNCTION private.can_access_group_chat'));
    assert.ok(integration.includes('CREATE OR REPLACE FUNCTION public.can_access_group_chat'));
    assert.ok(integration.includes('SELECT private.can_access_group_chat(p_group_id)'));
    assert.ok(integration.includes("SET search_path TO ''"));
});

test('final volunteer signup policy rejects archived slots and expired Kampala dates', () => {
    const integration = read('supabase/migrations/20261222160000_platform_ministry_integration_hardening.sql');
    assert.ok(integration.includes('roster.is_active IS TRUE'));
    assert.ok(integration.includes('roster.is_archived IS FALSE'));
    assert.ok(integration.includes("AT TIME ZONE 'Africa/Kampala'"));
    assert.ok(integration.includes('pg_catalog.statement_timestamp()'));
});

test('integration keeps source PRs and release boundary documented', () => {
    const workflow = read('.github/workflows/platform-ministry-integration-postgres.yml');
    const roadmap = read('docs/PLATFORM_MINISTRY_INTEGRATION_REVIEW.md');
    assert.ok(workflow.includes('node --test tests/*.test.cjs'));
    assert.ok(roadmap.includes('PR #84'));
    assert.ok(roadmap.includes('PR #85'));
    assert.ok(roadmap.includes('Staging'));
    assert.ok(roadmap.includes('Production'));
});
