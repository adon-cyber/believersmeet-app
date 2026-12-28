import test from 'node:test';
import assert from 'node:assert/strict';
import { classifyCommunityText, findProfanity, getBlockedCategories } from '../lib/community-moderation-policy.js';
import { parseSubmittedFields } from '../api/moderate-community-content.js';

test('common explicit profanity is detected after punctuation normalization', () => {
    assert.equal(findProfanity('That is f.u.c.k.e.d up'), true);
    assert.equal(findProfanity('This is a beautiful fellowship'), false);
});

test('model categories block sexual, harassment and hate categories only', () => {
    const result = { categories: { sexual: false, harassment: true, violence: true } };
    assert.deepEqual(getBlockedCategories(result), ['harassment']);
    assert.deepEqual(classifyCommunityText('Please stop', result), {
        blocked: true,
        categories: ['harassment']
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

test('moderation helper rejects too-long content', () => {
    assert.equal(parseSubmittedFields('feed_post', { content: 'x'.repeat(12001) }), null);
});
