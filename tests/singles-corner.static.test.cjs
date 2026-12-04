const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const appSource = fs.readFileSync(path.join(root, 'js/singles-corner.js'), 'utf8');
const htmlSource = fs.readFileSync(path.join(root, 'singles-corner.html'), 'utf8');
const validationSource = fs.readFileSync(path.join(root, 'js/singles-corner-validation.js'), 'utf8');
const discoverySource = fs.readFileSync(path.join(root, 'js/singles-corner-discovery.js'), 'utf8');
const hardeningMigration = fs.readFileSync(path.join(root, 'supabase/migrations/20261204232000_singles_block_report_profile_hardening.sql'), 'utf8');
const discoverySql = fs.readFileSync(path.join(root, 'supabase/migrations/20261204195346_singles_discovery_matching_foundation.sql'), 'utf8');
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
    assert.equal(validation.formatError({ message: 'Staging rejected the request.' }, 'Please try again.'), 'Please try again.');
    assert.equal(validation.formatError('Upload failed.', 'Upload could not be completed.'), 'Upload could not be completed.');
    assert.equal(validation.formatError({ code: '42501', message: 'sensitive database detail' }), 'This action is unavailable with your current account or Singles Corner status.');
    assert.equal(validation.formatError({ code: 'P4290', message: 'sensitive database detail' }), 'You have reached the safety report limit for the last 24 hours. Try again later.');
    assert.equal(validation.formatError({}), 'We could not complete that request. Please try again. If the problem continues, contact support.');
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
    for (const rpc of ['record_singles_age_gate', 'record_singles_consent', 'save_singles_profile', 'activate_singles_profile', 'pause_singles_profile']) {
        assert.ok(appSource.includes(`rpc('${rpc}'`), `missing RPC ${rpc}`);
    }
    assert.match(appSource, /if \(error\) throw error;/);
    assert.match(appSource, /catch \(error\) \{\s*setBanner\(formatError\(error\), 'error'\)/);
    const profileSection = appSource.slice(appSource.indexOf('async function saveProfile'), appSource.indexOf('async function savePreferences'));
    assert.match(profileSection, /rpc\('save_singles_profile'/);
    assert.doesNotMatch(profileSection, /profile_status|moderation_status|reviewed_by|reviewed_at/);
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

test('manual and discovery blocking call the same owner-checked RPC and serialize pair changes', () => {
    const manual = appSource.slice(appSource.indexOf('async function submitBlock'), appSource.indexOf('async function unblockUser'));
    const discovery = discoverySource.slice(discoverySource.indexOf('async function cardAction'), discoverySource.indexOf('async function endMatch'));
    assert.match(manual, /rpc\('block_singles_member',\s*\{\s*p_target_id:\s*blockedUserId,\s*p_target_is_discovery_id:\s*false/s);
    assert.match(discovery, /rpc\('block_singles_member',\s*\{p_target_id:id,p_target_is_discovery_id:true\}/);
    assert.doesNotMatch(manual, /from\('singles_blocks'\)[\s\S]*?\.insert\(/);
    assert.match(hardeningMigration, /REVOKE INSERT ON TABLE public\.singles_blocks/);
    assert.match(hardeningMigration, /REVOKE INSERT \(blocker_user_id, blocked_user_id\)[\s\S]*?DROP POLICY IF EXISTS singles_blocks_insert_own/);
    assert.match(hardeningMigration, /auth\.uid\(\)/);
    const likeRpc = discoverySql.slice(
        discoverySql.indexOf('CREATE OR REPLACE FUNCTION public.record_singles_interest'),
        discoverySql.indexOf('CREATE OR REPLACE FUNCTION public.list_my_singles_matches')
    );
    const sharedPairLock = /pg_catalog\.pg_advisory_xact_lock\(\s*pg_catalog\.hashtextextended\(\s*LEAST\(v_user_id::text,\s*v_target_id::text\)\s*\|\|\s*':'\s*\|\|\s*GREATEST\(v_user_id::text,\s*v_target_id::text\),\s*0\s*\)\s*\)/;
    assert.match(likeRpc, sharedPairLock);
    assert.match(hardeningMigration, sharedPairLock);
    assert.ok(likeRpc.indexOf('pg_advisory_xact_lock') < likeRpc.indexOf('private.singles_pair_is_discoverable'),
        'like eligibility must be rechecked after the shared pair lock');
    assert.ok(hardeningMigration.indexOf('pg_advisory_xact_lock') < hardeningMigration.indexOf('INSERT INTO public.singles_blocks'),
        'block insertion must occur after the shared pair lock');
    assert.match(hardeningMigration, /end_reason = 'blocked'/);
    assert.match(hardeningMigration, /GRANT EXECUTE ON FUNCTION public\.block_singles_member\(uuid, boolean\)\s+TO authenticated/);
});

test('report throttling covers the RPC and direct inserts without requiring discovery consent', () => {
    assert.match(hardeningMigration, /CREATE TRIGGER singles_reports_rate_limit\s+BEFORE INSERT ON public\.singles_reports/);
    assert.match(hardeningMigration, /hashtextextended\('singles-report:' \|\| v_actor_id::text, 1\)/);
    assert.match(hardeningMigration, /v_recent_reports >= 10/);
    assert.match(hardeningMigration, /USING ERRCODE = 'P4290'/);
    assert.match(hardeningMigration, /RAISE LOG 'Singles report rate limit reached \(SQLSTATE=P4290\)'/);
    const reportRpc = hardeningMigration.slice(hardeningMigration.indexOf('CREATE OR REPLACE FUNCTION public.report_singles_member'), hardeningMigration.indexOf('-- -----------------------------------------------------------------------------\n-- Atomically save profile fields'));
    assert.match(reportRpc, /auth\.uid\(\)/);
    assert.match(reportRpc, /INSERT INTO public\.singles_reports/);
    assert.doesNotMatch(reportRpc, /singles_is_discovery_eligible|singles_has_live_discovery_consent|singles_has_current_consents/);
    assert.match(hardeningMigration, /FROM public\.singles_reports AS report_row[\s\S]*?report_row\.reporter_user_id = v_actor_id[\s\S]*?report_row\.created_at >= NEW\.created_at - INTERVAL '24 hours'/);
    assert.match(appSource, /\.from\('singles_reports'\)[\s\S]{0,220}\.insert\(/);
});

test('profile fields and voluntary faith declaration use one transactional RPC', () => {
    const profileSection = appSource.slice(appSource.indexOf('async function saveProfile'), appSource.indexOf('async function savePreferences'));
    assert.match(profileSection, /rpc\('save_singles_profile'/);
    assert.match(profileSection, /p_christian_declaration:\s*christianDeclaration/);
    assert.doesNotMatch(profileSection, /\.from\('singles_profiles'\)/);
    assert.doesNotMatch(profileSection, /rpc\('set_singles_christian_declaration'/);
    assert.match(hardeningMigration, /CREATE FUNCTION public\.save_singles_profile\(/);
    assert.match(hardeningMigration, /PERFORM public\.set_singles_christian_declaration\(p_christian_declaration\)/);
    assert.match(hardeningMigration, /GRANT EXECUTE ON FUNCTION public\.save_singles_profile[\s\S]*?TO authenticated/);
    assert.match(hardeningMigration, /ON CONFLICT \(user_id\) DO UPDATE/);
});

test('Singles Corner errors are sanitized and SQL diagnostics omit member data and database messages', () => {
    for (const source of [appSource, discoverySource]) {
        assert.doesNotMatch(source, /(?:error|err|e)\.message/);
        assert.doesNotMatch(source, /error_description/);
    }
    assert.match(validationSource, /function formatError\(error, fallback\)/);
    assert.match(hardeningMigration, /RAISE LOG 'Singles block operation failed \(SQLSTATE=%\)', SQLSTATE/);
    assert.match(hardeningMigration, /RAISE LOG 'Singles report RPC failed \(SQLSTATE=%\)', SQLSTATE/);
    assert.match(hardeningMigration, /RAISE LOG 'Singles profile save failed \(SQLSTATE=%\)', SQLSTATE/);
    assert.doesNotMatch(hardeningMigration, /RAISE LOG[^;]*(?:SQLERRM|NEW\.reporter_user_id|v_user_id)/);
});

