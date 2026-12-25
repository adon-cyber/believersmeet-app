const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('platform workflow migration preflights required objects and uses restricted security-definer helpers', () => {
    const sql = read('supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql');
    assert.match(sql, /BEGIN;[\s\S]*SET LOCAL lock_timeout/);
    assert.match(sql, /to_regclass\('private\.church_visitors'\)/);
    assert.match(sql, /to_regclass\('private\.church_visitor_assignments'\)/);
    assert.match(sql, /to_regclass\('private\.church_visitor_followup_log'\)/);
    assert.match(sql, /to_regclass\('private\.church_visitor_audit_log'\)/);
    const functions = [
        'private.can_access_group_chat',
        'private.can_reply_to_group_message',
        'public.edit_my_message',
        'private.can_access_assigned_church_visitor',
        'private.can_view_my_visitor_followup_report',
        'public.get_church_visitor_followup_workers',
        'public.assign_church_visitor',
        'public.consume_believersmeet_ai_quota'
    ];
    for (const name of functions) {
        const idx = sql.indexOf('FUNCTION ' + name + '(');
        assert.ok(idx >= 0, 'required helper exists: ' + name);
        const section = sql.slice(idx, Math.min(sql.length, idx + 500));
        assert.match(section, /SECURITY DEFINER/);
        assert.match(section, /SET search_path TO ''/);
    }
});

test('appointed group leaders can chat but do not gain group-management permissions', () => {
    const sql = read('supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql');
    const groupsPage = read('groups.html');
    const groupChat = read('group-chat.html');
    assert.match(sql, /group_row\.leader_user_id = auth\.uid\(\)/);
    assert.match(sql, /private\.can_manage_group_membership\(p_group_id\)/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION private\.can_reply_to_group_message/);
    assert.match(sql, /parent_message\.group_id = p_group_id/);
    assert.match(groupsPage, /const isGroupLeader = group\.leader_user_id === currentUser\?\.id/);
    assert.match(groupsPage, /const canEnterGroup = isMember \|\| isAdmin \|\| isGroupAdmin \|\| isGroupLeader/);
    assert.match(groupChat, /get_group_member_roster_v2/);
    assert.match(groupChat, /appointed group-leader access/);
});

