// Covers Vercel Preview-only bypass URLs used by Pesapal callback and IPN requests.
const test = require('node:test');
const assert = require('node:assert/strict');

test('Preview callback and IPN URLs receive the Vercel automation bypass and browser cookie flag', async () => {
    const { applyPesapalPreviewProtectionBypass, hasOnlyPesapalPreviewProtectionParams } =
        await import('../lib/pesapal-preview-url.js');
    const secret = 'A'.repeat(32);
    const source = new URL('https://believersmeet-preview.vercel.app/api/pesapal-ipn');
    const result = applyPesapalPreviewProtectionBypass(source, {
        VERCEL_ENV: 'preview',
        VERCEL_AUTOMATION_BYPASS_SECRET: secret
    });

    assert.equal(result.searchParams.get('x-vercel-protection-bypass'), secret);
    assert.equal(result.searchParams.get('x-vercel-set-bypass-cookie'), 'true');
    assert.equal(hasOnlyPesapalPreviewProtectionParams(result), true);
    assert.equal(source.search, '', 'the helper must not mutate the caller URL');
});

test('Legacy Preview bypass variable remains supported', async () => {
    const { applyPesapalPreviewProtectionBypass } = await import('../lib/pesapal-preview-url.js');
    const result = applyPesapalPreviewProtectionBypass('https://believersmeet-preview.vercel.app/giving.html', {
        VERCEL_ENV: 'preview',
        PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS: 'B'.repeat(32)
    });
    assert.equal(result.searchParams.get('x-vercel-protection-bypass'), 'B'.repeat(32));
});

test('Production URLs remain clean when no Preview bypass secret is configured', async () => {
    const { applyPesapalPreviewProtectionBypass } = await import('../lib/pesapal-preview-url.js');
    const result = applyPesapalPreviewProtectionBypass('https://believersmeet.app/api/pesapal-ipn', {
        VERCEL_ENV: 'production'
    });
    assert.equal(result.search, '');
});

test('Production rejects a configured Preview-only bypass secret instead of silently ignoring it', async () => {
    const { applyPesapalPreviewProtectionBypass } = await import('../lib/pesapal-preview-url.js');
    assert.throws(
        () => applyPesapalPreviewProtectionBypass('https://believersmeet.app/api/pesapal-ipn', {
            VERCEL_ENV: 'production',
            VERCEL_AUTOMATION_BYPASS_SECRET: 'C'.repeat(32)
        }),
        /may only be used on Vercel Preview deployments/
    );
});

test('Production rejects manually configured Preview protection query parameters', async () => {
    const { applyPesapalPreviewProtectionBypass } = await import('../lib/pesapal-preview-url.js');
    assert.throws(
        () => applyPesapalPreviewProtectionBypass(
            'https://believersmeet.app/giving.html?x-vercel-protection-bypass=' + 'F'.repeat(32),
            { VERCEL_ENV: 'production' }
        ),
        /not permitted outside Preview/
    );
});

test('Preview bypass rejects malformed secrets and non-Vercel hosts', async () => {
    const { applyPesapalPreviewProtectionBypass } = await import('../lib/pesapal-preview-url.js');
    assert.throws(
        () => applyPesapalPreviewProtectionBypass('https://believersmeet-preview.vercel.app/giving.html', {
            VERCEL_ENV: 'preview',
            VERCEL_AUTOMATION_BYPASS_SECRET: 'too-short'
        }),
        /secret is not valid/
    );
    assert.throws(
        () => applyPesapalPreviewProtectionBypass('https://believersmeet.app/giving.html', {
            VERCEL_ENV: 'preview',
            VERCEL_AUTOMATION_BYPASS_SECRET: 'D'.repeat(32)
        }),
        /Vercel deployment hostname/
    );
});

test('Only the exact Preview protection query parameters are accepted', async () => {
    const { hasOnlyPesapalPreviewProtectionParams } = await import('../lib/pesapal-preview-url.js');
    const valid = 'https://believersmeet-preview.vercel.app/giving.html?x-vercel-protection-bypass=' +
        'E'.repeat(32) + '&x-vercel-set-bypass-cookie=true';
    assert.equal(hasOnlyPesapalPreviewProtectionParams(valid), true);
    assert.equal(hasOnlyPesapalPreviewProtectionParams(valid + '&unexpected=1'), false);
    assert.equal(hasOnlyPesapalPreviewProtectionParams(
        'https://believersmeet-preview.vercel.app/giving.html?x-vercel-protection-bypass=short&x-vercel-set-bypass-cookie=true'
    ), false);
});
