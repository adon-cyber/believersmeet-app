'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const page = read('visitors.html');
const client = read('js/visitors.js');
const welcomePage = read('visitor-welcome.html');
const welcomeClient = read('js/visitor-welcome.js');
const nav = read('js/workspace-nav.js');
const publicChurch = read('public-church.html');
const publicChurchClient = read('js/public-church.js');
const how = read('system-flow.html');
const migration = read('supabase/migrations/20261216190000_church_visitor_management_foundation.sql');
const edge = read('supabase/functions/church-visitor-intake/index.ts');

test('Visitor workspace is connected to shared navigation and How It Works', () => {
    assert.ok(page.includes('js/workspace-nav.js'));
    assert.ok(page.includes('js/visitors.js'));
    assert.ok(nav.includes("href: 'visitors.html'"));
    assert.ok(nav.includes("label: 'Visitors & Follow-Up'"));
    assert.ok(nav.includes("...(active ? [{ href: 'visitors.html'"));
    assert.ok(how.includes('href="visitors.html"'));
    assert.ok(how.includes('Visitors &amp; Follow-Up'));
});

test('Church Admin workspace uses scoped visitor RPCs and never queries private visitor tables directly', () => {
    for (const rpc of [
        'get_church_visitor_intake_settings',
        'configure_church_visitor_intake',
        'get_church_visitor_followup_workers',
        'get_church_visitor_linkable_members',
        'get_church_visitors',
        'create_church_visitor',
        'assign_church_visitor',
        'record_church_visitor_visit',
        'withdraw_church_visitor_consent',
        'link_church_visitor_to_member'
    ]) assert.ok(client.includes("rpc('" + rpc + "'"), 'missing RPC: ' + rpc);
    assert.ok(client.includes("get_my_visitor_admin_branch_options"));
    assert.ok(client.includes("const admin = () => canManageVisitorBranch;"));
    assert.ok(client.includes("Branch Admin · visitor register"));
    assert.ok(client.includes("legacyVisitorPrimaryMode = true"));
    assert.ok(client.includes("profile.role === 'church_admin' && profile.church_id"));
    assert.ok(client.includes('p_consent_confirmed: true'));
    assert.ok(client.includes("p_capture_source: 'staff_assisted'"));
    assert.ok(client.includes('data-link-visitor'));
    assert.ok(client.includes('p_profile_id: profileId'));
    assert.ok(client.includes('p_reason: reason'));
    assert.ok(client.includes('linked_profile_name'));
    assert.ok(client.includes('Link to verified member'));
    assert.ok(client.includes('How was identity confirmed?'));
    assert.ok(client.includes('Link this visitor record to the selected verified member?'));
    assert.ok(!/\.from\(\s*['"]church_visitors['"]/.test(client));
    assert.ok(!/\.from\(\s*['"]private\.church_visitor/.test(client));
});

test('Assigned-worker page loads only current assignments and records limited follow-up activity', () => {
    assert.ok(client.includes("rpc('get_my_assigned_church_visitors'"));
    assert.ok(client.includes("rpc('record_my_church_visitor_followup'"));

    assert.ok(client.includes('p_assignment_id: form.dataset.followupForm'));
    assert.ok(client.includes('p_operational_note: form.elements.note.value.trim() || null'));
    assert.ok(client.includes('Unassigned members cannot browse the church visitor register.'));
    assert.ok(client.includes("data-action=\"worker-withdraw\""));
    assert.ok(client.includes('No counselling or sensitive case details.'));
});

test('Church Admin visitor form and public welcome form both require explicit consent', () => {
    assert.ok(page.includes('visitor-staff-consent'));
    assert.ok(page.includes('visitor-consent-text'));
    assert.ok(page.includes('visitor-retention-days'));
    assert.ok(page.includes('Enable public visitor intake for this church'));
    assert.ok(page.includes('visitor-retention-health'));
    assert.ok(client.includes('s.retention_job_ready === true'));
    assert.ok(client.includes('daily at 02:15 Africa/Kampala'));
    assert.ok(client.includes('36 hours'));

    assert.ok(page.includes('visitor-qr-output'));
    assert.ok(page.includes('qrcodejs'));
    assert.ok(client.includes("link.searchParams.set('source', 'church_qr')"));
    assert.ok(client.includes('new window.QRCode(qrOutput'));

    assert.ok(welcomePage.includes('welcome-consent'));
    assert.ok(welcomeClient.includes("public-church.html?id="));
    assert.ok(welcomePage.includes('I agree to this church using the contact details'));
    assert.ok(welcomePage.includes('You may visit without submitting this form.'));
    assert.ok(welcomeClient.includes("const consent ="));
    assert.ok(welcomeClient.includes('consentGiven: true'));
    assert.ok(welcomeClient.includes("functions.invoke('church-visitor-intake'"));
    assert.ok(welcomeClient.includes("get_public_church_visitor_intake_config"));
});

test('public welcome retries reuse one idempotency key until the server confirms receipt', () => {
    assert.ok(welcomeClient.includes('let pendingIdempotencyKey = null'));
    assert.ok(welcomeClient.includes('if (!pendingIdempotencyKey) pendingIdempotencyKey = crypto.randomUUID()'));
    assert.ok(welcomeClient.includes('idempotencyKey: pendingIdempotencyKey'));
    assert.ok(welcomeClient.includes('pendingIdempotencyKey = null;'));
    assert.ok(!welcomeClient.includes('idempotencyKey: crypto.randomUUID()'));
});

test('Public welcome route is linked from the approved Public Church profile without exposing the register', () => {
    assert.ok(publicChurch.includes('request-church-welcome-btn'));
    assert.ok(publicChurchClient.includes('updateVisitorWelcomeButton(church.id)'));
    assert.ok(publicChurchClient.includes('get_public_church_visitor_intake_config'));
    assert.ok(publicChurchClient.includes("button.hidden = true"));
    assert.ok(publicChurchClient.includes('visitor-welcome.html?church_id='));
    assert.ok(publicChurchClient.includes("button.hidden = false"));
    assert.ok(!/get_church_visitors|church_visitors/.test(publicChurchClient));
});

test('Public edge intake keeps service credentials server-side and returns no visitor identity', () => {
    assert.ok(edge.includes('SUPABASE_SERVICE_ROLE_KEY'));
    assert.ok(edge.includes('HMAC'));
    assert.ok(edge.includes('cf-connecting-ip'));
    assert.ok(edge.includes('submit_church_visitor_intake'));
    assert.ok(edge.includes('body.consentGiven !== true'));
    assert.ok(edge.includes('Do not return visitor IDs, contact data'));
    assert.ok(!/console\.(log|error)\([^\n]*(email|phone|displayName|rawBody)/i.test(edge));
});

test('Public config and eligible worker directory RPCs have separate scopes', () => {
    const publicConfig = migration.slice(
        migration.indexOf('CREATE OR REPLACE FUNCTION public.get_public_church_visitor_intake_config'),
        migration.indexOf('CREATE OR REPLACE FUNCTION public.get_church_visitor_followup_workers')
    );
    const workerList = migration.slice(
        migration.indexOf('CREATE OR REPLACE FUNCTION public.get_church_visitor_followup_workers'),
        migration.indexOf('CREATE OR REPLACE FUNCTION public.get_church_visitor_linkable_members')
    );
    const memberPicker = migration.slice(
        migration.indexOf('CREATE OR REPLACE FUNCTION public.get_church_visitor_linkable_members'),
        migration.indexOf('CREATE OR REPLACE FUNCTION public.create_church_visitor')
    );
    assert.ok(workerList.includes('private.can_manage_church_visitors(v_church_id)'));
    assert.ok(workerList.includes("p.status = 'active'"));
    assert.ok(workerList.includes('COALESCE(p.is_blocked, false) IS FALSE'));
    assert.ok(workerList.includes('p.is_verified IS TRUE'));
    assert.ok(workerList.includes("p.role NOT IN ('super_admin', 'super-admin')"));
    assert.ok(workerList.includes('NOT public.is_platform_admin(p.id)'));
    assert.ok(!workerList.toLowerCase().includes('email'));
    assert.ok(!workerList.toLowerCase().includes('phone'));
    assert.ok(memberPicker.includes('u.email_confirmed_at IS NOT NULL'));
    assert.ok(memberPicker.includes('p.is_verified IS TRUE'));
    assert.ok(memberPicker.includes("p.role NOT IN ('church_admin', 'super_admin', 'super-admin')"));
    assert.ok(memberPicker.includes('NOT public.is_platform_admin(p.id)'));
    assert.ok(memberPicker.includes('linked.linked_profile_id = p.id'));
});
