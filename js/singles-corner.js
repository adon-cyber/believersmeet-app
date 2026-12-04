/**
 * BelieversMeet Singles Corner - member workflows backed by the foundation.
 * Ownership is scoped by Supabase RLS. Consent approval comes from the
 * authenticated read RPC for the exact version and content hash. The UI
 * describes it as an operational state, not independent legal review.
 * This module never queries other members' private Singles profiles.
 */
(function () {
    'use strict';

    const PROFILE_COLLECTION_CONSENTS = [
        'singles_participation',
        'terms_acceptance',
        'privacy_notice'
    ];

    const ACTIVATION_CONSENTS = [
        'singles_participation',
        'faith_data_processing',
        'terms_acceptance',
        'privacy_notice'
    ];

    const PHOTO_CONSENT = 'profile_photos_processing';

    const ALL_CONSENT_TYPES = [
        'singles_participation',
        'profile_discovery',
        'faith_data_processing',
        'profile_photos_processing',
        'terms_acceptance',
        'privacy_notice'
    ];

    const CONSENT_LABELS = {
        singles_participation: 'Singles participation',
        profile_discovery: 'Profile discovery',
        faith_data_processing: 'Faith data processing',
        profile_photos_processing: 'Profile photo processing',
        terms_acceptance: 'Terms acceptance',
        privacy_notice: 'Privacy notice'
    };

    const GENDER_OPTIONS = [
        { value: 'man', label: 'Man' },
        { value: 'woman', label: 'Woman' },
        { value: 'non_binary', label: 'Non-binary' },
        { value: 'self_described', label: 'Self-described' },
        { value: 'prefer_not_to_say', label: 'Prefer not to say' }
    ];

    const INTENTION_OPTIONS = [
        { value: 'marriage', label: 'Marriage' },
        { value: 'serious_relationship', label: 'Serious relationship' },
        { value: 'friendship_first', label: 'Friendship first' }
    ];

    const REPORT_REASONS = [
        { value: 'fake_profile', label: 'Fake profile' },
        { value: 'underage_concern', label: 'Underage concern' },
        { value: 'harassment', label: 'Harassment' },
        { value: 'scam_or_financial_request', label: 'Scam or financial request' },
        { value: 'inappropriate_content', label: 'Inappropriate content' },
        { value: 'other', label: 'Other' }
    ];

    const REPORT_STATUS_LABELS = {
        open: 'Submitted',
        reviewing: 'Under review',
        resolved: 'Resolved',
        dismissed: 'Dismissed'
    };

    const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    const PHOTO_BUCKET = 'singles-photos';
    const MAX_PHOTOS = 6;
    const ALLOWED_PHOTO_TYPES = {
        'image/jpeg': 'jpg',
        'image/png': 'png',
        'image/webp': 'webp'
    };

    const state = {
        user: null,
        ageGate: null,
        currentDocuments: {},
        latestConsents: {},
        consentHistory: [],
        profile: null,
        preferences: null,
        photos: [],
        blocks: [],
        reports: [],
        busy: false
    };

    function escapeHtml(value) {
        return String(value ?? '').replace(/[&<>"']/g, (char) => ({
            '&': '&amp;',
            '<': '&lt;',
            '>': '&gt;',
            '"': '&quot;',
            "'": '&#39;'
        })[char]);
    }

    function client() {
        return window.sbClient || window.supabaseClient || null;
    }

    async function waitForClient(maxAttempts) {
        const attempts = maxAttempts || 25;
        for (let i = 0; i < attempts; i += 1) {
            if (client()) return client();
            await new Promise((resolve) => setTimeout(resolve, 150));
        }
        return null;
    }

    function formatError(error) {
        return window.SinglesCornerValidation.formatError(error);
    }

    function setBanner(message, type) {
        const el = document.getElementById('singles-status-banner');
        if (!el) return;
        const tone = type === 'error'
            ? 'border-red-200 bg-red-50 text-red-800'
            : type === 'success'
                ? 'border-emerald-200 bg-emerald-50 text-emerald-800'
                : type === 'warn'
                    ? 'border-amber-200 bg-amber-50 text-amber-900'
                    : 'border-blue-200 bg-blue-50 text-blue-900';
        el.className = `rounded-xl border px-4 py-3 text-sm ${tone}`;
        el.textContent = message;
        el.hidden = !message;
    }

    function setBusy(isBusy, buttonId, busyLabel) {
        state.busy = Boolean(isBusy);
        if (!buttonId) return;
        const button = document.getElementById(buttonId);
        if (!button) return;
        if (!button.dataset.idleLabel) {
            button.dataset.idleLabel = button.textContent;
        }
        button.disabled = state.busy;
        button.textContent = state.busy
            ? (busyLabel || 'Working...')
            : button.dataset.idleLabel;
    }

    function latestConsentFor(type) {
        return state.latestConsents[type] || null;
    }

    function currentDocumentFor(type) {
        return state.currentDocuments[type] || null;
    }

    function hasGrantedCurrent(type) {
        const latest = latestConsentFor(type);
        const current = currentDocumentFor(type);
        return window.SinglesCornerValidation.hasCurrentApprovedConsent(latest, current);
    }

    function hasProfileCollectionConsents() {
        return PROFILE_COLLECTION_CONSENTS.every((type) => hasGrantedCurrent(type));
    }

    function hasActivationConsents() {
        return ACTIVATION_CONSENTS.every((type) => hasGrantedCurrent(type));
    }

    function hasPhotoConsent() {
        return hasGrantedCurrent(PHOTO_CONSENT);
    }

    function isApprovedConsentDocument(doc) {
        return Boolean(doc && doc.is_approved === true
            && /^[0-9a-f]{64}$/.test(String(doc.document_sha256 || '')));
    }

    function formatConsentVersion(version) {
        return String(version || '');
    }

    function hasApprovedCurrentDocuments(types) {
        return types.every((type) => {
            const doc = currentDocumentFor(type);
            return isApprovedConsentDocument(doc);
        });
    }

    function consentApprovalBlocksOnboarding() {
        return !hasApprovedCurrentDocuments(ACTIVATION_CONSENTS);
    }

    function consentApprovalBlockMessage() {
        return 'Consent and onboarding are unavailable until the exact published document versions and hashes have an approval decision. This operational status is not independent legal review or legal-compliance certification.';
    }

    function profileStatusLabel(status) {
        return ({
            draft: 'Private profile (not active)',
            active: 'Active private profile',
            paused: 'Paused private profile',
            under_review: 'Under review',
            suspended: 'Suspended'
        })[status] || (status === 'none' ? 'Not created' : 'Status unavailable');
    }

    function photoStatusLabel(status) {
        return ({
            pending: 'Awaiting moderation',
            approved: 'Approved',
            rejected: 'Not approved'
        })[status] || status;
    }

    function canEditProfileData() {
        return Boolean(state.ageGate) && hasProfileCollectionConsents();
    }

    function canUploadPhotos() {
        return Boolean(state.profile)
            && ['draft', 'active'].includes(state.profile.profile_status)
            && state.profile.christian_declaration === true
            && hasActivationConsents()
            && hasPhotoConsent();
    }

    function parseInterests(raw) {
        return String(raw || '')
            .split(',')
            .map((item) => item.trim())
            .filter(Boolean);
    }

    function selectedCheckboxValues(name) {
        return Array.from(document.querySelectorAll(`input[name="${name}"]:checked`))
            .map((input) => input.value);
    }

    function setCheckboxValues(name, values) {
        const selected = new Set(values || []);
        document.querySelectorAll(`input[name="${name}"]`).forEach((input) => {
            input.checked = selected.has(input.value);
        });
    }

    async function refreshAll() {
        const sb = client();
        if (!sb || !state.user) return;

        const userId = state.user.id;

        const [
            ageRes,
            docsRes,
            consentsRes,
            profileRes,
            prefsRes,
            photosRes,
            blocksRes,
            reportsRes
        ] = await Promise.all([
            sb.from('singles_age_gate').select('user_id, date_of_birth, attested_at, updated_at').eq('user_id', userId).maybeSingle(),
            sb.rpc('get_singles_consent_documents'),
            sb.from('singles_consents')
                .select('id, consent_type, consent_action, document_version, document_sha256, recorded_at')
                .eq('user_id', userId)
                .order('recorded_at', { ascending: false }),
            sb.from('singles_profiles').select('*').eq('user_id', userId).maybeSingle(),
            sb.from('singles_preferences').select('*').eq('user_id', userId).maybeSingle(),
            sb.from('singles_profile_photos')
                .select('photo_id, user_id, object_path, display_order, moderation_status, moderation_note, created_at')
                .eq('user_id', userId)
                .order('display_order', { ascending: true }),
            sb.from('singles_blocks')
                .select('id, blocker_user_id, blocked_user_id, created_at')
                .eq('blocker_user_id', userId)
                .order('created_at', { ascending: false }),
            sb.rpc('list_my_singles_reports')
        ]);

        if (ageRes.error) throw ageRes.error;
        if (docsRes.error) throw docsRes.error;
        if (consentsRes.error) throw consentsRes.error;
        if (profileRes.error) throw profileRes.error;
        if (prefsRes.error) throw prefsRes.error;
        if (photosRes.error) throw photosRes.error;
        if (blocksRes.error) throw blocksRes.error;
        if (reportsRes.error) throw reportsRes.error;

        state.ageGate = ageRes.data || null;
        state.currentDocuments = {};
        (docsRes.data || []).filter((doc) => doc.is_current === true).forEach((doc) => {
            state.currentDocuments[doc.consent_type] = doc;
        });

        state.consentHistory = consentsRes.data || [];
        state.latestConsents = {};
        state.consentHistory.forEach((row) => {
            if (!state.latestConsents[row.consent_type]) {
                state.latestConsents[row.consent_type] = row;
            }
        });

        state.profile = profileRes.data || null;
        state.preferences = prefsRes.data || null;
        state.photos = photosRes.data || [];
        state.blocks = blocksRes.data || [];
        state.reports = reportsRes.data || [];

        await attachPhotoUrls();
        renderAll();
    }

    async function attachPhotoUrls() {
        const sb = client();
        if (!sb || !state.photos.length) return;

        await Promise.all(state.photos.map(async (photo) => {
            const { data, error } = await sb.storage
                .from(PHOTO_BUCKET)
                .createSignedUrl(photo.object_path, 600);
            photo.signedUrl = (!error && data?.signedUrl) ? data.signedUrl : null;
        }));
    }

    function renderOverview() {
        const el = document.getElementById('singles-overview');
        if (!el) return;

        const ageOk = Boolean(state.ageGate);
        const collectionOk = hasProfileCollectionConsents();
        const activationOk = hasActivationConsents();
        const photoOk = hasPhotoConsent();
        const status = state.profile ? profileStatusLabel(state.profile.profile_status) : 'Not created';

        el.innerHTML = `
            <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-3">
                <div class="rounded-xl border border-slate-200 bg-white p-4">
                    <p class="text-xs font-semibold uppercase tracking-wide text-slate-500">Adult age attestation</p>
                    <p class="mt-2 text-sm font-semibold ${ageOk ? 'text-emerald-700' : 'text-amber-700'}">${ageOk ? 'Self-attested' : 'Required'}</p>
                </div>
                <div class="rounded-xl border border-slate-200 bg-white p-4">
                    <p class="text-xs font-semibold uppercase tracking-wide text-slate-500">Profile setup consents</p>
                    <p class="mt-2 text-sm font-semibold ${collectionOk ? 'text-emerald-700' : 'text-amber-700'}">${collectionOk ? 'Current' : 'Incomplete'}</p>
                </div>
                <div class="rounded-xl border border-slate-200 bg-white p-4">
                    <p class="text-xs font-semibold uppercase tracking-wide text-slate-500">Core activation consents (4)</p>
                    <p class="mt-2 text-sm font-semibold ${activationOk ? 'text-emerald-700' : 'text-amber-700'}">${activationOk ? 'Current' : 'Incomplete'}</p>
                </div>
                <div class="rounded-xl border border-slate-200 bg-white p-4">
                    <p class="text-xs font-semibold uppercase tracking-wide text-slate-500">Profile status</p>
                    <p class="mt-2 text-sm font-semibold text-slate-800">${escapeHtml(status)}</p>
                    <p class="mt-1 text-xs text-slate-500">${state.profile ? 'Visibility is controlled separately in discovery settings' : 'No profile created yet'}</p>
                    <p class="mt-1 text-xs text-slate-500">Photo consent: ${photoOk ? 'current' : 'not current'}</p>
                </div>
            </div>
            <p class="mt-4 text-sm text-slate-600">
                Your active private profile remains hidden until you grant a current non-draft discovery consent, choose the fields you want to show, and separately enable discovery.
            </p>
        `;
    }

    function renderAgeGate() {
        const panel = document.getElementById('singles-age-panel');
        const summary = document.getElementById('singles-age-summary');
        const form = document.getElementById('singles-age-form');
        if (!panel || !summary || !form) return;

        form.querySelectorAll('input, button').forEach((control) => {
            control.disabled = Boolean(state.profile);
        });

        if (state.ageGate) {
            summary.innerHTML = `
                <p class="text-sm text-slate-700">
                    Adult age attestation is on file
                    (date of birth <strong>${escapeHtml(state.ageGate.date_of_birth)}</strong>,
                    attested ${escapeHtml(new Date(state.ageGate.attested_at).toLocaleString())}).
                </p>
                <p class="mt-2 text-xs text-slate-500">
                    Date of birth cannot be changed after a Singles profile exists. Contact support for a verified correction.
                </p>
            `;
            form.hidden = Boolean(state.profile);
        } else {
            summary.innerHTML = `
                <p class="text-sm text-amber-800">
                    Confirm you are 18 or older before any Singles consent or profile activity.
                </p>
                <p class="mt-2 text-xs text-slate-600">This is a self-attestation and does not independently verify identity. The server requires it before recording consent or activating a profile.</p>
            `;
            form.hidden = false;
        }
    }

    function renderConsents() {
        const list = document.getElementById('singles-consent-list');
        if (!list) return;

        list.innerHTML = ALL_CONSENT_TYPES.map((type) => {
            const doc = currentDocumentFor(type);
            const latest = latestConsentFor(type);
            const granted = hasGrantedCurrent(type);
            const isDraft = window.SinglesCornerValidation.isDraftVersion(doc?.document_version);
            const isApproved = isApprovedConsentDocument(doc);
            const requiredForProfile = PROFILE_COLLECTION_CONSENTS.includes(type);
            const requiredForActivation = ACTIVATION_CONSENTS.includes(type);
            const optionalNote = type === PHOTO_CONSENT
                ? 'Optional for participation; required before photo upload.'
                : type === 'profile_discovery'
                    ? 'Separate optional consent. A current non-draft approved version is required before enabling discovery; it is not required to activate a private profile.'
                    : requiredForProfile
                        ? 'Required before creating or editing a private profile.'
                        : requiredForActivation
                            ? 'Required before activation.'
                            : '';

            if (!doc) {
                return `
                    <article class="rounded-xl border border-slate-200 bg-white p-5">
                        <div class="flex flex-wrap items-start justify-between gap-3">
                            <div>
                                <h3 class="text-base font-semibold text-slate-900">${escapeHtml(CONSENT_LABELS[type])}</h3>
                                <p class="mt-1 text-sm text-slate-600">${escapeHtml(optionalNote)}</p>
                            </div>
                            <span class="inline-flex rounded-full bg-slate-100 px-3 py-1 text-xs font-semibold text-slate-600">Not published</span>
                        </div>
                        <p class="mt-4 rounded-lg border border-dashed border-slate-300 bg-slate-50 px-4 py-3 text-sm text-slate-600">
                            No published current document is available for this consent type yet. Legal content is loaded only from the database.
                        </p>
                    </article>
                `;
            }

            const statusLabel = granted
                ? 'Granted for approved current version'
                : latest
                    ? `${latest.consent_action} recorded (Version ${formatConsentVersion(latest.document_version)})`
                    : 'Not recorded';
            const displayVersion = formatConsentVersion(doc.document_version);
            const discoveryDraft = type === 'profile_discovery' && isDraft;
            const grantDisabled = granted || !isApproved || !state.ageGate || discoveryDraft;
            const approvalMessage = window.SinglesCornerValidation.consentApprovalMessage(doc);
            const documentStatus = isApproved
                ? 'Approved for operational use (not legal certification)'
                : 'Not approved for use';

            return `
                <article class="rounded-xl border border-slate-200 bg-white p-5" data-consent-type="${escapeHtml(type)}">
                    <div class="flex flex-wrap items-start justify-between gap-3">
                        <div>
                            <h3 class="text-base font-semibold text-slate-900">${escapeHtml(CONSENT_LABELS[type])} | Version ${escapeHtml(displayVersion)}</h3>
                            <p class="mt-1 text-sm text-slate-600">${escapeHtml(doc.document_title)}</p>
                            <p class="mt-1 text-xs text-slate-500">${escapeHtml(optionalNote)}</p>
                        </div>
                        <span class="inline-flex rounded-full px-3 py-1 text-xs font-semibold ${granted ? 'bg-emerald-100 text-emerald-800' : 'bg-amber-100 text-amber-800'}">${escapeHtml(statusLabel)}</span>
                    </div>
                    <p class="mt-2 text-xs font-medium ${isApproved ? 'text-emerald-800' : 'text-amber-800'}">${isDraft ? 'Draft document. ' : ''}${escapeHtml(documentStatus)}</p>
                    <details class="mt-4 rounded-lg border border-slate-200 bg-slate-50 p-3">
                        <summary class="cursor-pointer text-sm font-semibold text-blue-700">Read ${isDraft ? 'draft review copy' : 'current document'}</summary>
                        <pre class="mt-3 whitespace-pre-wrap break-words text-sm text-slate-700 font-sans">${escapeHtml(doc.document_body)}</pre>
                        <p class="mt-3 text-xs text-slate-500">Integrity hash: ${escapeHtml(doc.document_sha256)}</p>
                    </details>
                    <p class="mt-3 rounded-lg border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-900">${escapeHtml(approvalMessage)}</p>
                    <div class="mt-4 flex flex-wrap gap-2">
                        <button type="button" class="bm-btn-primary" data-consent-action="granted" data-consent-type="${escapeHtml(type)}" data-document-version="${escapeHtml(doc.document_version)}" data-document-hash="${escapeHtml(doc.document_sha256)}" ${grantDisabled ? 'disabled' : ''}>
                            ${granted ? 'Already accepted' : !state.ageGate ? 'Complete age attestation first' : !isApproved ? 'Acceptance unavailable' : discoveryDraft ? 'Awaiting live discovery document' : 'I agree to this version'}
                        </button>
                        <button type="button" class="bm-btn-secondary" data-consent-action="withdrawn" data-consent-type="${escapeHtml(type)}" data-document-version="${escapeHtml(latest?.document_version || doc.document_version)}" ${latest && latest.consent_action === 'granted' ? '' : 'disabled'}>
                            Withdraw consent
                        </button>
                    </div>
                </article>
            `;
        }).join('');
    }

    function fillProfileForm() {
        const profile = state.profile;
        const setValue = (id, value) => {
            const el = document.getElementById(id);
            if (el) el.value = value == null ? '' : value;
        };

        setValue('singles-display-name', profile?.display_name || '');
        setValue('singles-gender', profile?.gender_identity || '');
        setValue('singles-intention', profile?.relationship_intention || '');
        setValue('singles-bio', profile?.bio || '');
        setValue('singles-occupation', profile?.occupation || '');
        setValue('singles-country', profile?.country_code || 'UG');
        setValue('singles-region', profile?.region || '');
        setValue('singles-district', profile?.district || '');
        setValue('singles-interests', (profile?.interests || []).join(', '));

        const faith = document.getElementById('singles-christian-declaration');
        if (faith) faith.checked = profile?.christian_declaration === true;

        const locked = !canEditProfileData();
        [
            'singles-display-name', 'singles-gender', 'singles-intention', 'singles-bio',
            'singles-occupation', 'singles-country', 'singles-region', 'singles-district',
            'singles-interests', 'singles-christian-declaration', 'singles-profile-save'
        ].forEach((id) => {
            const el = document.getElementById(id);
            if (el) el.disabled = locked || (id === 'singles-christian-declaration' && !hasGrantedCurrent('faith_data_processing') && !profile?.christian_declaration);
        });

        const note = document.getElementById('singles-profile-gate-note');
        if (note) {
            if (!state.ageGate) {
                note.textContent = 'Complete the adult age attestation first.';
            } else if (!hasApprovedCurrentDocuments(PROFILE_COLLECTION_CONSENTS)) {
                note.textContent = consentApprovalBlockMessage();
            } else if (!hasProfileCollectionConsents()) {
                note.textContent = 'Grant Singles participation, Terms, and Privacy Notice consent before creating or editing a profile.';
            } else {
                note.textContent = state.profile
                    ? `Current status: ${profileStatusLabel(state.profile.profile_status)}. Other members cannot browse profiles in this release.`
                    : 'You have not created a profile yet. Other members cannot browse Singles profiles in this release.';
            }
        }
    }

    function fillPreferencesForm() {
        const prefs = state.preferences;
        const setValue = (id, value) => {
            const el = document.getElementById(id);
            if (el) el.value = value == null ? '' : value;
        };

        setValue('singles-pref-min-age', prefs?.minimum_age ?? 18);
        setValue('singles-pref-max-age', prefs?.maximum_age ?? 99);
        setValue('singles-pref-country', prefs?.preferred_country_code || '');
        setValue('singles-pref-region', prefs?.preferred_region || '');
        setValue('singles-pref-district', prefs?.preferred_district || '');
        setCheckboxValues('singles-pref-gender', prefs?.preferred_gender_identities || []);
        setCheckboxValues('singles-pref-intention', prefs?.preferred_relationship_intentions || []);

        const locked = !state.profile || !hasProfileCollectionConsents();
        document.querySelectorAll('#singles-preferences-form input, #singles-preferences-form button').forEach((el) => {
            el.disabled = locked;
        });

        const note = document.getElementById('singles-preferences-note');
        if (note) {
            note.textContent = locked
                ? 'Preference editing is paused until you have a private profile and current required profile setup consents.'
                : 'Choose the age range and location you would prefer when Singles Corner discovery becomes available. Your choices are saved privately; they do not let you browse other members or make your profile visible now.';
        }
    }

    function renderLifecycle() {
        const el = document.getElementById('singles-lifecycle-panel');
        if (!el) return;

        if (!state.profile) {
            el.innerHTML = '<p class="text-sm text-slate-600">You have not created a profile yet. Create a private profile before activation controls become available.</p>';
            return;
        }

        const status = state.profile.profile_status;
        const canActivate = ['draft', 'paused'].includes(status) && hasActivationConsents() && state.profile.christian_declaration === true;
        const canPause = status === 'active';

        el.innerHTML = `
            <p class="text-sm text-slate-700">Current profile status: <strong>${escapeHtml(profileStatusLabel(status))}</strong></p>
            <p class="mt-2 text-xs text-slate-500">
                Activation requires current Singles participation, Faith data processing, Terms acceptance and Privacy notice consent, plus your Christian faith declaration.
                Profile discovery consent is separate and is not required to activate a private profile. Photo processing consent is separate and required only for photo uploads.
            </p>
            <div class="mt-4 flex flex-wrap gap-2">
                <button type="button" id="singles-activate-btn" class="bm-btn-primary" ${canActivate ? '' : 'disabled'}>Activate private profile</button>
                <button type="button" id="singles-pause-btn" class="bm-btn-secondary" ${canPause ? '' : 'disabled'}>Pause private profile</button>
            </div>
            ${!canActivate && ['draft', 'paused'].includes(status) ? '<p class="mt-3 text-sm text-amber-800">Activation is blocked until the four core consents and your Christian faith declaration are complete.</p>' : ''}
            ${['draft', 'paused'].includes(status) && !hasApprovedCurrentDocuments(ACTIVATION_CONSENTS) ? `<p class="mt-3 text-sm text-amber-800">${escapeHtml(consentApprovalBlockMessage())}</p>` : ''}
            ${['under_review', 'suspended'].includes(status) ? '<p class="mt-3 text-sm text-amber-800">This profile is under moderation review or suspended. Contact support if you need help.</p>' : ''}
        `;

        document.getElementById('singles-activate-btn')?.addEventListener('click', activateProfile);
        document.getElementById('singles-pause-btn')?.addEventListener('click', pauseProfile);
    }

    function renderPhotos() {
        const grid = document.getElementById('singles-photo-grid');
        const note = document.getElementById('singles-photo-note');
        const uploadBtn = document.getElementById('singles-photo-upload-btn');
        const fileInput = document.getElementById('singles-photo-file');
        if (!grid || !note) return;

        const eligible = canUploadPhotos();
        if (uploadBtn) uploadBtn.disabled = !eligible || state.photos.length >= MAX_PHOTOS;
        if (fileInput) fileInput.disabled = !eligible || state.photos.length >= MAX_PHOTOS;

        if (!state.profile) {
            note.textContent = 'Create a private Singles profile before managing your photos.';
        } else if (!['draft', 'active'].includes(state.profile.profile_status)) {
            note.textContent = 'Photo uploads are available only while your private profile is awaiting activation or active.';
        } else {
            const missingPhotoRequirements = [];
            if (!hasApprovedCurrentDocuments(ACTIVATION_CONSENTS)) missingPhotoRequirements.push('server-verified approval for the current core consent documents');
            if (!hasActivationConsents()) missingPhotoRequirements.push('the four current core activation consents');
            if (state.profile.christian_declaration !== true) missingPhotoRequirements.push('your Christian faith declaration');
            if (!hasPhotoConsent()) missingPhotoRequirements.push('separate current Profile photo processing consent');
            const requirementsText = missingPhotoRequirements.length > 1
                ? `${missingPhotoRequirements.slice(0, -1).join(', ')} and ${missingPhotoRequirements[missingPhotoRequirements.length - 1]}`
                : missingPhotoRequirements[0];
            note.textContent = missingPhotoRequirements.length
                ? `To upload a photo, you need ${requirementsText}.`
                : `Private bucket uploads only. Maximum ${MAX_PHOTOS} images (JPEG, PNG or WebP, 5 MB each). Files stay pending until Super Admin moderation.`;
        }

        if (!state.photos.length) {
            grid.innerHTML = `
                <div class="col-span-full rounded-xl border border-dashed border-slate-300 bg-slate-50 px-4 py-8 text-center text-sm text-slate-600">
                    No Singles photos uploaded yet.
                </div>
            `;
            return;
        }

        grid.innerHTML = state.photos.map((photo) => `
            <article class="rounded-xl border border-slate-200 bg-white overflow-hidden">
                <div class="aspect-square bg-slate-100 flex items-center justify-center">
                    ${photo.signedUrl
                        ? `<img src="${escapeHtml(photo.signedUrl)}" alt="Singles profile photo" class="h-full w-full object-cover">`
                        : '<span class="text-xs text-slate-500 px-3 text-center">Preview unavailable</span>'}
                </div>
                <div class="p-3 space-y-2">
                    <p class="text-xs font-semibold uppercase tracking-wide text-slate-500">Order ${escapeHtml(String(photo.display_order))}</p>
                    <p class="text-sm font-semibold text-slate-800">Status: ${escapeHtml(photoStatusLabel(photo.moderation_status))}</p>
                    ${photo.moderation_note ? `<p class="text-xs text-slate-500">${escapeHtml(photo.moderation_note)}</p>` : ''}
                    <button type="button" class="bm-btn-secondary w-full" data-delete-photo="${escapeHtml(photo.photo_id)}">Delete photo</button>
                </div>
            </article>
        `).join('');
    }

    function renderBlocks() {
        const list = document.getElementById('singles-blocks-list');
        if (!list) return;

        if (!state.blocks.length) {
            list.innerHTML = '<p class="text-sm text-slate-600">You have not blocked any members. You can block a member using their BelieversMeet member ID.</p>';
            return;
        }

        list.innerHTML = state.blocks.map((block) => `
            <div class="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-slate-200 bg-white px-4 py-3">
                <div>
                    <p class="text-sm font-semibold text-slate-800">Blocked member</p>
                    <p class="text-xs text-slate-400 mt-1">${escapeHtml(new Date(block.created_at).toLocaleString())}</p>
                </div>
                <button type="button" class="bm-btn-secondary" data-unblock-id="${escapeHtml(block.id)}">Unblock</button>
            </div>
        `).join('');
    }

    function renderReports() {
        const list = document.getElementById('singles-reports-list');
        if (!list) return;

        if (!state.reports.length) {
            list.innerHTML = '<p class="text-sm text-slate-600">You have not submitted a safety report. If you need to raise a concern, you can submit one below.</p>';
            return;
        }

        list.innerHTML = state.reports.map((report) => {
            const reasonLabel = REPORT_REASONS.find((item) => item.value === report.reason)?.label || 'Other';
            const statusLabel = REPORT_STATUS_LABELS[report.report_status] || 'Status unavailable';
            return `
                <article class="rounded-xl border border-slate-200 bg-white p-4">
                    <div class="flex flex-wrap items-start justify-between gap-2">
                        <div>
                            <p class="text-sm font-semibold text-slate-900">${escapeHtml(reasonLabel)}</p>
                            <p class="text-xs text-slate-500 mt-1">${escapeHtml(new Date(report.created_at).toLocaleString())}</p>
                        </div>
                        <span class="inline-flex rounded-full bg-slate-100 px-3 py-1 text-xs font-semibold text-slate-700">${escapeHtml(statusLabel)}</span>
                    </div>
                    ${report.reported_user_id ? '<p class="mt-2 text-xs text-slate-500">A specific member was identified in this report.</p>' : '<p class="mt-2 text-xs text-slate-500">No specific member was identified.</p>'}
                    ${report.details ? `<p class="mt-2 text-sm text-slate-700">${escapeHtml(report.details)}</p>` : ''}
                    ${report.resolution_note ? `<p class="mt-2 text-sm text-emerald-800">Resolution: ${escapeHtml(report.resolution_note)}</p>` : ''}
                </article>
            `;
        }).join('');
    }

    function renderSafetyControls() {
        const note = document.getElementById('singles-safety-draft-note');
        if (note) {
            note.textContent = 'Blocking and reporting are available regardless of consent status.';
            note.hidden = false;
        }
    }

    function renderAll() {
        renderOverview();
        renderAgeGate();
        renderConsents();
        fillProfileForm();
        fillPreferencesForm();
        renderLifecycle();
        renderPhotos();
        renderBlocks();
        renderReports();
        renderSafetyControls();
    }

    async function submitAgeGate(event) {
        event.preventDefault();
        if (state.busy) return;

        const dobInput = document.getElementById('singles-dob');
        const dateOfBirth = dobInput?.value;
        if (!dateOfBirth) {
            setBanner('Enter your date of birth.', 'error');
            return;
        }
        if (!window.SinglesCornerValidation.isAdultDob(dateOfBirth)) {
            setBanner('Singles Corner is available only to adults aged 18 and above.', 'error');
            return;
        }

        try {
            setBusy(true, 'singles-age-submit', 'Saving...');
            const { error } = await client().rpc('record_singles_age_gate', {
                p_date_of_birth: dateOfBirth
            });
            if (error) throw error;
            setBanner('Date of birth attestation saved. It does not independently verify your identity.', 'success');
            await refreshAll();
        } catch (error) {
            setBanner(formatError(error), 'error');
        } finally {
            setBusy(false, 'singles-age-submit');
        }
    }

    async function handleConsentClick(event) {
        const button = event.target.closest('[data-consent-action]');
        if (!button || state.busy) return;

        const consentType = button.getAttribute('data-consent-type');
        const consentAction = button.getAttribute('data-consent-action');
        const documentVersion = button.getAttribute('data-document-version');
        const documentHash = button.getAttribute('data-document-hash');
        if (!consentType || !consentAction || !documentVersion) return;
        if (consentAction === 'granted'
            && consentType === 'profile_discovery'
            && window.SinglesCornerValidation.isDraftVersion(documentVersion)) {
            setBanner('Discovery consent cannot be granted against a draft document. A current non-draft version must be published and approved first.', 'warn');
            return;
        }

        const currentDocument = currentDocumentFor(consentType);
        if (consentAction === 'granted'
            && (!currentDocument
                || currentDocument.document_version !== documentVersion
                || currentDocument.document_sha256 !== documentHash
                || !isApprovedConsentDocument(currentDocument))) {
            setBanner('Consent cannot be recorded because the exact current document version and content hash are not approved.', 'warn');
            return;
        }
        if (consentAction === 'granted' && !state.ageGate) {
            setBanner('Complete the adult age attestation before granting consent.', 'warn');
            return;
        }

        if (consentAction === 'withdrawn') {
            const confirmed = window.confirm(
                'Withdrawing a core Singles consent may pause your active private profile. Profile discovery and photo processing consents are separate. Continue?'
            );
            if (!confirmed) return;
        }

        try {
            setBusy(true);
            button.disabled = true;
            const { error } = await client().rpc('record_singles_consent', {
                p_consent_type: consentType,
                p_consent_action: consentAction,
                p_document_version: documentVersion
            });
            if (error) throw error;
            setBanner(
                consentAction === 'granted'
                    ? `Recorded consent for ${CONSENT_LABELS[consentType] || consentType}.`
                    : `Withdrew consent for ${CONSENT_LABELS[consentType] || consentType}.`,
                'success'
            );
            await refreshAll();
        } catch (error) {
            setBanner(formatError(error), 'error');
            button.disabled = false;
        } finally {
            setBusy(false);
        }
    }

    async function saveProfile(event) {
        event.preventDefault();
        if (state.busy || !canEditProfileData()) return;

        const displayName = document.getElementById('singles-display-name')?.value.trim() || '';
        const genderIdentity = document.getElementById('singles-gender')?.value || '';
        const relationshipIntention = document.getElementById('singles-intention')?.value || '';
        const christianDeclaration = document.getElementById('singles-christian-declaration')?.checked === true;
        const previousChristianDeclaration = state.profile?.christian_declaration === true;
        const christianDeclarationBeingEnabled = christianDeclaration && !previousChristianDeclaration;
        const bio = document.getElementById('singles-bio')?.value.trim() || null;
        const occupation = document.getElementById('singles-occupation')?.value.trim() || null;
        const countryCode = (document.getElementById('singles-country')?.value || 'UG').trim().toUpperCase();
        const region = document.getElementById('singles-region')?.value.trim() || null;
        const district = document.getElementById('singles-district')?.value.trim() || null;
        const interests = parseInterests(document.getElementById('singles-interests')?.value);

        const validationError = window.SinglesCornerValidation.validateProfile({
            displayName,
            genderIdentity,
            relationshipIntention,
            countryCode,
            bio,
            occupation,
            region,
            district,
            interests
        });
        if (validationError) {
            setBanner(validationError, 'error');
            return;
        }
        if (christianDeclarationBeingEnabled && !hasGrantedCurrent('faith_data_processing')) {
            setBanner('Grant current Faith data processing consent before enabling the Christian faith declaration.', 'error');
            return;
        }

        const payload = {
            display_name: displayName,
            gender_identity: genderIdentity,
            relationship_intention: relationshipIntention,
            bio,
            occupation,
            interests,
            country_code: countryCode,
            region,
            district
        };

        try {
            setBusy(true, 'singles-profile-save', 'Saving...');
            let error;
            if (state.profile) {
                ({ error } = await client()
                    .from('singles_profiles')
                    .update(payload)
                    .eq('user_id', state.user.id));
            } else {
                ({ error } = await client()
                    .from('singles_profiles')
                    .insert([{ ...payload, user_id: state.user.id }]));
            }
            if (error) throw error;
            if (previousChristianDeclaration !== christianDeclaration) {
                const { error: declarationError } = await client().rpc('set_singles_christian_declaration', {
                    p_is_christian: christianDeclaration
                });
                if (declarationError) throw declarationError;
            }
            setBanner('Singles profile saved.', 'success');
            await refreshAll();
        } catch (error) {
            setBanner(formatError(error), 'error');
        } finally {
            setBusy(false, 'singles-profile-save');
        }
    }

    async function savePreferences(event) {
        event.preventDefault();
        if (state.busy || !state.profile) return;
        if (!hasProfileCollectionConsents()) {
            setBanner(hasApprovedCurrentDocuments(PROFILE_COLLECTION_CONSENTS)
                ? 'Grant the current profile setup consents before saving preferences.'
                : consentApprovalBlockMessage(), 'warn');
            return;
        }

        const minimumAge = Number(document.getElementById('singles-pref-min-age')?.value);
        const maximumAge = Number(document.getElementById('singles-pref-max-age')?.value);
        const preferredCountry = (document.getElementById('singles-pref-country')?.value || '').trim().toUpperCase();
        const preferredRegion = document.getElementById('singles-pref-region')?.value.trim() || null;
        const preferredDistrict = document.getElementById('singles-pref-district')?.value.trim() || null;
        const preferredGenders = selectedCheckboxValues('singles-pref-gender');
        const preferredIntentions = selectedCheckboxValues('singles-pref-intention');

        const validationError = window.SinglesCornerValidation.validatePreferences({
            minimumAge,
            maximumAge,
            preferredCountry,
            preferredRegion,
            preferredDistrict,
            preferredGenders,
            preferredIntentions
        });
        if (validationError) {
            setBanner(validationError, 'error');
            return;
        }

        const payload = {
            minimum_age: minimumAge,
            maximum_age: maximumAge,
            preferred_gender_identities: preferredGenders,
            preferred_relationship_intentions: preferredIntentions,
            preferred_country_code: preferredCountry || null,
            preferred_region: preferredRegion,
            preferred_district: preferredDistrict
        };

        try {
            setBusy(true, 'singles-preferences-save', 'Saving...');
            let error;
            if (state.preferences) {
                ({ error } = await client()
                    .from('singles_preferences')
                    .update(payload)
                    .eq('user_id', state.user.id));
            } else {
                ({ error } = await client()
                    .from('singles_preferences')
                    .insert([{ ...payload, user_id: state.user.id }]));
            }
            if (error) throw error;
            setBanner('Discovery preferences saved.', 'success');
            await refreshAll();
        } catch (error) {
            setBanner(formatError(error), 'error');
        } finally {
            setBusy(false, 'singles-preferences-save');
        }
    }

    async function activateProfile() {
        if (state.busy) return;
        if (!state.profile || !['draft', 'paused'].includes(state.profile.profile_status)) return;
        if (!state.ageGate || !hasActivationConsents() || state.profile.christian_declaration !== true) {
            setBanner('To activate your private profile, complete the adult age attestation, grant the four core consents for their approved current versions, and affirm your Christian faith declaration. Profile discovery and photo-processing consent are separate.', 'error');
            return;
        }
        try {
            setBusy(true, 'singles-activate-btn', 'Activating...');
            const { error } = await client().rpc('activate_singles_profile');
            if (error) throw error;
            setBanner('Your private profile is active. It remains hidden until you grant a current non-draft discovery consent and enable your visibility settings.', 'success');
            await refreshAll();
        } catch (error) {
            setBanner(formatError(error), 'error');
        } finally {
            setBusy(false, 'singles-activate-btn');
        }
    }

    async function pauseProfile() {
        if (state.busy) return;
        try {
            setBusy(true, 'singles-pause-btn', 'Pausing...');
            const { error } = await client().rpc('pause_singles_profile');
            if (error) throw error;
            setBanner('Your private profile is paused and hidden from discovery.', 'success');
            await refreshAll();
        } catch (error) {
            setBanner(formatError(error), 'error');
        } finally {
            setBusy(false, 'singles-pause-btn');
        }
    }

    function nextDisplayOrder() {
        const used = new Set(state.photos.map((photo) => photo.display_order));
        for (let order = 0; order <= 5; order += 1) {
            if (!used.has(order)) return order;
        }
        return null;
    }

    async function uploadPhoto(event) {
        event.preventDefault();
        if (state.busy || !canUploadPhotos()) return;

        const fileInput = document.getElementById('singles-photo-file');
        const file = fileInput?.files?.[0];
        const validationError = window.SinglesCornerValidation.validatePhoto(file);
        if (validationError) {
            setBanner(validationError, 'error');
            return;
        }
        if (state.photos.length >= MAX_PHOTOS) {
            setBanner('A Singles profile can have at most six photos.', 'error');
            return;
        }

        const displayOrder = nextDisplayOrder();
        if (displayOrder == null) {
            setBanner('No free photo slots remain.', 'error');
            return;
        }

        const photoId = window.crypto.randomUUID();
        const extension = ALLOWED_PHOTO_TYPES[file.type];
        const objectPath = `${state.user.id}/${photoId}.${extension}`;
        let uploadAttempted = false;
        let fileUploaded = false;

        try {
            setBusy(true, 'singles-photo-upload-btn', 'Uploading...');

            const { error: insertError } = await client()
                .from('singles_profile_photos')
                .insert([{
                    photo_id: photoId,
                    user_id: state.user.id,
                    object_path: objectPath,
                    display_order: displayOrder
                }]);
            if (insertError) throw insertError;
            uploadAttempted = true;
            const { error: uploadError } = await client().storage
                .from(PHOTO_BUCKET)
                .upload(objectPath, file, {
                    cacheControl: '3600',
                    upsert: false,
                    contentType: file.type
                });
            if (uploadError) throw uploadError;
            fileUploaded = true;

            if (fileInput) fileInput.value = '';
            setBanner('Photo uploaded and queued for moderation.', 'success');
        } catch (error) {
            const cleanupErrors = [];
            if (uploadAttempted) {
                try {
                    const { error: cleanupError } = await client().storage
                        .from(PHOTO_BUCKET)
                        .remove([objectPath]);
                    if (cleanupError) cleanupErrors.push(`Storage cleanup: ${formatError(cleanupError)}`);
                } catch (cleanupError) {
                    cleanupErrors.push(`Storage cleanup: ${formatError(cleanupError)}`);
                }
            }
            try {
                const { error: cleanupError } = await client()
                    .from('singles_profile_photos')
                    .delete()
                    .eq('photo_id', photoId);
                if (cleanupError) cleanupErrors.push(`Metadata cleanup: ${formatError(cleanupError)}`);
            } catch (cleanupError) {
                cleanupErrors.push(`Metadata cleanup: ${formatError(cleanupError)}`);
            }
            const cleanupMessage = cleanupErrors.length
                ? ` Cleanup was incomplete: ${cleanupErrors.join('; ')}. Please contact support.`
                : '';
            setBanner(`${formatError(error)}${cleanupMessage}`, 'error');
        } finally {
            setBusy(false, 'singles-photo-upload-btn');
        }

        if (fileUploaded) {
            try {
                await refreshAll();
            } catch (refreshError) {
                setBanner(`Photo uploaded and queued for moderation, but the page could not refresh: ${formatError(refreshError)}.`, 'warn');
            }
        }
    }

    async function deletePhoto(photoId) {
        if (state.busy || !photoId) return;
        const photo = state.photos.find((item) => item.photo_id === photoId);
        if (!photo) return;
        if (!window.confirm('Delete this Singles photo permanently?')) return;

        setBusy(true);
        let storageDeleted = false;
        let metadataDeleted = false;
        let storageError = null;
        let metadataError = null;
        let refreshError = null;
        try {
            const { error } = await client().storage
                .from(PHOTO_BUCKET)
                .remove([photo.object_path]);
            if (error) storageError = error;
            else storageDeleted = true;
        } catch (error) {
            storageError = error;
        }

        if (storageDeleted) {
            try {
                const { error } = await client()
                    .from('singles_profile_photos')
                    .delete()
                    .eq('photo_id', photoId)
                    .eq('user_id', state.user.id);
                if (error) metadataError = error;
                else metadataDeleted = true;
            } catch (error) {
                metadataError = error;
            }
        }

        try {
            await refreshAll();
        } catch (error) {
            refreshError = error;
            // Keep a metadata row that could not be removed visible and retryable,
            // even when the refresh could not replace its now-missing preview URL.
            if (storageDeleted && !metadataDeleted) {
                photo.signedUrl = null;
                renderPhotos();
            }
        }
        setBusy(false);

        if (storageDeleted && metadataDeleted) {
            setBanner(refreshError
                ? `Photo and metadata were deleted, but the page could not refresh: ${formatError(refreshError)}.`
                : 'Photo deleted.', refreshError ? 'warn' : 'success');
        } else if (storageError) {
            const refreshMessage = refreshError ? ` Page refresh also failed: ${formatError(refreshError)}.` : '';
            setBanner(`Storage deletion failed; the photo metadata was retained so you can retry. ${formatError(storageError)}.${refreshMessage}`, 'error');
        } else if (metadataError) {
            const refreshMessage = refreshError ? ` Page refresh also failed: ${formatError(refreshError)}.` : '';
            setBanner(`The Storage object was deleted, but its metadata row could not be deleted and remains available for cleanup retry. ${formatError(metadataError)}.${refreshMessage}`, 'error');
        } else {
            setBanner('Photo deletion did not complete.', 'error');
        }
    }

    async function submitBlock(event) {
        event.preventDefault();
        if (state.busy) return;
        const input = document.getElementById('singles-block-user-id');
        const blockedUserId = (input?.value || '').trim();
        if (!UUID_PATTERN.test(blockedUserId)) {
            setBanner('Enter a valid BelieversMeet member ID to block this member.', 'error');
            return;
        }
        if (blockedUserId.toLowerCase() === state.user.id.toLowerCase()) {
            setBanner('You cannot block yourself.', 'error');
            return;
        }

        try {
            setBusy(true, 'singles-block-submit', 'Saving...');
            const { error } = await client()
                .from('singles_blocks')
                .insert([{
                    blocker_user_id: state.user.id,
                    blocked_user_id: blockedUserId
                }]);
            if (error) throw error;
            if (input) input.value = '';
            setBanner('Member blocked. You can remove this block at any time below.', 'success');
            await refreshAll();
        } catch (error) {
            setBanner(formatError(error), 'error');
        } finally {
            setBusy(false, 'singles-block-submit');
        }
    }

    async function unblockUser(blockId) {
        if (state.busy || !blockId) return;
        try {
            setBusy(true);
            const { error } = await client()
                .from('singles_blocks')
                .delete()
                .eq('id', blockId)
                .eq('blocker_user_id', state.user.id);
            if (error) throw error;
            setBanner('Block removed.', 'success');
            await refreshAll();
        } catch (error) {
            setBanner(formatError(error), 'error');
        } finally {
            setBusy(false);
        }
    }

    async function submitReport(event) {
        event.preventDefault();
        if (state.busy) return;
        const reason = document.getElementById('singles-report-reason')?.value || '';
        const details = document.getElementById('singles-report-details')?.value.trim() || null;
        const reportedRaw = (document.getElementById('singles-report-user-id')?.value || '').trim();
        const reportedUserId = reportedRaw ? reportedRaw : null;

        if (!REPORT_REASONS.some((item) => item.value === reason)) {
            setBanner('Select a valid report reason.', 'error');
            return;
        }
        if (reportedUserId && !UUID_PATTERN.test(reportedUserId)) {
            setBanner('Enter a valid BelieversMeet member ID, or leave the member field blank.', 'error');
            return;
        }
        if (reportedUserId && reportedUserId.toLowerCase() === state.user.id.toLowerCase()) {
            setBanner('You cannot report yourself.', 'error');
            return;
        }
        if (details && details.length > 3000) {
            setBanner('Report details must be 3000 characters or fewer.', 'error');
            return;
        }

        try {
            setBusy(true, 'singles-report-submit', 'Submitting...');
            const { error } = await client()
                .from('singles_reports')
                .insert([{
                    reporter_user_id: state.user.id,
                    reported_user_id: reportedUserId,
                    reason,
                    details
                }]);
            if (error) throw error;
            document.getElementById('singles-report-form')?.reset();
            setBanner('Safety report submitted.', 'success');
            await refreshAll();
        } catch (error) {
            setBanner(formatError(error), 'error');
        } finally {
            setBusy(false, 'singles-report-submit');
        }
    }

    function bindEvents() {
        document.getElementById('singles-age-form')?.addEventListener('submit', submitAgeGate);
        document.getElementById('singles-consent-list')?.addEventListener('click', handleConsentClick);
        document.getElementById('singles-profile-form')?.addEventListener('submit', saveProfile);
        document.getElementById('singles-preferences-form')?.addEventListener('submit', savePreferences);
        document.getElementById('singles-photo-form')?.addEventListener('submit', uploadPhoto);
        document.getElementById('singles-block-form')?.addEventListener('submit', submitBlock);
        document.getElementById('singles-report-form')?.addEventListener('submit', submitReport);

        document.getElementById('singles-photo-grid')?.addEventListener('click', (event) => {
            const button = event.target.closest('[data-delete-photo]');
            if (button) deletePhoto(button.getAttribute('data-delete-photo'));
        });

        document.getElementById('singles-blocks-list')?.addEventListener('click', (event) => {
            const button = event.target.closest('[data-unblock-id]');
            if (button) unblockUser(button.getAttribute('data-unblock-id'));
        });

        document.getElementById('singles-refresh-btn')?.addEventListener('click', async () => {
            try {
                setBusy(true, 'singles-refresh-btn', 'Refreshing...');
                await refreshAll();
                setBanner('Singles Corner data refreshed.', 'success');
            } catch (error) {
                setBanner(formatError(error), 'error');
            } finally {
                setBusy(false, 'singles-refresh-btn');
            }
        });
    }

    function populateStaticOptions() {
        const genderSelect = document.getElementById('singles-gender');
        if (genderSelect && !genderSelect.options.length) {
            genderSelect.innerHTML = '<option value="">Select...</option>' + GENDER_OPTIONS
                .map((option) => `<option value="${escapeHtml(option.value)}">${escapeHtml(option.label)}</option>`)
                .join('');
        }

        const intentionSelect = document.getElementById('singles-intention');
        if (intentionSelect && !intentionSelect.options.length) {
            intentionSelect.innerHTML = '<option value="">Select...</option>' + INTENTION_OPTIONS
                .map((option) => `<option value="${escapeHtml(option.value)}">${escapeHtml(option.label)}</option>`)
                .join('');
        }

        const reasonSelect = document.getElementById('singles-report-reason');
        if (reasonSelect && reasonSelect.options.length <= 1) {
            reasonSelect.innerHTML = '<option value="">Select reason...</option>' + REPORT_REASONS
                .map((option) => `<option value="${escapeHtml(option.value)}">${escapeHtml(option.label)}</option>`)
                .join('');
        }

        const genderBoxes = document.getElementById('singles-pref-gender-boxes');
        if (genderBoxes && !genderBoxes.children.length) {
            genderBoxes.innerHTML = GENDER_OPTIONS.map((option) => `
                <label class="inline-flex items-center gap-2 text-sm text-slate-700">
                    <input type="checkbox" name="singles-pref-gender" value="${escapeHtml(option.value)}" class="rounded border-slate-300 text-blue-600">
                    <span>${escapeHtml(option.label)}</span>
                </label>
            `).join('');
        }

        const intentionBoxes = document.getElementById('singles-pref-intention-boxes');
        if (intentionBoxes && !intentionBoxes.children.length) {
            intentionBoxes.innerHTML = INTENTION_OPTIONS.map((option) => `
                <label class="inline-flex items-center gap-2 text-sm text-slate-700">
                    <input type="checkbox" name="singles-pref-intention" value="${escapeHtml(option.value)}" class="rounded border-slate-300 text-blue-600">
                    <span>${escapeHtml(option.label)}</span>
                </label>
            `).join('');
        }
    }

    async function init() {
        const loading = document.getElementById('singles-loading');
        const content = document.getElementById('singles-content');

        try {
            const sb = await waitForClient();
            if (!sb) {
                setBanner('Could not initialize Supabase. Refresh and try again.', 'error');
                return;
            }

            const { data: { user }, error: userError } = await sb.auth.getUser();
            if (userError || !user) {
                window.location.replace('login.html');
                return;
            }

            state.user = user;
            populateStaticOptions();
            bindEvents();
            await refreshAll();

            if (loading) loading.hidden = true;
            if (content) content.hidden = false;
        } catch (error) {
            console.error('Singles Corner initialization failed:', error);
            setBanner(formatError(error), 'error');
            if (loading) {
                loading.innerHTML = `<p class="text-sm text-red-700">${escapeHtml(formatError(error))}</p>`;
            }
        }
    }

    document.addEventListener('DOMContentLoaded', init);
})();
