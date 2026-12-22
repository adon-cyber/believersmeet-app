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
    assert.match(role, /CREATE OR REPLACE FUNCTION public\\.can_access_group_chat/);
    assert.match(ux, /CREATE OR REPLACE FUNCTION private\\.can_access_group_chat/);
    assert.match(integration, /CREATE OR REPLACE FUNCTION public\\.can_access_group_chat/);
    assert.match(integration, /SELECT private\\.can_access_group_chat\\(p_group_id\\)/);
    assert.match(integration, /SET search_path TO ''/);
});

test('final volunteer signup policy rejects archived slots and expired Kampala dates', () => {
    const integration = read('supabase/migrations/20261222160000_platform_ministry_integration_hardening.sql');
    assert.match(integration, /roster\\.is_active IS TRUE/);
    assert.match(integration, /roster\\.is_archived IS FALSE/);
    assert.match(integration, /Africa\\/Kampala/);
    assert.match(integration, /statement_timestamp\\(\\)/);
});

test('integration keeps the original source PRs and release boundary documented', () => {
    const workflow = read('.github/workflows/platform-ministry-integration-postgres.yml');
    const roadmap = read('docs/PLATFORM_MINISTRY_INTEGRATION_REVIEW.md');
    assert.match(workflow, /node --test tests\\/\\*\\.test\\.cjs/);
    assert.match(roadmap, /PR #84/);
    assert.match(roadmap, /PR #85/);
    assert.match(roadmap, /Staging/);
    assert.match(roadmap, /Production/);
});
