const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('YouTube search Edge Function handles browser preflight and POST requests', () => {
    const source = read('supabase/functions/youtube-search/index.ts');
    assert.match(source, /Access-Control-Allow-Methods": "POST, OPTIONS"/);
    assert.match(source, /request\.method === "OPTIONS"/);
    assert.match(source, /request\.method !== "POST"/);
    assert.match(source, /Access-Control-Allow-Headers/);
});

test('YouTube search Edge Function proxies through the existing server-side Vercel API', () => {
    const source = read('supabase/functions/youtube-search/index.ts');
    assert.match(source, /api\/youtube-search/);
    assert.match(source, /url\.searchParams\.set\("q", query\)/);
    assert.match(source, /YOUTUBE_SEARCH_API/);
    assert.match(source, /https:\\/\\/believersmeet-app\\.vercel\\.app\\/api\\/youtube-search/);
    assert.doesNotMatch(source, /believersmeet-app-git-previ/);
    assert.doesNotMatch(source, /Deno\.env\.get\(["']YOUTUBE_API_KEY["']\)/);
});

test('YouTube search response preserves the video id expected by the sermon player', () => {
    const source = read('supabase/functions/youtube-search/index.ts');
    const page = read('sermons.html');
    assert.match(source, /id,/);
    assert.match(source, /videoId: id/);
    assert.match(source, /channelTitle:/);
    assert.match(source, /thumbnail:/);
    assert.match(page, /embed\/\$\{video\.id\}/);
});

test('YouTube search Edge Function is enabled and requires an authenticated caller', () => {
    const config = read('supabase/config.toml');
    assert.match(config, /\[functions\.youtube-search\][\s\S]*?enabled = true[\s\S]*?verify_jwt = true[\s\S]*?entrypoint = "\.\/functions\/youtube-search\/index\.ts"/);
});
