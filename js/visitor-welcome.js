(() => {
    'use strict';

    const params = new URLSearchParams(location.search);
    const churchId = params.get('church_id') || '';
    const eventId = params.get('event_id') || '';
    const requestedSource = params.get('source') || '';
    let client = null;
    let consentVersion = '';
    let captureSource = 'public_church';
    // Retain one key while a submission outcome is uncertain so retries cannot create duplicates.
    let pendingIdempotencyKey = null;
    const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

    function feedback(message, type = 'info') {
        const box = document.getElementById('welcome-feedback');
        box.className = 'mb-4 rounded-xl border px-4 py-3 text-sm ' +
            (type === 'error' ? 'border-rose-200 bg-rose-50 text-rose-800' :
                type === 'success' ? 'border-emerald-200 bg-emerald-50 text-emerald-800' :
                    'border-blue-200 bg-blue-50 text-blue-800');
        box.textContent = message;
        box.classList.remove('hidden');
    }

    async function waitForClient() {
        for (let i = 0; i < 30; i++) {
            if (window.sbClient || window.supabaseClient) return window.sbClient || window.supabaseClient;
            await new Promise(resolve => setTimeout(resolve, 150));
        }
        return null;
    }

    async function initialize() {
        client = await waitForClient();
        if (!client) {
            disableIntake('The welcome form could not connect. Please use the church’s published contact details.');
            return;
        }
        if (!uuidPattern.test(churchId)) {
            disableIntake('This visitor welcome link is incomplete. Please scan the QR code supplied by the church.');
            return;
        }

        captureSource = requestedSource === 'church_qr' ? 'church_qr' : 'public_church';
        if (eventId && uuidPattern.test(eventId)) captureSource = 'event_referral';
        if (eventId && !uuidPattern.test(eventId)) {
            disableIntake('This event link is not valid. Please use the church’s main welcome link.');
            return;
        }

        const { data, error } = await client.rpc('get_public_church_visitor_intake_config', {
            p_church_id: churchId
        });
        if (error || !data || !data.consent_version || !data.consent_text) {
            disableIntake('This church has not enabled online visitor welcome requests, or the link is no longer active.');
            return;
        }

        consentVersion = data.consent_version;
        document.getElementById('welcome-church-name').textContent = data.church_name || 'Your church';
        document.getElementById('welcome-consent-text').textContent = data.consent_text;
        document.getElementById('welcome-public-church-link').href =
            'public-church.html?id=' + encodeURIComponent(churchId);
        document.getElementById('welcome-form-card').classList.remove('hidden');
        document.getElementById('welcome-form').addEventListener('submit', submitWelcome);
    }

    function disableIntake(message) {
        document.getElementById('welcome-church-name').textContent = 'Church welcome';
        document.getElementById('welcome-disabled').classList.remove('hidden');
        document.getElementById('welcome-public-church-link').href = uuidPattern.test(churchId)
            ? 'public-church.html?id=' + encodeURIComponent(churchId)
            : 'public-church.html';
        feedback(message, 'info');
    }

    async function submitWelcome(event) {
        event.preventDefault();
        const button = document.getElementById('welcome-submit');
        button.disabled = true;
        try {
            const name = document.getElementById('welcome-name').value.trim();
            const phone = document.getElementById('welcome-phone').value.trim();
            const email = document.getElementById('welcome-email').value.trim().toLowerCase();
            const preference = document.getElementById('welcome-preferred-contact').value;
            const consent = document.getElementById('welcome-consent').checked;

            if (!consent) throw new Error('Please confirm the church welcome consent before submitting.');
            if (!phone && !email) throw new Error('Enter a phone number or email address for the requested follow-up.');
            if (preference === 'phone' && !phone) throw new Error('Enter your phone number or choose email as your preferred contact.');
            if (preference === 'email' && !email) throw new Error('Enter your email address or choose phone as your preferred contact.');
            if (!name || name.length < 2 || name.length > 120) throw new Error('Enter your name (2–120 characters).');
            if (!crypto?.randomUUID) throw new Error('This browser cannot securely submit the request. Please try a recent browser.');

            if (!pendingIdempotencyKey) pendingIdempotencyKey = crypto.randomUUID();

            const payload = {
                churchId,
                displayName: name,
                phone: phone || null,
                email: email || null,
                preferredContactMethod: preference,
                captureSource,
                consentVersion,
                consentGiven: true,
                eventId: captureSource === 'event_referral' ? eventId : null,
                idempotencyKey: pendingIdempotencyKey
            };

            const { data, error } = await client.functions.invoke('church-visitor-intake', { body: payload });
            if (error || !data || data.success !== true || data.received !== true) {
                const message = data?.error || error?.message || 'The request could not be submitted. Please try again.';
                throw new Error(message);
            }

            // The server confirmed receipt; a future intentional request gets a fresh key.
            pendingIdempotencyKey = null;
            event.target.reset();
            document.getElementById('welcome-form-card').innerHTML =
                '<div class="p-7 text-center sm:p-10">' +
                '<div class="mx-auto flex h-14 w-14 items-center justify-center rounded-full bg-emerald-50 text-emerald-700"><i class="fas fa-check text-2xl" aria-hidden="true"></i></div>' +
                '<h2 class="mt-4 text-xl font-extrabold text-slate-900">Thank you for reaching out</h2>' +
                '<p class="mt-2 text-sm leading-6 text-slate-600">Your welcome request has been received by the church. A church representative may contact you using the contact method you selected.</p>' +
                '<p class="mt-3 text-xs text-slate-500">No BelieversMeet member account has been created.</p>' +
                '</div>';
        } catch (error) {
            feedback(error?.message || 'The request could not be submitted. Please try again.', 'error');
        } finally {
            button.disabled = false;
        }
    }

    document.addEventListener('DOMContentLoaded', initialize);
})();
