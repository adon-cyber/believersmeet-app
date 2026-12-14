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

test('Profile exposes all approved church communities and keeps member lookup independent of church-logo lookup', () => {
    const html = read('profile.html');
    assert.match(html, /let approvedChurchesDataset = \[\]/);
    assert.match(html, /get_chat_directory', \{ p_same_church: false \}/);
    assert.match(html, /churchesResult\.error/);
    assert.match(html, /renderOtherChurchesPicker\(dataset\)/);
    assert.match(html, /filterDirectoryByChurch\(churchId\)/);
    assert.match(html, /activeDirectoryChurchFilter/);
    assert.match(html, /approvedChurchesDataset\.filter\(church => church\.id && church\.id !== ownChurchId\)/);
    assert.match(html, /No friend request is needed/);
});

test('Cross-church connection requests use server RPCs and render request state', () => {
    const html = read('profile.html');
    const sendStart = html.indexOf('async function sendConnectionRequest(');
    const sendEnd = html.indexOf('async function acceptRequest(', sendStart);
    assert.ok(sendStart >= 0 && sendEnd > sendStart, 'connection request handlers must exist');
    const send = html.slice(sendStart, sendEnd);
    assert.match(send, /rpc\('request_connection'/);
    assert.match(send, /p_recipient_id:\s*recipientId/);

    const responseStart = html.indexOf('async function acceptRequest(');
    const responseEnd = html.indexOf('function safeDirectoryImageUrl(', responseStart);
    assert.ok(responseStart >= 0 && responseEnd > responseStart, 'incoming request response handlers must exist');
    const response = html.slice(responseStart, responseEnd);
    assert.match(response, /rpc\('respond_to_connection'/);
    assert.match(response, /p_response:\s*'accepted'/);
    assert.match(response, /p_response:\s*'rejected'/);

    const rendererStart = html.indexOf('function connectionActionMarkup(');
    const rendererEnd = html.indexOf('function renderDirectoryCards(', rendererStart);
    assert.ok(rendererStart >= 0 && rendererEnd > rendererStart);
    const renderer = html.slice(rendererStart, rendererEnd);
    assert.match(renderer, /Connected/);
    assert.match(renderer, /Request sent/);
    assert.match(renderer, /Review request/);
    assert.match(renderer, /Send again/);
    assert.match(html, /connection_requester_id === member\.id/);
    assert.match(html, /sender\.churches\?\.name/);
    assert.doesNotMatch(html, /member-profile\.html\?id=\$\{(?:sender|member)\.id\}/, 'limited directory projections must not link to full private profiles');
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
