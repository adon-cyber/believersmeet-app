// Draft UI contracts intentionally target the explicit-branch RPCs; the M2.4-F2B contract covers the secure legacy single-branch compatibility surface.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (relative) => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('event creation offers a form-validation bypass only for private Save Draft', () => {
    const html = read('events.html');
    assert.match(html, /name="event_action" value="draft" formnovalidate[^>]*>\s*[\s\S]*?Save Draft/);
    assert.match(html, /name="event_action" value="publish"/);
    assert.match(html, /id="createEventDraftsBtn"/);
    assert.match(html, /id="event-drafts-modal"/);
    assert.match(html, /private to authorised event managers/i);
});

test('draft manager uses only secure RPCs and does not write unpublished rows to public events', () => {
    const html = read('events.html');
    assert.match(html, /save_event_draft_with_capacity_for_branch_secure/);
    assert.match(html, /list_event_drafts_for_branch_secure/);
    assert.match(html, /delete_event_draft_for_branch_secure/);
    assert.match(html, /publish_event_draft_with_capacity_for_branch_secure/);
    assert.match(html, /create_event_with_capacity_for_branch_secure/);
    assert.doesNotMatch(html, /from\(['"]events['"]\)\s*\.insert/);
});

test('publishing a saved draft persists the latest form values before secure publish', () => {
    const html = read('events.html');
    const save = html.indexOf("rpc('save_event_draft_with_capacity_for_branch_secure'");
    const publish = html.indexOf("rpc('publish_event_draft_with_capacity_for_branch_secure'");
    assert.ok(save >= 0, 'edited draft must be saved before publishing');
    assert.ok(publish > save, 'draft updates must commit before publish RPC is called');
    assert.match(html, /ticket_price:\s*document\.getElementById\('event-ticket-price'\)\?\.value/);
    assert.match(html, /image_path:\s*currentEventDraftImagePath/);
});

test('event draft migration isolates drafts in the private schema and forces row security', () => {
    const sql = read('supabase/migrations/20261222091102_event_drafts_workflow.sql');
    assert.match(sql, /CREATE TABLE private\.event_drafts/);
    assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
    assert.match(sql, /FORCE ROW LEVEL SECURITY/);
    assert.match(sql, /REVOKE ALL ON TABLE private\.event_drafts FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(sql, /REVOKE ALL ON FUNCTION public\.save_event_draft_secure\(uuid, jsonb\) FROM PUBLIC, anon/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.publish_event_draft_secure\(uuid\) TO authenticated/);
});

test('draft RPCs enforce church authorization, payload allowlisting and publish validation', () => {
    const sql = read('supabase/migrations/20261222091102_event_drafts_workflow.sql');
    assert.match(sql, /public\.can_create_event\(v_church_id, NULL, v_actor_id, v_profile_id\)/);
    assert.match(sql, /Rebuild the JSON from an explicit allowlist/);
    assert.match(sql, /public\.create_event_secure\(/);
    assert.match(sql, /DELETE FROM private\.event_drafts WHERE id = p_draft_id/);
    assert.match(sql, /Complete the event title, category, location and description before publishing/);
    assert.match(sql, /The event draft was not found/);
});

test('PostgreSQL 17 draft contract covers tenant isolation, incomplete draft save, publish and deletion', () => {
    const sql = read('tests/event-drafts-postgres-contract.sql');
    assert.match(sql, /Cross-church draft update was unexpectedly allowed/);
    assert.match(sql, /Incomplete draft was unexpectedly published/);
    assert.match(sql, /KES/);
    assert.match(sql, /25\.50/);
    assert.match(sql, /EVENT DRAFT WORKFLOW POSTGRESQL CONTRACT PASSED/);
});

test('inline Events page scripts remain syntactically valid', () => {
    const html = read('events.html');
    const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)];
    const executable = scripts.filter(match =>
        !/\bsrc\s*=/.test(match[1]) && !/\btype\s*=\s*["']application\//i.test(match[1])
    );
    assert.ok(executable.length > 0, 'expected inline Events scripts to validate');
    for (const [index, script] of executable.entries()) {
        assert.doesNotThrow(
            () => new vm.Script(script[2], { filename: 'events-inline-' + index + '.js' }),
            'inline Events script ' + index + ' must parse'
        );
    }
});

test('user guidance explains private draft visibility and the explicit publish step', () => {
    const terms = read('terms-of-use.html');
    const how = read('system-flow.html');
    const ai = read('js/believersmeet-ai-knowledge.js');
    assert.match(terms, /A draft is not a published event, is not shown to attendees/i);
    assert.match(how, /Save Draft.*My Drafts/s);
    assert.match(ai, /event draft/i);
    assert.match(ai, /Drafts are private and are not visible to attendees/i);
});

test('replacing an event draft banner cleans up the previous private draft object after save', () => {
    const html = read('events.html');
    assert.match(html, /const previousDraftImagePath = currentEventDraftImagePath/);
    assert.match(html, /previousDraftImagePath && previousDraftImagePath !== currentEventDraftImagePath/);
    assert.match(html, /replaced draft banner could not be removed/);
});

test('Vercel keeps feature work branches ignored and reserves deployments for release branches', () => {
    const config = JSON.parse(read('vercel.json'));
    assert.match(config.ignoreCommand, /\*:\s*work\/\*\) exit 0/);
    assert.doesNotMatch(config.ignoreCommand, /events-save-draft-workflow/);
    assert.doesNotMatch(config.ignoreCommand, /events-native-multicurrency-final/);
});
