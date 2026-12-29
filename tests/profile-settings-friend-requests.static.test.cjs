const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Profile fellowship directory uses the approved, limited directory RPC for both church scopes', () => {
    const html = read('profile.html');
    const start = html.indexOf('async function fetchDirectoryRecords()');
    const end = html.indexOf('function processDirectoryRecords(', start);
    assert.ok(start >= 0 && end > start, 'directory loader must exist');
    const loader = html.slice(start, end);

    assert.match(loader, /rpc\('get_chat_directory',\s*\{\s*p_same_church:\s*true\s*\}\)/);
    assert.match(loader, /rpc\('get_chat_directory',\s*\{\s*p_same_church:\s*false\s*\}\)/);
    assert.match(loader, /from\('church_directory'\)/);
    assert.doesNotMatch(loader, /from\('profiles'\)/, 'the directory must not bypass profiles RLS');
    assert.match(html, /function processDirectoryRecords\(sameChurchMembers, otherChurchMembers, churches/);
});

test('Fellowship Connect owns approved church discovery and profile visibility remains server-enforced', () => {
    const profile = read('profile.html');
    const page = read('fellowship-connect.html');
    const script = read('js/fellowship-connect.js');
    const loaderStart = script.indexOf('async function loadDiscoveryProfiles()');
    const loaderEnd = script.indexOf('function ', loaderStart + 35);
    assert.ok(loaderStart >= 0 && loaderEnd > loaderStart);
    const loader = script.slice(loaderStart, loaderEnd);

    assert.match(profile, /id="profile-visibility-select"/);
    assert.match(profile, /option value="everyone"/);
    assert.match(profile, /option value="connected_only"/);
    assert.match(profile, /profile_visibility/);
    assert.match(profile, /href="fellowship-connect\.html"/);
    assert.match(page, /discovery-card-container/);
    assert.match(loader, /get_chat_directory/);
    assert.match(loader, /p_same_church: true/);
    assert.match(loader, /p_same_church: false/);
    assert.match(loader, /church_directory/);
    assert.match(loader, /filter\(member => member && member\.id\)/);
});

test('Cross-church requests use Fellowship Connect RPCs and incoming choices stay server-authorized', () => {
    const profile = read('profile.html');
    const connect = read('js/fellowship-connect.js');

    assert.match(connect, /sendFellowshipConnectionRequest/);
    assert.match(connect, /rpc\('request_connection'/);
    assert.match(connect, /p_recipient_id: receiverId/);
    assert.match(connect, /Your connection request has been sent/);
    assert.match(connect, /member-profile\.html\?id=/);

    assert.match(profile, /async function fetchPendingRequests/);
    assert.match(profile, /member\.connection_requester_id === member\.id/);
    assert.match(profile, /async function acceptRequest/);
    assert.match(profile, /async function declineRequest/);
    assert.match(profile, /rpc\('respond_to_connection'/);
    assert.match(profile, /p_response:\s*'accepted'/);
    assert.match(profile, /p_response:\s*'rejected'/);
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
