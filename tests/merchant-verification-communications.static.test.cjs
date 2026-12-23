const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('merchant verification data and audit objects remain private with forced RLS', () => {
    const sql = read('supabase/migrations/20261222130000_merchant_verification_communications.sql');
    for (const table of [
        'merchant_verification_threads',
        'merchant_verification_messages',
        'merchant_verification_attachments',
        'merchant_verification_thread_reads',
        'merchant_verification_thread_audit'
    ]) {
        assert.match(sql, new RegExp('CREATE TABLE private\\.' + table));
        assert.match(sql, new RegExp('ALTER TABLE private\\.' + table + ' ENABLE ROW LEVEL SECURITY'));
        assert.match(sql, new RegExp('ALTER TABLE private\\.' + table + ' FORCE ROW LEVEL SECURITY'));
    }
    assert.match(sql, /REVOKE ALL ON TABLE[\s\S]*FROM PUBLIC, anon, authenticated, service_role/);
});

test('all public RPCs are security-definer functions with an empty search path and restricted execute grants', () => {
    const sql = read('supabase/migrations/20261222130000_merchant_verification_communications.sql');
    const functions = [
        'can_access_merchant_verification_thread',
        'can_delete_unattached_merchant_verification_evidence',
        'list_my_merchant_verification_threads',
        'get_my_merchant_verification_thread',
        'mark_my_merchant_verification_thread_read',
        'create_merchant_verification_request',
        'send_merchant_verification_message',
        'review_merchant_verification_thread'
    ];
    for (const name of functions) {
        const start = sql.indexOf('FUNCTION public.' + name + '(');
        assert.ok(start >= 0, 'function exists: ' + name);
        const header = sql.slice(start, Math.min(sql.length, start + 500));
        assert.match(header, /SECURITY DEFINER/);
        assert.match(header, /SET search_path TO ''/);
        const revokeStart = sql.indexOf('REVOKE ALL ON FUNCTION public.' + name, start);
        assert.ok(revokeStart > start, 'function execute privileges are revoked: ' + name);
    }
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.create_merchant_verification_request[\s\S]*TO authenticated/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.review_merchant_verification_thread[\s\S]*TO authenticated/);
});

test('thread creation is church- and currency-scoped, Accounting-gated and duplicate-safe', () => {
    const sql = read('supabase/migrations/20261222130000_merchant_verification_communications.sql');
    assert.match(sql, /CREATE UNIQUE INDEX merchant_verification_one_open_thread_per_currency_idx/);
    assert.match(sql, /ON CONFLICT \(church_id, currency_code\)[\s\S]*WHERE status NOT IN \('rejected', 'closed'\)[\s\S]*DO NOTHING/);
    assert.match(sql, /Only an allowlisted Super Admin may create a merchant verification request/);
    assert.match(sql, /accounting_church_currencies/);
    assert.match(sql, /No active Church Admin is available to receive this verification request/);
});

test('notifications route to the receiving Church Admin and the allowlisted platform admins', () => {
    const sql = read('supabase/migrations/20261222130000_merchant_verification_communications.sql');
    assert.match(sql, /INSERT INTO public\.notifications/);
    assert.match(sql, /profile\.role IN \('admin', 'church_admin'\)/);
    assert.match(sql, /private\.platform_admins AS platform_admin/);
    assert.match(sql, /'merchant_verification'/);
    assert.match(sql, /merchant_verification_thread=/);
});

test('evidence storage is private, restricted to thread participants and limited to approved file types', () => {
    const sql = read('supabase/migrations/20261222130000_merchant_verification_communications.sql');
    assert.match(sql, /'merchant-verification-evidence'[\s\S]*false[\s\S]*10485760/);
    assert.match(sql, /application\/pdf/);
    assert.match(sql, /image\/jpeg/);
    assert.match(sql, /image\/png/);
    assert.match(sql, /image\/webp/);
    assert.match(sql, /CREATE POLICY merchant_verification_evidence_upload/);
    assert.match(sql, /CREATE POLICY merchant_verification_evidence_read/);
    assert.match(sql, /CREATE POLICY merchant_verification_evidence_cleanup_unattached/);
    assert.match(sql, /public\.can_access_merchant_verification_thread/);
    assert.match(sql, /public\.can_delete_unattached_merchant_verification_evidence/);
});

