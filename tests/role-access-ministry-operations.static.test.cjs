const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Church Dashboard is hidden from non-Church-Admin navigation roles', () => {
    const nav = read('js/workspace-nav.js');
    const dashboard = read('church-dashboard.html');
    assert.ok(nav.includes("const canSeeChurchDashboard = active && profile?.is_blocked === false && role === 'church_admin';"));
    assert.ok(nav.includes("const canSeeAdmin = isPlatformAdmin || (active && ['church_admin', 'admin'].includes(role));"));
    assert.ok(nav.includes("canSeeChurchDashboard ? [{ href: 'church-dashboard.html'"));
    assert.ok(dashboard.includes('<main id="church-dashboard-main" hidden'));
    assert.ok(dashboard.includes("const isChurchAdmin = normalizedRole === 'church_admin';"));
    assert.ok(dashboard.includes("profile.status !== 'active' || profile.is_blocked !== false"));
    assert.ok(dashboard.includes("removeAttribute('hidden')"));
    assert.ok(!dashboard.includes('Viewing Church Dashboard as Super Admin'));
    assert.ok(!dashboard.includes('overrideChurchId'));
});
test('Group leaders use a dedicated church-scoped access helper for group chat', () => {
    const sql = read('supabase/migrations/20261222140000_role_access_ministry_operations.sql');
    const chat = read('group-chat.html');
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.can_access_group_chat/);
    assert.match(sql, /group_record\.created_by,\s*group_record\.leader_user_id,\s*group_record\.group_admin_user_id/);
    assert.match(sql, /actor\.church_id = group_record\.church_id/);
    assert.match(sql, /church\.status = 'approved'/);
    assert.match(sql, /private\.church_has_subscription_entitlement/);
    assert.match(sql, /CREATE POLICY group_messages_select_members[\s\S]*public\.can_access_group_chat\(group_id\)/);
    assert.match(sql, /CREATE POLICY group_messages_insert_members[\s\S]*public\.can_access_group_chat\(group_id\)/);
    assert.match(sql, /chat_voice_messages_read_authorized[\s\S]*public\.can_access_group_chat/);
    assert.match(sql, /chat_voice_messages_upload_authorized[\s\S]*public\.can_access_group_chat/);
    assert.match(sql, /chat_attachments_read_authorized[\s\S]*public\.can_access_group_chat/);
    assert.match(sql, /chat_attachments_upload_authorized[\s\S]*public\.can_access_group_chat/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_group_member_roster_v2/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.create_group_message_notification/);
    assert.match(sql, /group_record\.leader_user_id/);
    assert.match(sql, /AS group_recipient/);
    assert.match(sql, /CREATE TRIGGER notify_group_message_members/);
    assert.match(chat, /get_group_member_roster_v2/);
});

test('Pastors, Deacons and Ushers are eligible only within their own church visitor-follow-up assignment', () => {
    const sql = read('supabase/migrations/20261222140000_role_access_ministry_operations.sql');
    const ui = read('js/visitors.js');
    assert.match(sql, /CREATE OR REPLACE FUNCTION private\.is_church_visitor_followup_worker/);
    assert.match(sql, /profile\.role IN \('pastor', 'deacon', 'usher'\)/);
    assert.match(sql, /profile\.is_verified IS TRUE/);
    assert.match(sql, /profile\.church_id = p_church_id/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.assign_church_visitor/);
    assert.match(sql, /private\.is_church_visitor_followup_worker\(p_assigned_profile_id, v_church_id\)/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION private\.can_access_assigned_church_visitor/);
    assert.match(sql, /assignment\.assigned_profile_id = profile\.id/);
    assert.match(sql, /'visitor_followup_role_auto_eligible'/);
    assert.match(ui, /Pastors, Deacons and Ushers can be assigned directly by the Church Admin/);
    assert.doesNotMatch(sql, /UPDATE public\.profiles SET is_verified/);
});

