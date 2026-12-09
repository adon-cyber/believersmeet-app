/* Shared, side-effect-free validation for Singles Corner forms. */
(function (root) {
    'use strict';

    const GENDERS = ['man', 'woman', 'non_binary', 'self_described', 'prefer_not_to_say'];
    const INTENTIONS = ['marriage', 'serious_relationship', 'friendship_first'];
    const MAX_PHOTO_BYTES = 5 * 1024 * 1024;
    const PHOTO_TYPES = ['image/jpeg', 'image/png', 'image/webp'];

    function isValidDateString(value) {
        if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
        const [year, month, day] = value.split('-').map(Number);
        const parsed = new Date(Date.UTC(year, month - 1, day));
        return parsed.getUTCFullYear() === year
            && parsed.getUTCMonth() === month - 1
            && parsed.getUTCDate() === day;
    }

    function isAdultDob(value, today) {
        if (!isValidDateString(value)) return false;
        const [birthYear, birthMonth, birthDay] = value.split('-').map(Number);
        const now = today && typeof today.getFullYear === 'function' ? today : new Date();
        const year = now.getFullYear();
        const month = now.getMonth() + 1;
        const day = now.getDate();
        const adultYear = year - 18;
        return birthYear < adultYear
            || (birthYear === adultYear && (birthMonth < month || (birthMonth === month && birthDay <= day)));
    }

    function validateProfile(input) {
        const value = input || {};
        const displayName = String(value.displayName || '').trim();
        if (displayName.length < 2 || displayName.length > 60) return 'Display name must be between 2 and 60 characters.';
        if (!GENDERS.includes(value.genderIdentity)) return 'Select a valid gender identity.';
        if (!INTENTIONS.includes(value.relationshipIntention)) return 'Select a valid relationship intention.';
        if (!/^[A-Z]{2}$/.test(String(value.countryCode || ''))) return 'Country code must be a 2-letter ISO code.';
        if (String(value.bio || '').length > 600) return 'Bio must be 600 characters or fewer.';
        if (String(value.occupation || '').length > 100) return 'Occupation must be 100 characters or fewer.';
        if (String(value.region || '').length > 100) return 'Region must be 100 characters or fewer.';
        if (String(value.district || '').length > 100) return 'District must be 100 characters or fewer.';
        if (!Array.isArray(value.interests) || value.interests.length > 20) return 'Enter no more than 20 interests.';
        return null;
    }

    function validatePreferences(input) {
        const value = input || {};
        if (!Number.isInteger(value.minimumAge) || value.minimumAge < 18 || value.minimumAge > 100) {
            return 'Minimum age must be an integer between 18 and 100.';
        }
        if (!Number.isInteger(value.maximumAge) || value.maximumAge < 18 || value.maximumAge > 100) {
            return 'Maximum age must be an integer between 18 and 100.';
        }
        if (value.minimumAge > value.maximumAge) return 'Minimum age cannot exceed maximum age.';
        if (value.preferredCountry && !/^[A-Z]{2}$/.test(value.preferredCountry)) {
            return 'Preferred country must be a 2-letter ISO code or blank.';
        }
        if (String(value.preferredRegion || '').length > 100) return 'Preferred region must be 100 characters or fewer.';
        if (String(value.preferredDistrict || '').length > 100) return 'Preferred district must be 100 characters or fewer.';
        if (!Array.isArray(value.preferredGenders)
            || value.preferredGenders.length > 5
            || value.preferredGenders.some((item) => !GENDERS.includes(item))) {
            return 'Select up to five valid preferred gender identities.';
        }
        if (!Array.isArray(value.preferredIntentions)
            || value.preferredIntentions.length > 3
            || value.preferredIntentions.some((item) => !INTENTIONS.includes(item))) {
            return 'Select up to three valid preferred relationship intentions.';
        }
        return null;
    }

    function validatePhoto(file) {
        if (!file) return 'Select an image file first.';
        if (!PHOTO_TYPES.includes(file.type)) return 'Only JPEG, PNG or WebP images are allowed.';
        if (!Number.isFinite(file.size) || file.size < 0 || file.size > MAX_PHOTO_BYTES) {
            return 'Images must be 5 MB or smaller.';
        }
        return null;
    }

    function isDraftVersion(version) {
        return /-draft$/i.test(String(version || '').trim());
    }

    // Approval is a server-supplied operational state for this exact content.
    // A version string or publication status alone can never establish approval.
    function isApprovedExactDocument(document, expectedVersion, expectedHash) {
        return Boolean(document)
            && document.is_approved === true
            && document.document_version === expectedVersion
            && document.document_sha256 === expectedHash
            && /^[0-9a-f]{64}$/.test(String(expectedHash || ''));
    }

    function hasCurrentApprovedConsent(latestConsent, document) {
        return Boolean(latestConsent && document)
            && latestConsent.consent_action === 'granted'
            && isApprovedExactDocument(document, latestConsent.document_version, latestConsent.document_sha256);
    }

    function hasRequiredCoreConsents(consentsByType, documentsByType, requiredTypes) {
        return Array.isArray(requiredTypes)
            && requiredTypes.length > 0
            && requiredTypes.every((type) => hasCurrentApprovedConsent(
                consentsByType && consentsByType[type],
                documentsByType && documentsByType[type]
            ));
    }

    function consentApprovalMessage(document) {
        if (document && document.is_approved === true) {
            return 'Approved for operational use against this exact version and hash. This status is not independent legal review or legal-compliance certification.';
        }
        return 'Not approved for use. A draft label is shown when present; a non-draft version is not proof of legal approval.';
    }

    function formatError(error, fallback) {
        const code = error && typeof error === 'object' ? String(error.code || '') : '';
        if (code === 'P4290') return 'You have reached the safety report limit for the last 24 hours. Try again later.';
        if (code === '42501') return 'This action is unavailable with your current account or Singles Corner status.';
        if (code === '22023') return 'Check the information you entered and try again.';
        if (code === '23505') return 'That action has already been recorded.';
        return fallback || 'We could not complete that request. Please try again. If the problem continues, contact support.';
    }

    root.SinglesCornerValidation = Object.freeze({
        isAdultDob,
        validateProfile,
        validatePreferences,
        validatePhoto,
        isDraftVersion,
        isApprovedExactDocument,
        hasCurrentApprovedConsent,
        hasRequiredCoreConsents,
        consentApprovalMessage,
        formatError
    });
})(window);
