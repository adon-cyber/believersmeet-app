/* P2.1 Pastoral Care Church Admin configuration.
 * Configuration and roster access are server-guarded by RPC. This page does
 * not query or mutate pastoral-care tables directly.
 */
(function () {
    'use strict';

    const state = { client: null, profile: null, roster: [], routes: [], policy: null };
    const $ = id => document.getElementById(id);
    const escapeHtml = value => String(value ?? '').replace(/[&<>"']/g, ch => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    })[ch]);

    function notice(message, kind = 'info') {
        const element = $('pastoral-care-admin-notice');
        element.className = 'mb-5 rounded-xl border px-4 py-3 text-sm';
        const styles = kind === 'error'
            ? ['border-rose-200', 'bg-rose-50', 'text-rose-800']
            : kind === 'success'
                ? ['border-emerald-200', 'bg-emerald-50', 'text-emerald-800']
                : ['border-blue-200', 'bg-blue-50', 'text-blue-800'];
        element.classList.add(...styles);
        element.textContent = message;
        element.classList.remove('hidden');
    }

    function isUnavailableRpc(error) {
        const code = String(error?.code || '');
        const message = String(error?.message || '').toLowerCase();
        return code === 'PGRST202' || code === '42883' ||
            message.includes('could not find the function') ||
            message.includes('function') && message.includes('does not exist');
    }

    async function waitForClient() {
        for (let attempt = 0; attempt < 40; attempt += 1) {
            const client = window.sbClient || window.supabaseClient;
            if (client) return client;
            await new Promise(resolve => setTimeout(resolve, 100));
        }
        throw new Error('BelieversMeet could not connect to the database. Refresh and try again.');
    }

    async function loadProfile() {
        const { data: authData, error: authError } = await state.client.auth.getUser();
        if (authError) throw authError;
        if (!authData?.user) {
            window.location.replace('login.html?redirect=pastoral-care-admin.html');
            return false;
        }

        const { data: profile, error } = await state.client
            .from('profiles')
            .select('id, church_id, role, status, is_blocked')
            .eq('id', authData.user.id)
            .maybeSingle();

        if (error) throw error;
        if (!profile || profile.role !== 'church_admin' ||
            profile.status !== 'active' || profile.is_blocked === true || !profile.church_id) {
            throw new Error('Only the active Church Admin for this church can configure Pastoral Care.');
        }
        state.profile = profile;
        return true;
    }

    function policyRecord(data) {
        return Array.isArray(data) ? (data[0] || null) : (data || null);
    }

    function renderPolicy(policy) {
        state.policy = policy || { is_enabled: false, retention_job_ready: false };
        const retentionReady = state.policy.retention_job_ready === true;
        $('pastoral-care-enabled').checked = state.policy.is_enabled === true;
        $('pastoral-care-consent-version').value = state.policy.consent_version || '';
        $('pastoral-care-consent-text').value = state.policy.consent_text || '';
        $('pastoral-care-retention-days').value = state.policy.retention_days || 365;
        $('pastoral-care-policy-state').textContent = state.policy.is_enabled
            ? 'Intake status: enabled · Retention scheduler healthy'
            : 'Intake status: disabled';
        $('pastoral-care-retention-readiness').textContent = retentionReady
            ? 'Retention scheduler: ready. A successful purge completed within the last 48 hours.'
            : 'Retention scheduler: not ready. A trusted server-side scheduled purge must be configured and complete successfully before member intake can be enabled.';
        $('pastoral-care-retention-readiness').className = retentionReady
            ? 'rounded-xl border border-emerald-200 bg-emerald-50 p-4 text-xs leading-5 text-emerald-900'
            : 'rounded-xl border border-amber-200 bg-amber-50 p-4 text-xs leading-5 text-amber-900';
    }

    function renderRoster() {
        const selected = new Set(state.routes.map(route => route.pastor_profile_id));
        const host = $('pastoral-care-pastor-roster');

        if (!state.roster.length) {
            host.innerHTML = '<div class="rounded-xl border border-dashed border-slate-200 p-5 text-sm text-slate-500 sm:col-span-2">No active, unblocked Pastors are currently eligible. Appoint an eligible Pastor through the church member-management workflow first.</div>';
            $('pastoral-care-route-state').textContent = 'No eligible Pastors available.';
            $('pastoral-care-save-routes').disabled = true;
            return;
        }

        $('pastoral-care-save-routes').disabled = false;
        host.innerHTML = state.roster.map(person => {
            const checked = selected.has(person.profile_id);
            return '<label class="flex cursor-pointer items-center gap-3 rounded-xl border border-slate-200 px-4 py-3 transition hover:border-blue-300 hover:bg-blue-50/50">' +
                '<input type="checkbox" data-pastoral-care-pastor value="' + escapeHtml(person.profile_id) + '"' +
                (checked ? ' checked' : '') +
                ' class="h-4 w-4 rounded border-slate-300 text-blue-700 focus:ring-blue-600">' +
                '<span class="min-w-0 flex-1"><span class="block truncate text-sm font-semibold text-slate-900">' +
                escapeHtml(person.full_name || 'Unnamed Pastor') +
                '</span><span class="mt-0.5 block text-xs text-slate-500">Pastor · Active church account</span></span>' +
                (checked ? '<span class="rounded-full bg-blue-50 px-2 py-1 text-[10px] font-bold text-blue-800">Assigned</span>' : '') +
                '</label>';
        }).join('');

        $('pastoral-care-route-state').textContent = state.routes.length
            ? state.routes.length + ' Pastor route' + (state.routes.length === 1 ? '' : 's') + ' currently active.'
            : 'No Pastors are currently assigned.';
    }

    async function loadWorkspace() {
        const [policyResult, rosterResult, routesResult] = await Promise.all([
            state.client.rpc('get_pastoral_care_admin_policy', {
                p_church_id: state.profile.church_id
            }),
            state.client.rpc('get_pastoral_care_route_roster'),
            state.client.rpc('get_pastoral_care_routes', {
                p_church_id: state.profile.church_id
            })
        ]);

        const failed = [policyResult, rosterResult, routesResult].find(result => result.error);
        if (failed?.error) {
            if (isUnavailableRpc(failed.error)) {
                $('pastoral-care-admin-loading').classList.add('hidden');
                notice('The Pastoral Care database services have not been deployed to this environment yet. No configuration was changed.', 'info');
                return;
            }
            throw failed.error;
        }

        renderPolicy(policyRecord(policyResult.data));
        state.roster = Array.isArray(rosterResult.data) ? rosterResult.data : [];
        state.routes = Array.isArray(routesResult.data) ? routesResult.data : [];
        renderRoster();

        $('pastoral-care-admin-loading').classList.add('hidden');
        $('pastoral-care-admin-workspace').classList.remove('hidden');
    }

    async function savePolicy(event) {
        event.preventDefault();
        const enabled = $('pastoral-care-enabled').checked;
        const consentVersion = $('pastoral-care-consent-version').value.trim();
        const consentText = $('pastoral-care-consent-text').value.trim();
        const retentionDays = Number($('pastoral-care-retention-days').value);

        if (enabled) {
            if (state.policy?.retention_job_ready !== true) {
                notice('Member intake cannot be enabled until the trusted scheduled retention purge is configured and has completed successfully within the last 48 hours. This readiness can only be confirmed by the server scheduler.', 'error');
                return;
            }
            if (!state.routes.length) {
                notice('Assign at least one active Pastor and save the route before enabling member requests.', 'error');
                return;
            }
            if (!consentVersion || consentVersion.length > 64 ||
                consentText.length < 60 || consentText.length > 2000 ||
                !Number.isInteger(retentionDays) || retentionDays < 30 || retentionDays > 3650) {
                notice('To enable intake, provide a notice version, a 60–2000 character privacy notice and a retention period from 30 to 3650 days.', 'error');
                return;
            }
        }

        const button = $('pastoral-care-save-policy');
        button.disabled = true;
        try {
            const { error } = await state.client.rpc('set_pastoral_care_intake_policy', {
                p_church_id: state.profile.church_id,
                p_is_enabled: enabled,
                p_consent_version: enabled ? consentVersion : null,
                p_consent_text: enabled ? consentText : null,
                p_retention_days: enabled ? retentionDays : null
            });
            if (error) throw error;
            notice(enabled
                ? 'Pastoral-care requests are now open. Your privacy notice and data-retention settings have been saved.'
                : 'Pastoral-care requests are turned off. Existing cases will continue to follow their saved retention schedule.',
                'success');
            await loadWorkspace();
        } catch (error) {
            notice(error?.message || 'The intake policy could not be saved.', 'error');
        } finally {
            button.disabled = false;
        }
    }

    async function saveRoutes() {
        const selected = Array.from(document.querySelectorAll('[data-pastoral-care-pastor]:checked'))
            .map(input => input.value);
        if (selected.length === 0 && state.routes.length > 0) {
            const confirmed = window.confirm('Remove the final Pastor route? This will automatically disable member intake and close outstanding assignments for removed recipients.');
            if (!confirmed) return;
        } else if (selected.length === 0 && $('pastoral-care-enabled').checked) {
            notice('At least one eligible Pastor must remain assigned while intake is enabled.', 'error');
            return;
        }

        const button = $('pastoral-care-save-routes');
        button.disabled = true;
        try {
            const { data, error } = await state.client.rpc('set_pastoral_care_routes', {
                p_church_id: state.profile.church_id,
                p_pastor_profile_ids: selected
            });
            if (error) throw error;
            notice('Your pastoral-care team assignments have been saved. ' + Number(data || 0) + ' Pastor' +
                (Number(data || 0) === 1 ? ' is' : 's are') + ' now available to receive requests.', 'success');
            await loadWorkspace();
            if (state.policy?.is_enabled === false) {
                $('pastoral-care-enabled').checked = false;
                $('pastoral-care-policy-state').textContent = 'Intake status: disabled';
            }
        } catch (error) {
            notice(error?.message || 'Pastoral Care routes could not be saved.', 'error');
        } finally {
            button.disabled = state.roster.length === 0;
        }
    }

    async function initialize() {
        try {
            state.client = await waitForClient();
            if (!await loadProfile()) return;
            $('pastoral-care-policy-form').addEventListener('submit', savePolicy);
            $('pastoral-care-save-routes').addEventListener('click', saveRoutes);
            await loadWorkspace();
        } catch (error) {
            $('pastoral-care-admin-loading').classList.add('hidden');
            notice(error?.message || 'Pastoral Care settings could not be loaded.', 'error');
        }
    }

    document.addEventListener('DOMContentLoaded', initialize);
})();
