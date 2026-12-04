const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const appSource = fs.readFileSync(path.join(root, 'js/singles-corner.js'), 'utf8');
const htmlSource = fs.readFileSync(path.join(root, 'singles-corner.html'), 'utf8');
const validationSource = fs.readFileSync(path.join(root, 'js/singles-corner-validation.js'), 'utf8');
const browserContext = { window: {} };
vm.runInNewContext(validationSource, browserContext, { filename: 'singles-corner-validation.js' });
const validation = browserContext.window.SinglesCornerValidation;

const validProfile = {
    displayName: 'Alex Member',
    genderIdentity: 'woman',
    relationshipIntention: 'marriage',
    countryCode: 'UG',
    bio: 'A short introduction',
    occupation: 'Teacher',
    region: 'Central',
    district: 'Kampala',
    interests: ['reading', 'music']
};

test('date of birth validation rejects malformed, underage, and future dates', () => {
    const today = new Date(2026, 11, 4);
    assert.equal(validation.isAdultDob('2008-12-04', today), true);
    assert.equal(validation.isAdultDob('2008-12-05', today), false);
    assert.equal(validation.isAdultDob('2027-01-01', today), false);
    assert.equal(validation.isAdultDob('2008-02-30', today), false);
    assert.equal(validation.isAdultDob('', today), false);
});

test('profile validation rejects invalid fields and never truncates excess interests', () => {
    assert.equal(validation.validateProfile(validProfile), null);
    assert.match(validation.validateProfile({ ...validProfile, displayName: ' ' }), /Display name/);
    assert.match(validation.validateProfile({ ...validProfile, genderIdentity: 'admin' }), /gender identity/);
    assert.match(validation.validateProfile({ ...validProfile, countryCode: 'U' }), /Country code/);
    assert.match(validation.validateProfile({ ...validProfile, bio: 'x'.repeat(601) }), /Bio/);
    assert.match(validation.validateProfile({ ...validProfile, interests: Array(21).fill('interest') }), /20 interests/);
});

test('preferences validation rejects invalid ranges, locations, and unsupported choices', () => {
    const valid = {
        minimumAge: 21,
        maximumAge: 40,
        preferredCountry: 'UG',
        preferredRegion: 'Central',
        preferredDistrict: '',
        preferredGenders: ['woman'],
        preferredIntentions: ['marriage']
    };
    assert.equal(validation.validatePreferences(valid), null);
    assert.match(validation.validatePreferences({ ...valid, minimumAge: 17 }), /Minimum age/);
    assert.match(validation.validatePreferences({ ...valid, maximumAge: 20 }), /cannot exceed/);
    assert.match(validation.validatePreferences({ ...valid, preferredCountry: 'UGA' }), /Preferred country/);
    assert.match(validation.validatePreferences({ ...valid, preferredGenders: ['unknown'] }), /gender identities/);
    assert.match(validation.validatePreferences({ ...valid, preferredRegion: 'x'.repeat(101) }), /Preferred region/);
});

test('photo validation enforces exact MIME allowlist and 5 MiB limit', () => {
    assert.equal(validation.validatePhoto({ type: 'image/jpeg', size: 5 * 1024 * 1024 }), null);
    assert.match(validation.validatePhoto({ type: 'image/gif', size: 1024 }), /JPEG, PNG or WebP/);
    assert.match(validation.validatePhoto({ type: 'image/png', size: 5 * 1024 * 1024 + 1 }), /5 MB/);
    assert.match(validation.validatePhoto(null), /Select an image/);
});

