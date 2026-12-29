import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const projectRoot = join(dirname(fileURLToPath(import.meta.url)), '..');
const readProjectFile = relativePath => readFileSync(join(projectRoot, relativePath), 'utf8');
import { classifyCommunityText, findProfanity, getBlockedCategories } from '../lib/community-moderation-policy.js';
import { parseSubmittedFields } from '../lib/community-moderation-handler.js';

test('common explicit profanity is detected after punctuation normalization', () => {
    assert.equal(findProfanity('That is f.u.c.k.e.d up'), true);
    assert.equal(findProfanity('This is a beautiful fellowship'), false);
});

test('model categories block sexual, harassment and hate categories only', () => {
    const result = { categories: { sexual: true, 'sexual/minors': true, harassment: true, violence: true } };
    assert.deepEqual(getBlockedCategories(result), ['sexual', 'sexual/minors', 'harassment']);
    assert.deepEqual(classifyCommunityText('Please stop', result), {
        blocked: true,
        categories: ['sexual', 'sexual/minors', 'harassment']
    });
});

test('a clean, ordinary message is allowed by policy', () => {
    assert.deepEqual(classifyCommunityText('May God bless our fellowship.', {
        categories: { sexual: false, harassment: false, 'harassment/threatening': false, hate: false }
    }), { blocked: false, categories: [] });
});

test('API only accepts configured scopes and exact text fields', () => {
    const valid = parseSubmittedFields('direct_message', { content: 'Hello' });
    assert.equal(valid.manifest.table, 'messages');
    assert.equal(parseSubmittedFields('direct_message', { content: 'Hello', sender_id: 'forged' }), null);
    assert.equal(parseSubmittedFields('unknown_scope', { content: 'Hello' }), null);
    assert.equal(parseSubmittedFields('direct_message', { content: 123 }), null);
});

test('authenticated prayer and testimony scopes are configured for profanity-only review', () => {
    assert.equal(parseSubmittedFields('prayer_request', { content: 'Please pray for me', title: null }).manifest.table, 'prayer_requests');
    assert.equal(parseSubmittedFields('prayer_response', { response_text: 'We are praying' }).manifest.table, 'prayer_responses');
    assert.equal(parseSubmittedFields('prayer_response', { response_text: 'We are praying', status: 'approved' }), null);
});

test('public publishing scopes are all mapped to the intended text fields', () => {
    assert.equal(parseSubmittedFields('sermon', { title: 'Sunday message', description: null }).manifest.table, 'sermons');
    assert.equal(parseSubmittedFields('programme', { title: 'Service', description: '', schedule_text: 'Every Sunday' }).manifest.table, 'programmes');
    assert.equal(parseSubmittedFields('gallery_caption', { caption: '' }).manifest.table, 'gallery_images');
    assert.equal(parseSubmittedFields('volunteer_roster', { title: 'Welcome team', description: 'Serve together' }).manifest.table, 'volunteer_roster');
    assert.equal(parseSubmittedFields('business_listing', { business_name: 'Community Bakery', description: 'Local bakery' }).manifest.table, 'business_directory');
    assert.equal(parseSubmittedFields('important_document', { title: 'Member handbook', description: 'Church guide' }).manifest.table, 'important_documents');
    assert.equal(parseSubmittedFields('business_proposal', { title: 'Local service', description: 'A community offer' }).manifest.table, 'business_proposals');
    assert.equal(parseSubmittedFields('church_application', { name: 'Grace Church', description: null }).manifest.table, 'churches');
});

test('main publishing forms invoke the shared pre-publication moderation check', () => {
    const checks = [
        ['chat.html', "BMCommunityModeration.review('direct_message'"],
        ['group-chat.html', "BMCommunityModeration.review('group_message'"],
        ['js/feed.js', "BMCommunityModeration.review('feed_post'"],
        ['js/feed.js', "BMCommunityModeration.review('feed_comment'"],
        ['js/fellowship-connect.js', "BMCommunityModeration.review('fellowship_story'"],
        ['profile.html', "BMCommunityModeration.review('profile_bio'"],
        ['events.html', "BMCommunityModeration.review('event'"],
        ['prayer-wall.html', "BMCommunityModeration.review('prayer_request'"],
        ['prayer-wall.html', "BMCommunityModeration.review('prayer_response'"],
        ['testimonies.html', "BMCommunityModeration.review('prayer_request'"],
        ['testimonies.html', "BMCommunityModeration.review('prayer_response'"],
        ['admin.html', "BMCommunityModeration.review('programme'"],
        ['admin.html', "BMCommunityModeration.review('sermon'"],
        ['admin.html', "BMCommunityModeration.review('gallery_caption'"],
        ['admin.html', "BMCommunityModeration.review('volunteer_roster'"],
        ['directory.html', "BMCommunityModeration.review('business_listing'"],
        ['admin.html', "BMCommunityModeration.review('important_document'"],
        ['register-church.html', "BMCommunityModeration.review('church_application'"]
    ];

    for (const [file, snippet] of checks) {
        assert.ok(readProjectFile(file).includes(snippet), `${file} must use ${snippet}`);
    }
});

test('Community Standards is linked from the public, login, signup and church registration pages', () => {
    for (const file of ['index.html', 'login.html', 'signup.html', 'register-church.html', 'terms-of-use.html', 'privacy-notice.html', 'super-admin.html']) {
        assert.ok(readProjectFile(file).includes('community-standards.html'), `${file} must link to the Community Standards policy`);
    }
});

test('database migration installs server-side write gates for the protected content tables', () => {
    const migration = readProjectFile('supabase/migrations/20261229072418_20261228210000_platform_community_standards_moderation.sql');
    for (const trigger of [
        'community_moderation_messages',
        'community_moderation_posts',
        'community_moderation_comments',
        'community_moderation_stories',
        'community_moderation_profile_bio',
        'community_moderation_events',
        'community_moderation_community_needs',
        'community_moderation_announcements',
        'community_moderation_business_proposals',
        'community_moderation_church_leaders',
        'community_moderation_groups',
        'community_moderation_prayer_requests',
        'community_moderation_prayer_responses',
        'community_moderation_sermons',
        'community_moderation_programmes',
        'community_moderation_gallery_captions',
        'community_moderation_volunteer_roster',
        'community_moderation_business_directory',
        'community_moderation_important_documents',
        'community_moderation_churches'
    ]) {
        assert.ok(migration.includes(trigger), `missing database write gate: ${trigger}`);
    }
});

test('moderation helper rejects too-long content', () => {
    assert.equal(parseSubmittedFields('feed_post', { content: 'x'.repeat(12001) }), null);
});