test('message edit RPC permits own old plain-text messages but protects voice, attachments and Finance inquiries', () => {
    const sql = read('supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql');
    const direct = read('chat.html');
    const group = read('group-chat.html');
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.edit_my_message\(\s*p_message_id uuid,\s*p_new_content text\s*\)/);
    assert.match(sql, /message\.sender_id = v_actor/);
    assert.match(sql, /BMVOICE1:%/);
    assert.match(sql, /BMATTACH1:%/);
    assert.match(sql, /COALESCE\(v_message\.department, 'general'\) <> 'general'/);
    assert.match(sql, /COALESCE\(v_message\.receiver_id, v_message\.recipient_id\)/);
    assert.match(sql, /edited_at = pg_catalog\.clock_timestamp\(\)/);
    assert.doesNotMatch(sql.slice(sql.indexOf('CREATE OR REPLACE FUNCTION public.edit_my_message'), sql.indexOf('-- ---------------------------------------------------------------------------\n-- 3. VOLUNTEER')), /created_at\s*[<>]=?/);
    assert.match(direct, /async function editDirectMessage/);
    assert.match(direct, /rpc\('edit_my_message'/);
    assert.match(direct, /msg\.edited_at/);
    assert.match(group, /async function editGroupMessage/);
    assert.match(group, /rpc\('edit_my_message'/);
    assert.match(group, /msg\.edited_at/);
});

test('voice messages are local previews until the user explicitly presses Send', () => {
    const recorder = read('js/voice-message-recorder.js');
    const direct = read('chat.html');
    const group = read('group-chat.html');
    assert.match(recorder, /Listen before sending/);
    assert.match(recorder, /audio\.controls = true/);
    assert.match(recorder, /data-voice-preview-send/);
    assert.match(recorder, /data-voice-preview-discard/);
    assert.match(recorder, /onComplete\(recording\.blob/);
    assert.match(recorder, /contextsMatch\(recording\.context, latestContext\)/);
    assert.match(direct, /previewElement: document\.getElementById\('direct-voice-preview'\)/);
    assert.match(direct, /getContext: \(\) => targetUser/);
    assert.match(group, /previewElement: document\.getElementById\('group-voice-preview'\)/);
    assert.match(group, /getContext: \(\) => currentUser && groupData/);
});

test('Church Dashboard navigation and direct access are restricted to active Church Admin accounts', () => {
    const nav = read('js/workspace-nav.js');
    const dashboard = read('church-dashboard.html');
    const settingsApi = read('api/pesapal-settings.js');
    assert.ok(nav.includes("const canSeeChurchDashboard = active && profile?.is_blocked === false && role === 'church_admin';"));
    assert.ok(nav.includes("canSeeChurchDashboard ? [{ href: 'church-dashboard.html'"));
    assert.ok(nav.includes("const canSeeAdmin = isPlatformAdmin || (active && ['church_admin', 'admin'].includes(role));"));
    assert.ok(dashboard.includes("const isChurchAdmin = normalizedRole === 'church_admin';"));
    assert.ok(dashboard.includes("profile.status !== 'active' || profile.is_blocked !== false"));
    assert.ok(dashboard.includes('id="church-dashboard-main" hidden'));
    assert.ok(dashboard.includes('userChurchId = profile.church_id'));
    assert.ok(!dashboard.includes("const isChurchAdmin = ['admin', 'church_admin']"));
    assert.ok(settingsApi.includes("return role === 'church_admin' && profile.church_id === churchId;"));
    assert.ok(!settingsApi.includes("return ['admin', 'church_admin'].includes(role)"));
    assert.ok(!dashboard.includes('overrideChurchId'));
    assert.ok(!dashboard.includes('isPlatformSuperAdmin'));
});
test('visitor assignment verification is local to the assignment and does not change global profile verification', () => {
    const sql = read('supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql');
    const visitorsJs = read('js/visitors.js');
    assert.match(sql, /worker_verified_at/);
    assert.match(sql, /worker_verified_by/);
    assert.match(sql, /worker_verification_method = 'church_admin_assignment'/);
    assert.match(sql, /profile\.role IN \('pastor', 'deacon', 'usher'\)/);
    assert.match(sql, /v_worker_role IN \('pastor', 'deacon', 'usher'\)/);
    assert.match(sql, /worker_verified_by[\s\S]*v_actor/);
    assert.doesNotMatch(sql, /UPDATE\s+public\.profiles[\s\S]{0,300}is_verified/i);
    assert.match(visitorsJs, /Pastors, Deacons and Ushers can be assigned directly by the Church Admin/);
});

test('expired and archived volunteer slots are hidden from member signup and blocked by the Kampala date', () => {
    const sql = read('supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql');
    const page = read('volunteer.html');
    assert.ok(sql.includes('roster.is_active IS TRUE'));
    assert.ok(sql.includes("AT TIME ZONE 'Africa/Kampala'"));
    assert.ok(page.includes('getKampalaDateKey'));
    assert.ok(page.includes('slot.is_active === true'));
    assert.doesNotMatch(page, /\\.select\\([^)]*\\bis_archived\\b/);
    assert.doesNotMatch(page, /slot\\.is_archived|targetSlot\\.is_archived/);
    assert.ok(page.includes('slot.event_date >= todayInKampala'));
    assert.ok(page.includes('This volunteer slot has passed or been archived'));
    assert.ok(page.includes('targetSlot.is_active !== true'));
});

test('Prayer Wall is the only Feed prayer-request entry point', () => {
    const feed = read('feed.html');
    assert.doesNotMatch(feed, /<option[^>]+value="Prayer Request"/i);
    assert.match(feed, /href="prayer-wall\.html"/);
});

test('Programmes does not show TBD for an unset date', () => {
    const programmes = read('programmes.html');
    assert.doesNotMatch(programmes, /'TBD'/);
    assert.match(programmes, /dateBadgeMarkup/);
    assert.match(programmes, /Date to be announced/);
});

test('persistent Light/Dark/System theme and calendar-aware seasonal accents are available', () => {
    const theme = read('js/theme.js');
    const themeCss = read('css/theme-mode.css');
    const seasonal = read('js/seasonal-ambiance.js');
    const seasonalCss = read('css/seasonal-ambiance.css');
    const nav = read('js/workspace-nav.js');
    assert.match(theme, /localStorage\.getItem\(STORAGE_KEY\)/);
    assert.match(theme, /localStorage\.setItem\(STORAGE_KEY, next\)/);
    assert.match(theme, /prefers-color-scheme: dark/);
    assert.match(theme, /data-bm-theme-toggle/);
    assert.match(themeCss, /html\[data-bm-theme="dark"\]/);
    assert.match(nav, /id="bm-theme-toggle" data-bm-theme-toggle/);
    for (const season of ['christmas', 'new-year', 'easter', 'pentecost', 'lent']) {
        assert.ok(seasonal.includes("id: '" + season + "'"), 'season exists: ' + season);
        assert.ok(seasonalCss.includes('data-season="' + season + '"'), 'season styling exists: ' + season);
    }
    assert.match(seasonal, /timeZone: 'Africa\/Kampala'/);
    assert.match(seasonalCss, /prefers-reduced-motion/);
});

test('Accounting uses the blue/white visibility stylesheet and preserves white button text', () => {
    const html = read('accounting.html');
    const css = read('css/accounting-visibility-vibrant.css');
    assert.match(html, /css\/accounting-visibility-vibrant\.css/);
    assert.match(css, /\.bm-accounting-page main \.bm-card :is\(label, legend, \.form-label, \.bm-field-label\)/);
    assert.match(css, /--bm-accounting-field-border/);
    assert.match(css, /focus-visible/);
    assert.doesNotMatch(css, /\.text-white\)/);
    assert.match(css, /html\[data-bm-theme="dark"\]/);
});

test('the integration branch is enabled for Vercel Preview with valid configuration', () => {
    const config = JSON.parse(read('vercel.json'));
    assert.equal(typeof config.ignoreCommand, 'string');
    assert.ok(config.ignoreCommand.length <= 256, 'Vercel ignoreCommand must remain within the schema limit.');
    assert.ok(config.ignoreCommand.includes('*:work/*) exit 0'), 'Draft work branches must not consume Preview build slots before promotion.');
    assert.ok(config.ignoreCommand.length <= 256, 'Vercel ignoreCommand must remain within the schema limit.');
    assert.ok(config.ignoreCommand.includes('*:work/*) exit 0'));
});

test('BelieversMeet AI uses an authenticated server endpoint, private key and daily quota', () => {
    const api = read('api/believersmeet-ai.js');
    const page = read('believersmeet-ai.html');
    const client = read('js/believersmeet-ai.js');
    const guide = read('lib/believersmeet-ai-guidance.js');
    const migration = read('supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql');
    assert.match(api, /process\.env\.OPENAI_API_KEY/);
    assert.match(api, /getSupabaseUserContext\(token\)/);
    assert.match(api, /consume_believersmeet_ai_quota/);
    assert.match(api, /https:\/\/api\.openai\.com\/v1\/responses/);
    assert.match(api, /store:\s*false/);
    assert.match(api, /BELIEVERSMEET_AI_MODEL\s*\|\|\s*'gpt-6\.2-sol'/);
    assert.match(api, /max_output_tokens:\s*750/);
    assert.doesNotMatch(api, /SUPABASE_SERVICE_ROLE_KEY|OPENAI_API_KEY\s*=/);
    assert.match(client, /fetch\('\/api\/believersmeet-ai'/);
    assert.match(client, /getSession\(\)/);
    assert.match(guide, /The application does not persist AI conversations/);
    assert.match(migration, /request_count < 25/);
    assert.match(migration, /private\.believersmeet_ai_usage/);
    assert.match(page, /bm-ai-clear/);
});

test('Terms, Privacy, How It Works and AI Help document the real AI data flow and UX changes', () => {
    const terms = read('terms-of-use.html');
    const privacy = read('privacy-notice.html');
    const flow = read('system-flow.html');
    const knowledge = read('js/believersmeet-ai-knowledge.js');
    assert.equal((terms.match(/id="believersmeet-ai"/g) || []).length, 1);
    assert.match(terms, /id="chat-volunteer-prayer"/);
    assert.match(terms, /limited number of recent turns/);
    assert.match(terms, /global account-verification status/);
    assert.match(privacy, /BelieversMeet AI provider processing/);
    assert.match(privacy, /store|retention|provider-side/i);
    assert.match(flow, /BelieversMeet AI/);
    assert.match(knowledge, /theme-and-seasonal-ambiance/);
    assert.match(knowledge, /chat-voice-preview-message-edit/);
    assert.match(knowledge, /visitor-assignment-worker-verification/);
});
