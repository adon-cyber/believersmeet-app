(function () {
    'use strict';

    const form = document.getElementById('notification-preferences-form');
    if (!form) return;

    const emailModeInput = document.getElementById('notification-email-mode');
    const timezoneInput = document.getElementById('notification-timezone');
    const saveButton = document.getElementById('notification-preferences-save');
    const statusNode = document.getElementById('notification-preferences-status');
    const pushStatusNode = document.getElementById('notification-push-status');

    let currentPushEnabled = false;
    let saving = false;

    function setStatus(message, tone) {
        if (!statusNode) return;
        statusNode.textContent = message;
        statusNode.classList.remove('text-slate-500', 'text-emerald-700', 'text-red-700');
        statusNode.classList.add(tone === 'success' ? 'text-emerald-700' : tone === 'error' ? 'text-red-700' : 'text-slate-500');
    }

    function getPreferenceRow(data) {
        if (Array.isArray(data)) return data[0] || null;
        return data && typeof data === 'object' ? data : null;
    }

    async function waitForClient() {
        let attempts = 0;
        while (!window.sbClient && attempts < 30) {
            await new Promise(resolve => window.setTimeout(resolve, 150));
            attempts += 1;
        }
        if (!window.sbClient) throw new Error('The secure account service is not ready. Refresh and try again.');
        return window.sbClient;
    }

    async function loadPreferences() {
        try {
            const client = await waitForClient();
            const { data: userData, error: userError } = await client.auth.getUser();
            if (userError) throw userError;
            if (!userData?.user) {
                setStatus('Please sign in to manage notification preferences.', 'error');
                if (saveButton) saveButton.disabled = true;
                return;
            }

            const { data, error } = await client.rpc('get_my_notification_preferences');
            if (error) throw error;

            const preferences = getPreferenceRow(data);
            if (!preferences) throw new Error('Your notification preferences could not be loaded.');

            emailModeInput.value = ['off', 'immediate', 'daily_digest', 'weekly_digest'].includes(preferences.email_mode)
                ? preferences.email_mode
                : 'off';
            timezoneInput.value = preferences.timezone_name || 'UTC';
            currentPushEnabled = preferences.push_enabled === true;

            if (pushStatusNode && currentPushEnabled) {
                pushStatusNode.textContent = 'Your browser push preference is saved. Device registration and delivery remain paused until secure push keys and the dispatcher are configured.';
            }

            setStatus('Preferences loaded. Email and push delivery are not active yet.', 'neutral');
        } catch (error) {
            console.error('Notification preferences could not be loaded:', error);
            setStatus(error?.message || 'Notification preferences could not be loaded.', 'error');
            if (saveButton) saveButton.disabled = true;
        }
    }

    form.addEventListener('submit', async event => {
        event.preventDefault();
        if (saving) return;

        const emailMode = emailModeInput?.value || 'off';
        const timezoneName = (timezoneInput?.value || '').trim();
        if (!timezoneName) {
            setStatus('Enter a valid time zone, such as Africa/Kampala.', 'error');
            timezoneInput?.focus();
            return;
        }

        saving = true;
        if (saveButton) {
            saveButton.disabled = true;
            saveButton.textContent = 'Saving…';
        }
        setStatus('Saving your preferences…', 'neutral');

        try {
            const client = await waitForClient();
            const { data, error } = await client.rpc('update_my_notification_preferences', {
                p_email_mode: emailMode,
                p_push_enabled: currentPushEnabled,
                p_timezone_name: timezoneName
            });
            if (error) throw error;

            const saved = getPreferenceRow(data);
            if (saved) {
                currentPushEnabled = saved.push_enabled === true;
                emailModeInput.value = saved.email_mode || 'off';
                timezoneInput.value = saved.timezone_name || timezoneName;
            }

            setStatus('Preferences saved. Email and browser-push delivery remain paused until their providers are activated.', 'success');
        } catch (error) {
            console.error('Notification preferences could not be saved:', error);
            setStatus(error?.message || 'Your notification preferences could not be saved. Please try again.', 'error');
        } finally {
            saving = false;
            if (saveButton) {
                saveButton.disabled = false;
                saveButton.textContent = 'Save Notification Preferences';
            }
        }
    });

    function initialize() {
        void loadPreferences();
    }

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        initialize();
    }
})();
