(function () {
    'use strict';

    const byId = id => document.getElementById(id);
    const form = byId('notification-preferences-form');
    if (!form || form.dataset.bound === 'true') return;
    form.dataset.bound = 'true';

    let savedPushEnabled = false;
    let activeDevices = [];
    let busy = false;

    function setStatus(message, tone) {
        const status = byId('notification-preferences-status');
        if (!status) return;
        status.textContent = message;
        status.className = 'text-sm ' + (tone === 'error'
            ? 'text-red-700'
            : tone === 'success' ? 'text-emerald-700' : 'text-slate-500');
    }

    function setPushStatus(message) {
        const status = byId('notification-push-status');
        if (status) status.textContent = message;
        const enable = byId('notification-push-enable');
        if (enable) {
            enable.disabled = true;
            enable.title = 'Browser push setup is not available in this build yet.';
        }
    }

    function showDevices(devices) {
        const container = byId('notification-push-devices');
        const disableButton = byId('notification-push-disable');
        activeDevices = Array.isArray(devices) ? devices : [];
        if (!container) return;
        container.replaceChildren();

        if (!activeDevices.length) {
            if (disableButton) disableButton.hidden = !savedPushEnabled;
            return;
        }
        if (disableButton) disableButton.hidden = false;

        activeDevices.forEach(device => {
            const row = document.createElement('div');
            row.className = 'flex flex-col sm:flex-row sm:items-center justify-between gap-2 rounded-lg border border-slate-200 bg-white px-3 py-2';
            const detail = document.createElement('div');
            detail.className = 'min-w-0';
            const label = document.createElement('p');
            label.className = 'text-xs font-semibold text-slate-800';
            label.textContent = device.user_agent || 'Registered browser';
            const seen = document.createElement('p');
            seen.className = 'text-[11px] text-slate-500';
            const seenDate = device.last_seen_at ? new Date(device.last_seen_at) : null;
            seen.textContent = 'Last active: ' + (seenDate && Number.isFinite(seenDate.getTime())
                ? seenDate.toLocaleString()
                : 'Not available');
            detail.append(label, seen);

            const button = document.createElement('button');
            button.type = 'button';
            button.className = 'shrink-0 rounded-lg border border-slate-200 px-3 py-1.5 text-xs font-bold text-slate-700 hover:bg-slate-50';
            button.textContent = 'Remove device';
            button.dataset.revokeDevice = device.id;
            row.append(detail, button);
            container.appendChild(row);
        });
    }

    async function waitForClient() {
        for (let attempt = 0; attempt < 20 && !window.sbClient; attempt++) {
            await new Promise(resolve => window.setTimeout(resolve, 200));
        }
        if (!window.sbClient) throw new Error('The account service is not ready. Refresh the page and try again.');
        const { data, error } = await window.sbClient.auth.getSession();
        if (error || !data?.session?.access_token) throw new Error('Please sign in again to manage notification preferences.');
    }

    async function loadPreferences() {
        try {
            await waitForClient();
            const { data, error } = await window.sbClient.rpc('get_my_notification_preferences');
            if (error) throw error;
            const preference = Array.isArray(data) ? data[0] : data;
            if (preference) {
                byId('notification-email-mode').value = preference.email_mode || 'off';
                byId('notification-timezone').value = preference.timezone_name || 'UTC';
                savedPushEnabled = preference.push_enabled === true;
            }

            if (savedPushEnabled) {
                try {
                    const { data: devices, error: devicesError } =
                        await window.sbClient.rpc('list_my_notification_push_devices');
                    if (devicesError) throw devicesError;
                    showDevices(devices || []);
                    setPushStatus('Your account has browser-push preferences saved. New browser/device registration is not enabled in this build; existing registered devices are shown below.');
                } catch (deviceError) {
                    showDevices([]);
                    setPushStatus('Browser push device details are temporarily unavailable. Your saved preference has not been changed.');
                    console.warn('[notification-preferences] device list unavailable:', deviceError);
                }
            } else {
                showDevices([]);
                setPushStatus('Browser push registration is not available in this build yet. Your in-app notification bell remains available; email preferences can still be saved below.');
            }
            setStatus('Your notification preferences are up to date.', 'success');
        } catch (error) {
            setStatus(error?.message || 'Notification preferences could not be loaded.', 'error');
            setPushStatus('Browser push setup is not available until notification preferences are connected.');
        }
    }

    async function savePreferences() {
        if (busy) return;
        busy = true;
        const button = byId('notification-preferences-save');
        const originalText = button?.textContent || 'Save Notification Preferences';
        if (button) {
            button.disabled = true;
            button.textContent = 'Saving preferences…';
        }
        setStatus('Saving your notification preferences…');
        try {
            await waitForClient();
            const emailMode = byId('notification-email-mode').value;
            const timeZone = byId('notification-timezone').value.trim();
            if (!timeZone) throw new Error('Enter a time zone, for example Africa/Kampala.');
            try {
                new Intl.DateTimeFormat('en', { timeZone }).format(new Date());
            } catch {
                throw new Error('Enter a valid IANA time zone, for example Africa/Kampala.');
            }
            const { data, error } = await window.sbClient.rpc('update_my_notification_preferences', {
                p_email_mode: emailMode,
                p_push_enabled: savedPushEnabled,
                p_timezone_name: timeZone
            });
            if (error) throw error;
            const saved = Array.isArray(data) ? data[0] : data;
            if (saved) {
                savedPushEnabled = saved.push_enabled === true;
                byId('notification-timezone').value = saved.timezone_name || timeZone;
            }
            setStatus('Your notification preferences have been saved.', 'success');
        } catch (error) {
            console.error('[notification-preferences] save failed:', error);
            setStatus(error?.message || 'Preferences could not be saved. Please try again.', 'error');
        } finally {
            busy = false;
            if (button) {
                button.disabled = false;
                button.textContent = originalText;
            }
        }
    }

    async function revokeDevice(deviceId) {
        if (!deviceId || busy) return;
        busy = true;
        try {
            const { data, error } = await window.sbClient.rpc('revoke_my_notification_push_device', {
                p_subscription_id: deviceId
            });
            if (error) throw error;
            if (data !== true) throw new Error('BelieversMeet did not confirm that the device was removed.');
            await loadPreferences();
        } catch (error) {
            setStatus(error?.message || 'The browser device could not be removed.', 'error');
        } finally {
            busy = false;
        }
    }

    async function revokeAllDevices() {
        if (busy || (!activeDevices.length && !savedPushEnabled)) return;
        if (!window.confirm('Turn off browser push on all registered devices?')) return;
        busy = true;
        const button = byId('notification-push-disable');
        if (button) button.disabled = true;
        try {
            for (const device of activeDevices) {
                const { error } = await window.sbClient.rpc('revoke_my_notification_push_device', {
                    p_subscription_id: device.id
                });
                if (error) throw error;
            }
            const { data, error } = await window.sbClient.rpc('update_my_notification_preferences', {
                p_email_mode: byId('notification-email-mode').value,
                p_push_enabled: false,
                p_timezone_name: byId('notification-timezone').value.trim() || 'UTC'
            });
            if (error) throw error;
            savedPushEnabled = false;
            showDevices([]);
            setPushStatus('Browser push is turned off for this account. The in-app notification bell remains available.');
            setStatus('Browser notifications have been turned off on all your registered devices.', 'success');
        } catch (error) {
            setStatus(error?.message || 'Some browser devices could not be removed. Check the list and try again.', 'error');
            await loadPreferences();
        } finally {
            busy = false;
            if (button) button.disabled = false;
        }
    }

    form.addEventListener('submit', event => {
        event.preventDefault();
        void savePreferences();
    });

    byId('notification-push-disable')?.addEventListener('click', () => void revokeAllDevices());
    byId('notification-push-devices')?.addEventListener('click', event => {
        const button = event.target.closest('[data-revoke-device]');
        if (button) void revokeDevice(button.dataset.revokeDevice);
    });

    void loadPreferences();
})();
