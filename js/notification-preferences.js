(function () {
    'use strict';

    const form = document.getElementById('notification-preferences-form');
    if (!form) return;

    const emailModeInput = document.getElementById('notification-email-mode');
    const timezoneInput = document.getElementById('notification-timezone');
    const saveButton = document.getElementById('notification-preferences-save');
    const statusNode = document.getElementById('notification-preferences-status');
    const pushStatusNode = document.getElementById('notification-push-status');
    const pushEnableButton = document.getElementById('notification-push-enable');
    const pushDisableButton = document.getElementById('notification-push-disable');
    const pushDevicesNode = document.getElementById('notification-push-devices');

    let currentPushEnabled = false;
    let currentUserId = null;
    let pushConfig = null;
    let pushDevices = [];
    let savingPreferences = false;
    let changingPushState = false;

    function setStatus(message, tone) {
        if (!statusNode) return;
        statusNode.textContent = message;
        statusNode.classList.remove('text-slate-500', 'text-emerald-700', 'text-red-700');
        statusNode.classList.add(tone === 'success' ? 'text-emerald-700' : tone === 'error' ? 'text-red-700' : 'text-slate-500');
    }

    function setPushStatus(message, tone) {
        if (!pushStatusNode) return;
        pushStatusNode.textContent = message;
        pushStatusNode.classList.remove('text-slate-600', 'text-emerald-700', 'text-red-700');
        pushStatusNode.classList.add(tone === 'success' ? 'text-emerald-700' : tone === 'error' ? 'text-red-700' : 'text-slate-600');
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

    function supportsBrowserPush() {
        return Boolean(
            window.isSecureContext &&
            'serviceWorker' in navigator &&
            'PushManager' in window &&
            typeof window.Notification !== 'undefined'
        );
    }

    function decodeApplicationServerKey(value) {
        const normalized = String(value || '').trim();
        if (!/^[A-Za-z0-9_-]{87}$/.test(normalized)) {
            throw new Error('The browser notification public key is invalid.');
        }
        const padded = normalized + '='.repeat((4 - normalized.length % 4) % 4);
        const binary = window.atob(padded.replace(/-/g, '+').replace(/_/g, '/'));
        const bytes = new Uint8Array(binary.length);
        for (let index = 0; index < binary.length; index += 1) {
            bytes[index] = binary.charCodeAt(index);
        }
        return bytes;
    }

    function formatDeviceDate(value) {
        if (!value) return 'Not available';
        const date = new Date(value);
        return Number.isNaN(date.getTime()) ? 'Not available' : date.toLocaleString();
    }

    function renderPushDevices() {
        if (!pushDevicesNode) return;
        pushDevicesNode.replaceChildren();

        if (!pushDevices.length) {
            const empty = document.createElement('p');
            empty.className = 'text-xs text-slate-500';
            empty.textContent = 'No browser devices are registered to receive push notifications.';
            pushDevicesNode.appendChild(empty);
            return;
        }

        const heading = document.createElement('p');
        heading.className = 'text-xs font-semibold text-slate-600';
        heading.textContent = 'Registered browser devices';
        pushDevicesNode.appendChild(heading);

        pushDevices.forEach(device => {
            const row = document.createElement('div');
            row.className = 'flex flex-col sm:flex-row sm:items-center sm:justify-between gap-2 rounded-lg border border-slate-200 bg-white px-3 py-2';

            const details = document.createElement('div');
            details.className = 'min-w-0';

            const name = document.createElement('p');
            name.className = 'text-sm font-medium text-slate-800';
            name.textContent = (device.user_agent || 'Browser device').slice(0, 120);

            const lastSeen = document.createElement('p');
            lastSeen.className = 'text-xs text-slate-500';
            lastSeen.textContent = 'Last active: ' + formatDeviceDate(device.last_seen_at);

            details.append(name, lastSeen);

            const removeButton = document.createElement('button');
            removeButton.type = 'button';
            removeButton.className = 'bm-btn-secondary self-start sm:self-auto px-3 py-1.5 text-xs';
            removeButton.textContent = 'Remove device';
            removeButton.disabled = changingPushState;
            removeButton.addEventListener('click', () => {
                void removePushDevice(device.id, removeButton);
            });

            row.append(details, removeButton);
            pushDevicesNode.appendChild(row);
        });
    }

    function updatePushButtons() {
        const supported = supportsBrowserPush();
        if (pushEnableButton) {
            pushEnableButton.disabled = changingPushState || !supported || !currentUserId || pushConfig?.available !== true;
            pushEnableButton.textContent = currentPushEnabled
                ? 'Enable or refresh this browser'
                : 'Enable on this browser';
        }
        if (pushDisableButton) {
            pushDisableButton.hidden = !currentPushEnabled && pushDevices.length === 0;
            pushDisableButton.disabled = changingPushState;
        }
        renderPushDevices();
    }

    async function loadPushConfiguration(client) {
        if (!supportsBrowserPush()) {
            pushConfig = { available: false };
            setPushStatus('This browser does not support push notifications on the current connection. Email and the in-app bell remain available.', 'neutral');
            updatePushButtons();
            return;
        }

        if (pushEnableButton) pushEnableButton.disabled = true;
        setPushStatus('Checking secure browser-push configuration…', 'neutral');

        try {
            const { data, error } = await client.functions.invoke('notification-push-config', {
                method: 'POST'
            });
            if (error) throw error;

            if (data?.available === true && typeof data.applicationServerKey === 'string') {
                // Validate locally before enabling the consent action. Only the
                // public VAPID application-server key is returned by the API.
                decodeApplicationServerKey(data.applicationServerKey);
                pushConfig = {
                    available: true,
                    applicationServerKey: data.applicationServerKey
                };
                setPushStatus(
                    currentPushEnabled
                        ? 'Browser push registration is available. Delivery will begin only after the Staging sender/worker is activated.'
                        : 'Browser push is available. Select Enable to review the browser permission prompt and register this device.',
                    'neutral'
                );
            } else {
                pushConfig = { available: false };
                setPushStatus('Browser push is not configured for this environment yet. No browser permission has been requested.', 'neutral');
            }
        } catch (error) {
            pushConfig = { available: false };
            console.warn('Browser push configuration is not available:', error);
            setPushStatus('Browser push setup is not available in this environment yet. No browser permission has been requested.', 'neutral');
        }

        updatePushButtons();
    }

    async function loadPushDevices(client) {
        try {
            const { data, error } = await client.rpc('list_my_notification_push_devices');
            if (error) throw error;
            pushDevices = Array.isArray(data) ? data : [];
        } catch (error) {
            console.error('Browser push devices could not be loaded:', error);
            pushDevices = [];
            if (pushDevicesNode) {
                pushDevicesNode.textContent = 'Registered devices could not be loaded. You can still turn off browser push for your account.';
            }
        }
        updatePushButtons();
        return pushDevices;
    }

    async function updatePushPreference(client, enabled) {
        const emailMode = ['off', 'immediate', 'daily_digest', 'weekly_digest'].includes(emailModeInput?.value)
            ? emailModeInput.value
            : 'off';
        const timezoneName = (timezoneInput?.value || '').trim() || 'UTC';
        const { data, error } = await client.rpc('update_my_notification_preferences', {
            p_email_mode: emailMode,
            p_push_enabled: enabled,
            p_timezone_name: timezoneName
        });
        if (error) throw error;

        const saved = getPreferenceRow(data);
        currentPushEnabled = saved ? saved.push_enabled === true : enabled;
        return saved;
    }

    async function loadPreferences() {
        try {
            const client = await waitForClient();
            const { data: userData, error: userError } = await client.auth.getUser();
            if (userError) throw userError;
            if (!userData?.user) {
                currentUserId = null;
                setStatus('Please sign in to manage notification preferences.', 'error');
                if (saveButton) saveButton.disabled = true;
                updatePushButtons();
                return;
            }
            currentUserId = userData.user.id;

            const { data, error } = await client.rpc('get_my_notification_preferences');
            if (error) throw error;

            const preferences = getPreferenceRow(data);
            if (!preferences) throw new Error('Your notification preferences could not be loaded.');

            emailModeInput.value = ['off', 'immediate', 'daily_digest', 'weekly_digest'].includes(preferences.email_mode)
                ? preferences.email_mode
                : 'off';
            timezoneInput.value = preferences.timezone_name || 'UTC';
            currentPushEnabled = preferences.push_enabled === true;

            await Promise.all([
                loadPushConfiguration(client),
                loadPushDevices(client)
            ]);

            setStatus('Preferences loaded. Email delivery remains paused until its sender is activated.', 'neutral');
        } catch (error) {
            console.error('Notification preferences could not be loaded:', error);
            setStatus(error?.message || 'Notification preferences could not be loaded.', 'error');
            if (saveButton) saveButton.disabled = true;
            if (pushEnableButton) pushEnableButton.disabled = true;
        }
    }

    form.addEventListener('submit', async event => {
        event.preventDefault();
        if (savingPreferences) return;

        const emailMode = emailModeInput?.value || 'off';
        const timezoneName = (timezoneInput?.value || '').trim();
        if (!timezoneName) {
            setStatus('Enter a valid time zone, such as Africa/Kampala.', 'error');
            timezoneInput?.focus();
            return;
        }

        savingPreferences = true;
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

            setStatus('Preferences saved. External email delivery remains paused until its provider is activated.', 'success');
            updatePushButtons();
        } catch (error) {
            console.error('Notification preferences could not be saved:', error);
            setStatus(error?.message || 'Your notification preferences could not be saved. Please try again.', 'error');
        } finally {
            savingPreferences = false;
            if (saveButton) {
                saveButton.disabled = false;
                saveButton.textContent = 'Save Notification Preferences';
            }
        }
    });

    async function enableBrowserPush() {
        if (changingPushState || !pushConfig?.available || !supportsBrowserPush()) return;
        if (window.Notification.permission === 'denied') {
            setPushStatus('Browser notifications are blocked in your browser settings. Allow notifications for this site there, then return and try again.', 'error');
            return;
        }

        changingPushState = true;
        updatePushButtons();
        const wasEnabled = currentPushEnabled;
        let subscription = null;
        let createdSubscription = false;
        let preferenceWasEnabled = false;

        try {
            // This call is made only from the user's button click. No browser
            // permission prompt is requested while the Settings page loads.
            const permission = window.Notification.permission === 'granted'
                ? 'granted'
                : await window.Notification.requestPermission();

            if (permission !== 'granted') {
                setPushStatus(
                    permission === 'denied'
                        ? 'Browser permission was denied. You can enable it later in your browser site settings.'
                        : 'Browser permission was not granted. No device was registered.',
                    'neutral'
                );
                return;
            }

            const client = await waitForClient();
            const { data: userData, error: userError } = await client.auth.getUser();
            if (userError) throw userError;
            if (!userData?.user || userData.user.id !== currentUserId) {
                throw new Error('Your signed-in account changed. Refresh Settings and try again.');
            }

            await navigator.serviceWorker.register('/service-worker.js', { scope: '/' });
            const registration = await navigator.serviceWorker.ready;
            subscription = await registration.pushManager.getSubscription();

            if (!subscription) {
                subscription = await registration.pushManager.subscribe({
                    userVisibleOnly: true,
                    applicationServerKey: decodeApplicationServerKey(pushConfig.applicationServerKey)
                });
                createdSubscription = true;
            }

            const subscriptionData = subscription.toJSON();
            const endpoint = subscriptionData.endpoint;
            const p256dhKey = subscriptionData.keys?.p256dh;
            const authKey = subscriptionData.keys?.auth;
            if (!endpoint || !p256dhKey || !authKey) {
                throw new Error('The browser did not return a complete push subscription. Please try again.');
            }

            await updatePushPreference(client, true);
            preferenceWasEnabled = true;

            const { error: registerError } = await client.rpc('register_my_notification_push_device', {
                p_endpoint: endpoint,
                p_p256dh_key: p256dhKey,
                p_auth_key: authKey,
                p_expires_at: Number.isFinite(subscription.expirationTime)
                    ? new Date(subscription.expirationTime).toISOString()
                    : null,
                p_user_agent: navigator.userAgent
            });

            if (registerError) throw registerError;

            currentPushEnabled = true;
            setPushStatus('This browser is registered for BelieversMeet push notifications. Actual delivery starts only after the Staging provider and dispatcher schedule are activated.', 'success');
            await loadPushDevices(client);
            setStatus('Browser push preference saved for this account.', 'success');
        } catch (error) {
            if (preferenceWasEnabled && !wasEnabled) {
                try {
                    const client = await waitForClient();
                    await updatePushPreference(client, false);
                } catch (rollbackError) {
                    console.error('Browser push preference rollback failed:', rollbackError);
                }
            }
            if (subscription && createdSubscription) {
                try {
                    await subscription.unsubscribe();
                } catch {
                    // The server-side preference rollback remains authoritative.
                }
            }
            currentPushEnabled = wasEnabled;
            console.error('Browser push could not be enabled:', error);
            setPushStatus(error?.message || 'Browser push could not be enabled. Please try again.', 'error');
        } finally {
            changingPushState = false;
            updatePushButtons();
        }
    }

    async function removePushDevice(subscriptionId, button) {
        if (changingPushState || !subscriptionId) return;
        changingPushState = true;
        if (button) button.disabled = true;
        updatePushButtons();

        try {
            const client = await waitForClient();
            const { data, error } = await client.rpc('revoke_my_notification_push_device', {
                p_subscription_id: subscriptionId
            });
            if (error) throw error;
            if (data !== true) throw new Error('That browser device is already removed or is not registered to this account.');

            await loadPushDevices(client);
            if (pushDevices.length === 0 && currentPushEnabled) {
                await updatePushPreference(client, false);
            }
            setPushStatus('The selected device has been removed from BelieversMeet push delivery. Browser site permission may also be managed in your browser settings.', 'success');
        } catch (error) {
            console.error('Browser push device could not be removed:', error);
            setPushStatus(error?.message || 'That device could not be removed. Please try again.', 'error');
        } finally {
            changingPushState = false;
            updatePushButtons();
        }
    }

    async function disablePushEverywhere() {
        if (changingPushState) return;
        changingPushState = true;
        updatePushButtons();

        try {
            const client = await waitForClient();
            // Turn off the account-wide preference first so the worker will
            // stop sending even if one device-revoke request later fails.
            await updatePushPreference(client, false);

            const { data: devices, error: listError } = await client.rpc('list_my_notification_push_devices');
            if (listError) throw listError;

            const revokeResults = await Promise.all(
                (Array.isArray(devices) ? devices : []).map(device =>
                    client.rpc('revoke_my_notification_push_device', {
                        p_subscription_id: device.id
                    })
                )
            );
            const revokeFailed = revokeResults.some(result => result.error || result.data !== true);

            try {
                const registration = await navigator.serviceWorker.getRegistration('/');
                const subscription = await registration?.pushManager?.getSubscription();
                if (subscription) await subscription.unsubscribe();
            } catch (unsubscribeError) {
                console.warn('Local browser push subscription could not be removed:', unsubscribeError);
            }

            currentPushEnabled = false;
            await loadPushDevices(client);
            setPushStatus(
                revokeFailed
                    ? 'Browser push is off for this account. One or more old device records could not be removed; use Remove device to retry.'
                    : 'Browser push is off and all registered BelieversMeet devices have been removed.',
                revokeFailed ? 'neutral' : 'success'
            );
            setStatus('Browser push has been disabled for this account.', 'success');
        } catch (error) {
            console.error('Browser push could not be disabled:', error);
            setPushStatus(error?.message || 'Browser push could not be disabled. Please retry.', 'error');
        } finally {
            changingPushState = false;
            updatePushButtons();
        }
    }

    if (pushEnableButton) {
        pushEnableButton.addEventListener('click', () => {
            void enableBrowserPush();
        });
    }

    if (pushDisableButton) {
        pushDisableButton.addEventListener('click', () => {
            void disablePushEverywhere();
        });
    }

    function initialize() {
        void loadPreferences();
    }

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        initialize();
    }
})();
