const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const migration = fs.readFileSync(
    path.join(
        process.cwd(),
        'supabase/migrations/20261204135914_singles_consent_document_approval_and_activation_hardening.sql'
    ),
    'utf8'
);

const start = migration.indexOf('DO $seed$');
const end = migration.indexOf('$seed$;', start) + '$seed$;'.length;
assert.notEqual(start, -1, 'Owner-directed consent approval seed block must exist');
assert.ok(end > start, 'Owner-directed consent approval seed block must terminate');
const seed = migration.slice(start, end);

test('clean databases with no manually seeded Singles documents do not fabricate owner approvals', () => {
    assert.match(seed, /IF v_document_count = 0 THEN\s+RAISE NOTICE/i);
    assert.doesNotMatch(seed, /INSERT INTO public\.singles_consent_documents/i);
    assert.match(seed, /skipping owner-directed approval-event seed on this clean database/i);
});

test('a partial Singles consent document set remains a hard migration failure', () => {
    assert.match(seed, /ELSIF v_document_count <> 6 THEN\s+RAISE EXCEPTION/i);
    assert.match(seed, /either zero or exactly six current published Singles Corner 0\.3-draft documents/i);
});

test('the six existing published owner-approved documents retain the exact approval-event semantics', () => {
    assert.match(seed, /ELSE\s+INSERT INTO private\.singles_consent_document_approval_events/i);
    for (const consentType of [
        'singles_participation',
        'profile_discovery',
        'faith_data_processing',
        'profile_photos_processing',
        'terms_acceptance',
        'privacy_notice'
    ]) {
        assert.ok(seed.includes("'" + consentType + "'"), 'Missing consent type ' + consentType);
    }
    assert.match(seed, /'approved'/);
    assert.match(seed, /NULL,\s+'owner_directive_chat'/);
    assert.match(seed, /Explicit owner instruction in ChatGPT on 2026-12-04/);
    assert.match(seed, /d\.document_version = '0\.3-draft'/);
    assert.match(seed, /d\.is_published = true/);
    assert.match(seed, /d\.is_current = true/);
});