test('Volunteer slots are archived in Kampala time and past signups are blocked by the database', () => {
    const sql = read('supabase/migrations/20261222140000_role_access_ministry_operations.sql');
    const ui = read('volunteer.html');
    assert.match(sql, /ADD COLUMN IF NOT EXISTS is_archived boolean NOT NULL DEFAULT false/);
    assert.match(sql, /ADD COLUMN IF NOT EXISTS archived_at timestamptz/);
    assert.match(sql, /security_barrier = true, security_invoker = true/);
    assert.match(sql, /Africa\/Kampala/);
    assert.match(sql, /CREATE TRIGGER trg_archive_past_volunteer_slot_before_write/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.archive_past_church_volunteer_slots/);
    assert.match(sql, /bm-archive-past-volunteer-slots/);
    assert.match(sql, /CREATE POLICY volunteer_signups_own_insert[\s\S]*roster\.is_archived IS FALSE/);
    assert.match(sql, /roster\.event_date >= \([\s\S]*Africa\/Kampala/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_volunteer_slot_summaries/);
    assert.match(ui, /getKampalaDateKey/);
    assert.match(ui, /\.select\('id, title, description, event_date, church_id, max_capacity, is_active'\)/);
    assert.match(ui, /slot\.is_active === true/);
    assert.match(ui, /const todayInKampala = getKampalaDateKey\(\)/);
    assert.match(ui, /slot\.event_date >= todayInKampala/);
    assert.match(ui, /This volunteer slot has passed or been archived/);
    assert.doesNotMatch(ui, /is_archived|archived_at/, 'member UI uses only safe roster-view columns');
});

test('Static and runtime PostgreSQL contracts are wired into the feature', () => {
    const workflow = read('.github/workflows/role-access-ministry-operations-postgres.yml');
    const runtime = read('tests/role-access-ministry-operations.runtime.sql');
    assert.match(workflow, /node --test tests\/role-access-ministry-operations\.static\.test\.cjs/);
    assert.match(workflow, /tests\/role-access-ministry-operations\.setup\.sql/);
    assert.match(workflow, /tests\/role-access-ministry-operations\.runtime\.sql/);
    assert.match(runtime, /appointed group leader was not granted access/);
    assert.match(runtime, /appointed group leader did not receive a message notification/);
    assert.match(runtime, /a worker from another church/);
    assert.match(runtime, /assigned Pastor could not access their own visitor follow-up/);
    assert.match(runtime, /expired volunteer slot was not archived/);
    assert.match(runtime, /a member signed up for an expired volunteer slot/);
});

test('Terms, How It Works and BelieversMeet AI Help explain the ministry access boundaries', () => {
    const terms = read('terms-of-use.html');
    const flow = read('system-flow.html');
    const ai = read('js/believersmeet-ai-knowledge.js');
    const roadmap = read('docs/PRODUCT_ROADMAP.md');
    assert.ok(terms.indexOf('<h2 id="attendance">9A.') < terms.indexOf('<h2 id="church-roles-and-ministry-operations">9E.'));
    assert.ok(terms.indexOf('<h2 id="church-roles-and-ministry-operations">9E.') < terms.indexOf('<h2 id="privacy">10.'));
    assert.match(terms, /Church Leadership Dashboard is reserved for an active, unblocked Church Admin/i);
    assert.match(terms, /does not change the person's general account-verification status/i);
    assert.match(terms, /archives it and blocks new signups/i);
    assert.match(flow, /Church Admin and ministry roles/);
    assert.match(flow, /Visitor follow-up and volunteer slots/);
    assert.match(ai, /church-dashboard-access/);
    assert.match(ai, /group-leader-chat-access/);
    assert.match(ai, /visitor-assignment-worker-verification/);
    assert.match(ai, /volunteer-past-slots/);
    assert.match(roadmap, /Role access and ministry operations hardening/);
});

test('Group chat messages notify appointed leaders as well as approved group members', () => {
    const sql = read('supabase/migrations/20261222140000_role_access_ministry_operations.sql');
    const runtime = read('tests/role-access-ministry-operations.runtime.sql');
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.create_group_message_notification/);
    assert.match(sql, /group_record\.leader_user_id/);
    assert.match(sql, /recipient\.status = 'active'/);
    assert.match(sql, /CREATE TRIGGER notify_group_message_members/);
    assert.match(sql, /security_barrier = true, security_invoker = true/);
    assert.match(runtime, /approved group member did not receive a message notification from the appointed leader/);
    assert.match(runtime, /appointed group leader did not receive a message notification/);
});

test('Vercel Preview allowlist is valid JSON and includes the role/ministry branch', () => {
    const config = JSON.parse(read('vercel.json'));
    assert.equal(typeof config.ignoreCommand, 'string');
    assert.ok(config.ignoreCommand.length <= 256, 'Vercel ignoreCommand must remain within the schema limit.');
    assert.ok(config.ignoreCommand.includes('*:work/*) exit 0'), 'Draft role/ministry branches stay out of Vercel until the General Preview promotion.');
});
