const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Fellowship Connect uses the approved limited directory RPC for both church scopes', () => {
    const html = read('fellowship-connect.html');
    const js = read('js/fellowship-connect.js');

    assert.match(js, /rpc\('get_chat_directory',\s*\{\s*p_same_church:\s*true\s*\}\)/);
    assert.match(js, /rpc\('get_chat_directory',\s*\{\s*p_same_church:\s*false\s*\}\)/);
    assert.match(js, /from\('church_directory'\)/);
    assert.doesNotMatch(js, /\.from\('profiles'\)\s*\.select\('id, full_name, role, church_id, home_cell/);
    assert.match(html, /id="connect-same-church"/);
    assert.match(html, /id="connect-other-churches"/);
    assert.match(html, /id="fellowship-search"/);
    assert.match(html, /id="discovery-filter-verification"/);
});

test('My Profile keeps incoming connection requests, separate from member discovery', () => {
    const html = read('profile.html');

    assert.match(html, /async function fetchDirectoryRecords\(\)/);
    assert.match(html, /get_chat_directory/);
    assert.match(html, /async function fetchPendingRequests\(\)/);
    assert.match(html, /connection_requester_id === member\.id/);
    assert.match(html, /async function acceptRequest\(/);
    assert.match(html, /async function declineRequest\(/);
    assert.match(html, /rpc\('respond_to_connection'/);
    assert.doesNotMatch(html, /id="fellowship-directory-section"|function renderDirectoryCards/);
});

test('Cross-church connection requests use server RPCs and render request state in Fellowship Connect', () => {
    const js = read('js/fellowship-connect.js');

    assert.match(js, /rpc\('request_connection'/);
    assert.match(js, /p_recipient_id:\s*receiverId/);
    assert.match(js, /Request sent/);
    assert.match(js, /Connected/);
    assert.match(js, /Review request/);
    assert.match(js, /Resend request/);
    assert.match(js, /Request declined/);
    assert.match(js, /data\?\.request_sent === true/);
});
test('Settings keeps church membership read-only and directs unlinked members to Join Church', () => {
    const html = read('settings.html');
    const updateStart = html.indexOf('async function updateProfile(');
    const updateEnd = html.indexOf('async function uploadProfileImage(', updateStart);
    assert.ok(updateStart >= 0 && updateEnd > updateStart);
    const update = html.slice(updateStart, updateEnd);
    assert.doesNotMatch(update, /updatePayload\.church_id/);
    assert.doesNotMatch(update, /selectedChurchId/);
    assert.match(html, /id="church-select"[^>]*disabled/);
    assert.match(html, /join-church\.html/);
    assert.match(html, /getElementById\('profile-name-field'\)\?\.classList\.add\('hidden'\)/);
    assert.match(html, /from\('church_directory'\)/);
    assert.match(html, /Church-owned profile/);
});

test('Church Status uses the shared workspace shell and preserves secure application status actions', () => {
    const html = read('church-status.html');
    assert.match(html, /css\/workspace-nav\.css/);
    assert.match(html, /js\/workspace-nav\.js/);
    assert.match(html, /js\/church-branding\.js/);
    assert.match(html, /bg-slate-50 min-h-screen/);
    assert.match(html, /get_my_church_application_status_v2/);
    assert.match(html, /createSignedUrl\(documentRecord\.storage_path, 300\)/);
    assert.match(html, /add_my_church_application_document/);
    assert.match(html, /status === 'approved' && Boolean\(application\.join_code\)/);
    assert.match(html, /id="refresh-status-btn"/);
    assert.match(html, /id="application-documents-panel"/);
});

test('Connection request RPC migration requires both parties to belong to active approved churches', () => {
    const sql = read('supabase/migrations/20261212105820_secure_approved_church_connections.sql');
    assert.match(sql, /actor_church\.status = 'approved'/);
    assert.match(sql, /recipient_church\.status = 'approved'/);
    assert.match(sql, /actor\.status = 'active'/);
    assert.match(sql, /recipient\.status = 'active'/);
    assert.match(sql, /COALESCE\(actor\.is_blocked, false\) = false/);
    assert.match(sql, /COALESCE\(recipient\.is_blocked, false\) = false/);
    assert.match(sql, /REVOKE ALL ON FUNCTION public\.request_connection\(uuid\) FROM PUBLIC, anon, authenticated/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.request_connection\(uuid\) TO authenticated/);
});