test('exact version and hash approval does not follow from version labels', () => {
    const hash = 'a'.repeat(64);
    const document = { document_version: '0.3-draft', document_sha256: hash, is_approved: true };
    assert.equal(validation.isDraftVersion('0.3-draft'), true);
    assert.equal(validation.isDraftVersion('1.0'), false);
    assert.equal(validation.isApprovedExactDocument(document, '0.3-draft', hash), true);
    assert.equal(validation.isApprovedExactDocument({ ...document, is_approved: false }, '0.3-draft', hash), false);
    assert.equal(validation.isApprovedExactDocument(document, '0.3-draft', 'b'.repeat(64)), false);
    assert.equal(validation.isApprovedExactDocument({ ...document, is_approved: false }, '0.3-draft', hash), false); // revoked or never approved
    assert.equal(validation.isApprovedExactDocument({ ...document, document_version: '1.0' }, '0.3-draft', hash), false);
    assert.equal(validation.isApprovedExactDocument({ ...document, document_sha256: 'bad' }, '0.3-draft', hash), false);
    assert.match(validation.consentApprovalMessage(document), /not independent legal review or legal-compliance certification/);
    assert.match(validation.consentApprovalMessage({ ...document, is_approved: false }), /Not approved for use/);
    assert.equal(validation.formatError({ message: 'Staging rejected the request.' }), 'Staging rejected the request.');
    assert.equal(validation.formatError('Upload failed.'), 'Upload failed.');
    assert.equal(validation.formatError({}), 'An unexpected error occurred.');
    assert.match(htmlSource, /not independent legal review or legal-compliance certification/);
    assert.match(appSource, /is_approved === true/);
    assert.match(appSource, /function formatConsentVersion\(version\)\s*\{\s*return String\(version \|\| ''\);/);
});

test('core consent rules require each approved exact grant and reject withdrawals', () => {
    const hash = 'c'.repeat(64);
    const required = ['singles_participation', 'faith_data_processing', 'terms_acceptance', 'privacy_notice'];
    const docs = Object.fromEntries(required.map((type) => [type, {
        document_version: '0.3-draft', document_sha256: hash, is_approved: true
    }]));
    const grants = Object.fromEntries(required.map((type) => [type, {
        consent_action: 'granted', document_version: '0.3-draft', document_sha256: hash
    }]));

    assert.equal(validation.hasRequiredCoreConsents(grants, docs, required), true);
    assert.equal(validation.hasRequiredCoreConsents({ ...grants, privacy_notice: undefined }, docs, required), false);
    assert.equal(validation.hasRequiredCoreConsents({ ...grants, singles_participation: {
        ...grants.singles_participation, consent_action: 'withdrawn'
    } }, docs, required), false);
    assert.equal(validation.hasRequiredCoreConsents(grants, {
        ...docs, terms_acceptance: { ...docs.terms_acceptance, is_approved: false }
    }, required), false);

    const optional = ['profile_discovery', 'profile_photos_processing'];
    assert.equal(validation.hasRequiredCoreConsents(grants, docs, required), true);
    assert.equal(optional.some((type) => required.includes(type)), false);
});

test('authenticated members can read current consent bodies before the age gate', () => {
    const consentRenderer = appSource.slice(appSource.indexOf('function renderConsents'), appSource.indexOf('function fillProfileForm'));
    assert.doesNotMatch(consentRenderer, /if \(!state\.ageGate\)/);
    assert.match(appSource, /rpc\('get_singles_consent_documents'\)/);
    assert.doesNotMatch(appSource, /from\(['"]singles_consent_documents['"]\)/);
    assert.match(consentRenderer, /document_title/);
    assert.match(consentRenderer, /document_version/);
    assert.match(consentRenderer, /document_body/);
    assert.match(consentRenderer, /Acceptance unavailable/);
    assert.match(consentRenderer, /document_sha256/);
    const init = appSource.slice(appSource.indexOf('async function init'));
    assert.ok(init.indexOf('sb.auth.getUser()') < init.indexOf('await refreshAll()'));
});

test('four activation consents are separate from optional discovery and photo consents', () => {
    const activation = appSource.match(/const ACTIVATION_CONSENTS = \[([\s\S]*?)\];/);
    assert.ok(activation);
    assert.match(activation[1], /singles_participation/);
    assert.match(activation[1], /faith_data_processing/);
    assert.match(activation[1], /terms_acceptance/);
    assert.match(activation[1], /privacy_notice/);
    assert.doesNotMatch(activation[1], /profile_discovery|profile_photos_processing/);
    assert.match(appSource, /Optional for participation; required before photo upload/);
    assert.match(appSource, /Separate optional consent\. A current non-draft approved version is required before enabling discovery/);
    assert.match(appSource, /async function submitAgeGate/);
    assert.match(appSource, /if \(!state\.ageGate \|\| !hasActivationConsents\(\)/);
});

test('browser never reads the private approval ledger and safety actions ignore consent state', () => {
    assert.doesNotMatch(appSource, /singles_consent_document_approval_events|singles_consent_document_is_approved/);
    const safety = appSource.slice(appSource.indexOf('function renderSafetyControls'), appSource.indexOf('function renderAll'));
    assert.doesNotMatch(safety, /consentApprovalBlocksOnboarding|.disableds*=s*blocked/);
    const blockAndReport = appSource.slice(appSource.indexOf('async function submitBlock'), appSource.indexOf('async function unblockUser'))
        + appSource.slice(appSource.indexOf('async function submitReport'));
    assert.doesNotMatch(blockAndReport, /consentApprovalBlocksOnboarding/);
});

test('member data access remains self-scoped and does not use Super Admin as member authorization', () => {
    for (const relation of ['singles_age_gate', 'singles_consents', 'singles_profiles', 'singles_preferences', 'singles_profile_photos', 'singles_blocks']) {
        assert.ok(appSource.includes(`.from('${relation}')`), `missing query for ${relation}`);
    }
    assert.ok((appSource.match(/\.eq\('user_id', userId\)/g) || []).length >= 5);
    assert.match(appSource, /auth\.getUser\(\)/);
    assert.doesNotMatch(appSource, /rpc\(['"]is_super_admin['"]\)/);
    assert.doesNotMatch(appSource, /getPublicUrl|publicUrl/);
    assert.match(appSource, /async function submitReport\(event\)/);
    assert.match(appSource, /async function submitBlock\(event\)/);
});

test('profile, consent, lifecycle, and photo workflows use verified RPCs and safe upload ordering', () => {
    for (const rpc of ['record_singles_age_gate', 'record_singles_consent', 'set_singles_christian_declaration', 'activate_singles_profile', 'pause_singles_profile']) {
        assert.ok(appSource.includes(`rpc('${rpc}'`), `missing RPC ${rpc}`);
    }
    assert.match(appSource, /if \(error\) throw error;/);
    assert.match(appSource, /catch \(error\) \{\s*setBanner\(formatError\(error\), 'error'\)/);
    const profileSection = appSource.slice(appSource.indexOf('async function saveProfile'), appSource.indexOf('async function savePreferences'));
    const profilePayload = profileSection.match(/const payload = \{([\s\S]*?)\n\s*\};/);
    assert.ok(profilePayload, 'expected explicit member profile payload');
    assert.doesNotMatch(profilePayload[1], /profile_status|moderation_status|reviewed_by|reviewed_at/);
    assert.match(appSource, /rpc\('get_singles_consent_documents'\)/);
    const metadataInsert = appSource.indexOf('photo_id: photoId');
    const storageUpload = appSource.indexOf('.upload(objectPath, file');
    assert.ok(metadataInsert >= 0 && storageUpload > metadataInsert, 'metadata must be inserted before Storage upload');
    assert.match(appSource, /\.from\('singles_profile_photos'\)[\s\S]{0,180}\.delete\(\)/);
    assert.match(appSource, /createSignedUrl\(photo\.object_path, 600\)/);
    assert.match(appSource, /validateProfile\(/);
    assert.match(appSource, /validatePreferences\(/);
    assert.match(appSource, /validatePhoto\(/);
});


test('discovery disclosure appears before consent and explains exact visible fields and audience', () => {
    const disclosureIndex = htmlSource.indexOf('Before you agree to profile discovery');
    const consentIndex = htmlSource.indexOf('id="singles-consent-list"');
    assert.ok(disclosureIndex >= 0 && disclosureIndex < consentIndex);
    for (const phrase of ['Display name', 'age calculated from your date of birth', 'Country and region (not district)', 'Profile photos are not displayed', 'signed-in adult Singles Corner members']) {
        assert.ok(htmlSource.toLowerCase().includes(phrase.toLowerCase()), 'missing disclosure: ' + phrase);
    }
    assert.match(htmlSource, /name="singles-discovery-field"/);
    assert.match(htmlSource, /id="singles-discovery-enabled"/);
    assert.match(htmlSource, /js\/singles-corner-discovery.js/);
});

test('discovery and matching use authenticated server RPCs, not direct private interaction tables', () => {
    const source = fs.readFileSync(path.join(root, 'js/singles-corner-discovery.js'), 'utf8');
    for (const rpc of ['get_singles_my_discovery_settings','set_singles_discovery_settings','get_singles_discovery_profiles','record_singles_interest','list_my_singles_matches','end_singles_match','block_singles_member','report_singles_member']) {
        assert.ok(source.includes("rpc('" + rpc + "'"), 'missing RPC ' + rpc);
    }
    assert.doesNotMatch(source, /\.from\(['"]singles_interactions['"]\)/);
    assert.doesNotMatch(source, /\.from\(['"]singles_matches['"]\)/);
    assert.match(source, /function eligible\(\)/);
    assert.match(source, /profile_status==='active'/);
    assert.match(source, /hasLiveDiscovery/);
    assert.match(source, /data-discovery-action/);
});

test('discovery module reads only signed-in member setup and does not request DOB, contacts or photos', () => {
    const source = fs.readFileSync(path.join(root, 'js/singles-corner-discovery.js'), 'utf8');
    assert.match(source, /\.eq\('user_id',state\.user\.id\)/);
    assert.doesNotMatch(source, /object_path|createSignedUrl|date_of_birth|email|phone/);
    assert.match(htmlSource, /full date of birth, email, phone number/);
    assert.match(htmlSource, /Christian faith declaration are not shown/);
    assert.match(htmlSource, /Profile photos are not displayed/);
});

test('draft discovery consent cannot enable member visibility', () => {
    const source = fs.readFileSync(path.join(root, 'js/singles-corner-discovery.js'), 'utf8');
    assert.match(source, /hasLiveDiscovery/);
    assert.ok(source.includes("!/-draft$/i"), "discovery eligibility must reject draft versions");
});