test('evidence acceptance never enables the separate event Pesapal currency capability', () => {
    const sql = read('supabase/migrations/20261222130000_merchant_verification_communications.sql');
    const start = sql.indexOf('CREATE OR REPLACE FUNCTION public.review_merchant_verification_thread');
    assert.ok(start >= 0);
    const review = sql.slice(start);
    assert.match(review, /v_decision = 'evidence_accepted'/);
    assert.match(review, /written Pesapal confirmation reference/);
    assert.match(review, /'currency_enabled', false/);
    assert.doesNotMatch(review, /UPDATE\s+private\.church_pesapal_currency_capabilities/i);
    assert.match(review, /never enables Pesapal event-ticket checkout/i);
    assert.match(sql, /accepted merchant verification conversation for this church and currency/i);
    assert.match(sql, /private\.super_admin_set_church_pesapal_currency_capability_unlinked_v1/);
});

test('Super Admin and Church Admin workspaces share the secure conversation client', () => {
    const admin = read('super-admin.html');
    const church = read('church-dashboard.html');
    const js = read('js/merchant-verification-communications.js');
    assert.match(admin, /id="merchant-verification-centre" data-mode="super-admin"/);
    assert.match(church, /id="merchant-verification-centre" data-mode="church-admin"/);
    assert.match(admin, /<section hidden id="merchant-verification-centre" data-mode="super-admin"/);
    assert.match(church, /<section hidden id="merchant-verification-centre" data-mode="church-admin"/);
    assert.match(js, /root\.classList\.remove\('hidden'\)/);
    assert.match(admin, /js\/merchant-verification-communications\.js/);
    assert.match(church, /js\/merchant-verification-communications\.js/);
    for (const rpc of [
        'list_my_merchant_verification_threads',
        'get_my_merchant_verification_thread',
        'mark_my_merchant_verification_thread_read',
        'create_merchant_verification_request',
        'send_merchant_verification_message',
        'review_merchant_verification_thread'
    ]) {
        assert.ok(js.includes(rpc), 'client calls ' + rpc);
    }
    assert.match(js, /is_super_admin/);
    assert.match(js, /createSignedUrl/);
    assert.match(js, /merchant-verification-evidence/);
    assert.match(js, /merchant_verification/);
    assert.doesNotMatch(js, /service_role|SUPABASE_SERVICE_ROLE_KEY/);
});

test('Terms, How It Works, AI Help and roadmap explain the communication and separate capability step', () => {
    const terms = read('terms-of-use.html');
    const flow = read('system-flow.html');
    const ai = read('js/believersmeet-ai-knowledge.js');
    const roadmap = read('docs/PRODUCT_ROADMAP.md');
    assert.match(terms, /private Merchant Verification Communication Centre/);
    assert.match(terms, /Never send Pesapal consumer keys, secrets/);
    assert.match(terms, /does not activate a merchant currency/i);
    assert.match(flow, /Private merchant verification conversation/);
    assert.match(ai, /merchant-verification-communications/);
    assert.match(ai, /Evidence accepted means the review is recorded/);
    assert.match(roadmap, /Private Pesapal merchant verification communication centre/);
});

test('stacked pull request includes its dedicated PostgreSQL contract workflow', () => {
    const workflow = read('.github/workflows/merchant-verification-comms-contract.yml');
    assert.match(workflow, /work\/events-native-multicurrency-final-20261222/);
    assert.match(workflow, /work\/merchant-verification-comms-20261222/);
    assert.match(workflow, /createdb[\s\S]*merchant_verification_test/);
    assert.match(workflow, /node --test tests\/merchant-verification-communications\.static\.test\.cjs/);
});
