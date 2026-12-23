'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('global BelieversMeet AI history is scoped to the verified user', () => {
    const source = read('js/believersmeet-ai-global.js');

    assert.match(source, /function historyStorageKey\(userId\)/);
    assert.match(source, /STORAGE_KEY \+ ':' \+ id/);
    assert.match(source, /if \(authError \|\| !user\?\.id\) return/);
    assert.match(source, /const historyKey = historyStorageKey\(user\.id\)/);
    assert.match(source, /readSavedHistory\(historyKey\)/);
    assert.match(source, /saveHistory\(history, historyKey\)/);
    assert.doesNotMatch(source, /getItem\(STORAGE_KEY\)/);
    assert.doesNotMatch(source, /setItem\(STORAGE_KEY,/);
});

test('legacy shared history is discarded and the current transcript is cleared on sign-out or account switch', () => {
    const source = read('js/believersmeet-ai-global.js');

    assert.match(source, /function clearLegacyHistory\(\)/);
    assert.match(source, /removeItem\(STORAGE_KEY\)/);
    assert.match(source, /client\.auth\.onAuthStateChange\(/);
    assert.match(source, /event === 'SIGNED_OUT'/);
    assert.match(source, /event === 'SIGNED_IN' && !assistantSessionActive/);
    assert.match(source, /nextUserId && nextUserId !== user\.id/);
    assert.match(source, /clearSavedHistory\(historyKey\)/);
    assert.match(source, /root\.remove\(\)/);
    assert.match(source, /authSubscription\?\.data\?\.subscription\?\.unsubscribe\(\)/);
    assert.match(source, /window\.setTimeout\(\(\) => \{ void mount\(\); \}, 0\)/);
    assert.match(source, /activeRequestController\?\.abort\(\)/);
    assert.match(source, /history\.length = 0/);
    assert.match(source, /thread\.replaceChildren\(\)/);
    assert.match(source, /document\.removeEventListener\('keydown', handleDocumentKeydown\)/);
    assert.match(source, /signal: requestController\.signal/);
    assert.match(source, /await ensureKnowledge\(\);\s*if \(!assistantSessionActive\) return/);
    assert.match(source, /if \(!assistantSessionActive \|\| error\?\.name === 'AbortError'\) return/);
});
