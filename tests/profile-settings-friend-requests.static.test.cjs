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

test('Profile keeps incoming-request projections while Fellowship Connect owns member discovery', () => {
    const profile = read('profile.html');
    assert.match(profile, /let approvedChurchesDataset = \[\]/);

    const loaderStart = profile.indexOf('async function fetchDirectoryRecords()');
    const loaderEnd = profile.indexOf('function processDirectoryRecords(', loaderStart);
    assert.ok(loaderStart >= 0 && loaderEnd > loaderStart);
    const loader = profile.slice(loaderStart, loaderEnd);

    assert.match(loader, /churchesResult\.error/);
    assert.match(loader, /const failure = sameChurchResult\.error \|\| otherChurchResult\.error/);
    assert.doesNotMatch(loader, /from\('profiles'\)/);

    const processStart = profile.indexOf('function processDirectoryRecords(');
    const processEnd = profile.indexOf('async function handleProfileUpdateSubmission(', processStart);
    assert.ok(processStart >= 0 && processEnd > processStart);
    const processor = profile.slice(processStart, processEnd);
    assert.match(processor, /only to populate incoming/);
    assert.match(processor, /fellowMembersDataset = Array\.isArray/);
    assert.match(processor, /otherMembersDataset = Array\.isArray/);
    assert.doesNotMatch(processor, /renderOtherChurchesPicker|filterDirectoryByChurch|renderDirectoryCards/);

    const page = read('fellowship-connect.html');
    const script = read('js/fellowship-connect.js');
    assert.match(page, /id="connect-same-church"/);
    assert.match(page, /id="connect-other-churches"/);
    assert.match(page, /id="fellowship-search"/);

    const discoveryStart = script.indexOf('async function loadDiscoveryProfiles()');
    const discoveryEnd = script.indexOf('function getFilteredProfiles()', discoveryStart);
    assert.ok(discoveryStart >= 0 && discoveryEnd > discoveryStart);
    const discovery = script.slice(discoveryStart, discoveryEnd);

    assert.match(discovery, /rpc\('get_chat_directory',\s*\{\s*p_same_church:\s*true\s*\}\)/);
    assert.match(discovery, /rpc\('get_chat_directory',\s*\{\s*p_same_church:\s*false\s*\}\)/);
    assert.match(discovery, /from\('church_directory'\)/);
    assert.match(discovery, /otherChurchProfiles = Array\.isArray\(otherResult\.data\)/);
    assert.match(discovery, /filter\(member => member && member\.id\)/);
    assert.match(discovery, /churchMap\.get\(member\.church_id\)/);
    assert.doesNotMatch(discovery, /\.from\('profiles'\)/, 'member discovery must use the approved directory RPC');
});

test('Cross-church connection requests use server RPCs and render request state in their owning workspaces', () => {
    const profile = read('profile.html');

    const pendingStart = profile.indexOf('async function fetchPendingRequests()');
    const pendingEnd = profile.indexOf('async function refreshConnectionViews()', pendingStart);
    assert.ok(pendingStart >= 0 && pendingEnd > pendingStart, 'incoming request renderer must exist');
    const pending = profile.slice(pendingStart, pendingEnd);
    assert.match(pending, /member\.connection_status === 'pending'/);
    assert.match(pending, /member\.connection_requester_id === member\.id/);
    assert.match(pending, /Boolean\(member\.connection_id\)/);
    assert.match(pending, /acceptRequest\('\$\{sender\.connection_id\}'\)/);
    assert.match(pending, /declineRequest\('\$\{sender\.connection_id\}'\)/);
    assert.match(pending, /sender\.churches\?\.name/);

    const responseStart = profile.indexOf('async function acceptRequest(');
    const responseEnd = profile.indexOf('function safeDirectoryImageUrl(', responseStart);
    assert.ok(responseStart >= 0 && responseEnd > responseStart, 'incoming response handlers must exist');
    const response = profile.slice(responseStart, responseEnd);
    assert.match(response, /rpc\('respond_to_connection'/);
    assert.match(response, /p_response:\s*'accepted'/);
    assert.match(response, /p_response:\s*'rejected'/);
    assert.match(response, /data\?\.status !== 'accepted'/);
    assert.match(response, /data\?\.status !== 'rejected'/);

    const script = read('js/fellowship-connect.js');
    const renderStart = script.indexOf('async function renderCurrentDiscoveryCard()');
    const renderEnd = script.indexOf('function setFellowshipStoryFeedback(', renderStart);
    assert.ok(renderStart >= 0 && renderEnd > renderStart, 'Fellowship Connect discovery renderer must exist');
    const renderer = script.slice(renderStart, renderEnd);
    assert.match(renderer, /Connected/);
    assert.match(renderer, /Request sent/);
    assert.match(renderer, /Review request/);
    assert.match(renderer, /Resend request/);
    assert.match(renderer, /connection_requester_id/);
    assert.match(renderer, /sendFellowshipConnectionRequest/);

    const sendStart = script.indexOf('async function sendFellowshipConnectionRequest(');
    const sendEnd = script.indexOf('function openFellowshipMemberProfile(', sendStart);
    assert.ok(sendStart >= 0 && sendEnd > sendStart, 'outgoing request handler must exist');
    const send = script.slice(sendStart, sendEnd);
    assert.match(send, /rpc\('request_connection',\s*\{\s*p_recipient_id:\s*receiverId\s*\}\)/);
    assert.match(send, /data\?\.status === 'accepted'/);
    assert.match(send, /data\?\.status === 'pending'/);

    const chatStart = script.indexOf('async function openFellowshipChat(');
    const chatEnd = script.indexOf('\n    }', chatStart);
    assert.ok(chatStart >= 0 && chatEnd > chatStart);
    const chat = script.slice(chatStart, chatEnd + 6);
    assert.match(chat, /rpc\('get_chat_contact'/);
    assert.match(chat, /connection_status !== 'accepted'/);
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
