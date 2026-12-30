(() => {
    'use strict';

    let sb = null;
    let profile = null;
    let churchId = null;
    let visitorAdminBranchOptions = [];
    let canManageVisitorBranch = false;
    let legacyVisitorPrimaryMode = false;
    let visitorUserId = null;
    let intakeSettings = null;
    let workers = [];
    let linkableMembers = [];
    let services = [];
    let visitors = [];
    let assigned = [];

    const el = id => document.getElementById(id);
    const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    })[c]);
    const admin = () => canManageVisitorBranch;

    function feedback(message, type = 'info') {
        const box = el('visitor-page-feedback');
        box.className = 'mb-5 bm-visitor-feedback' +
            (type === 'error' ? ' is-error' : type === 'success' ? ' is-success' : '');
        box.textContent = message;
        box.classList.remove('hidden');
    }

    function dateText(value, time = true) {
        if (!value) return 'Not recorded';
        const d = new Date(value);
        if (!Number.isFinite(d.getTime())) return 'Not recorded';
        return new Intl.DateTimeFormat(undefined, time
            ? { dateStyle: 'medium', timeStyle: 'short' }
            : { dateStyle: 'medium' }).format(d);
    }

    function toIso(localValue) {
        if (!localValue) return null;
        const d = new Date(localValue);
        if (!Number.isFinite(d.getTime())) throw new Error('Choose a valid date and time.');
        return d.toISOString();
    }

    async function getClient() {
        for (let i = 0; i < 30; i++) {
            if (window.sbClient || window.supabaseClient) return window.sbClient || window.supabaseClient;
            await new Promise(resolve => setTimeout(resolve, 150));
        }
        return null;
    }

    async function rpc(name, args = {}) {
        const { data, error } = await sb.rpc(name, args);
        if (error) throw error;
        return data;
    }

    async function init() {
        sb = await getClient();
        if (!sb) {
            el('visitor-restricted-workspace').classList.remove('hidden');
            feedback('The database connection is unavailable. Refresh and try again.', 'error');
            return;
        }

        const { data: { user }, error: authError } = await sb.auth.getUser();
        if (authError || !user) {
            location.replace('login.html?redirect=' + encodeURIComponent('visitors.html'));
            return;
        }

        const { data, error } = await sb.from('profiles')
            .select('id,church_id,role,status,is_blocked,full_name,display_name')
            .eq('id', user.id).maybeSingle();

        if (error || !data || data.status !== 'active' || data.is_blocked === true) {
            el('visitor-restricted-workspace').classList.remove('hidden');
            feedback('An active church account is required.', 'error');
            return;
        }

        profile = data;
        visitorUserId = user.id;

        if (['super_admin', 'super-admin'].includes(String(profile.role || '').toLowerCase())) {
            el('visitor-restricted-workspace').classList.remove('hidden');
            return;
        }

        const branchOptionsResult = await sb.rpc('get_my_visitor_admin_branch_options');
        if (!branchOptionsResult.error) {
            visitorAdminBranchOptions = Array.isArray(branchOptionsResult.data)
                ? branchOptionsResult.data.filter(option =>
                    option && typeof option.branch_id === 'string' &&
                    typeof option.branch_name === 'string' &&
                    typeof option.organization_name === 'string')
                : [];
            if (visitorAdminBranchOptions.length) {
                const storageKey = 'bmActiveVisitorBranch:v1:' + visitorUserId;
                let preferredBranchId = null;
                try { preferredBranchId = localStorage.getItem(storageKey); } catch (_) {}
                const selected = visitorAdminBranchOptions.find(option => option.branch_id === preferredBranchId) ||
                    visitorAdminBranchOptions.find(option => option.is_primary === true) ||
                    visitorAdminBranchOptions[0];
                churchId = selected.branch_id;
                canManageVisitorBranch = true;
                try { localStorage.setItem(storageKey, churchId); } catch (_) {}
                renderVisitorBranchOptions();
            }
        } else {
            const unavailable = ['42883', 'PGRST202'].includes(String(branchOptionsResult.error.code || '')) ||
                /get_my_visitor_admin_branch_options.*(not found|does not exist)|could not find the function/i.test(
                    String(branchOptionsResult.error.message || '')
                );
            if (!unavailable) {
                el('visitor-restricted-workspace').classList.remove('hidden');
                feedback('Visitor branch permissions could not be verified. Please refresh or contact your administrator.', 'error');
                return;
            }

            // Legacy single-branch installations may keep their previous Church
            // Admin route until M2.4-G2 is deployed. No secondary branch fallback.
            if (profile.role === 'church_admin' && profile.church_id) {
                churchId = profile.church_id;
                canManageVisitorBranch = true;
                legacyVisitorPrimaryMode = true;
            }
        }

        el('visitor-access-badge').textContent = admin()
            ? 'Branch Admin · visitor register' : 'Assigned follow-up only';

        if (admin()) {
            el('visitor-admin-workspace').classList.remove('hidden');
            wireAdmin();
            await loadAdmin();
        } else {
            el('visitor-worker-workspace').classList.remove('hidden');
            el('visitor-worker-workspace').addEventListener('submit', workerSubmit);
            el('visitor-worker-workspace').addEventListener('click', workerClick);
            await loadAssigned();
        }
    }

    function renderVisitorBranchOptions() {
        const host = el('visitor-branch-context');
        const select = el('visitor-branch-select');
        if (!host || !select) return;
        if (visitorAdminBranchOptions.length <= 1) return;

        const grouped = new Map();
        visitorAdminBranchOptions.forEach(option => {
            if (!grouped.has(option.organization_id)) {
                grouped.set(option.organization_id, {
                    name: option.organization_name,
                    branches: []
                });
            }
            grouped.get(option.organization_id).branches.push(option);
        });

        select.replaceChildren();
        grouped.forEach(group => {
            const optgroup = document.createElement('optgroup');
            optgroup.label = group.name;
            group.branches.forEach(branch => {
                const item = document.createElement('option');
                item.value = branch.branch_id;
                item.textContent = branch.branch_name;
                optgroup.appendChild(item);
            });
            select.appendChild(optgroup);
        });
        select.value = churchId;
        host.classList.remove('hidden');
    }

    async function visitorBranchChanged(event) {
        const select = event.currentTarget;
        const previous = churchId;
        select.disabled = true;
        const host = el('visitor-branch-context');
        host?.setAttribute('aria-busy', 'true');
        try {
            const latest = await rpc('get_my_visitor_admin_branch_options');
            const permitted = Array.isArray(latest) ? latest.find(option => option.branch_id === select.value) : null;
            if (!permitted) {
                visitorAdminBranchOptions = Array.isArray(latest) ? latest : [];
                if (!visitorAdminBranchOptions.length) {
                    // Fail closed when all Visitor Branch Admin assignments are
                    // removed. Do not keep displaying previously loaded PII.
                    canManageVisitorBranch = false;
                    legacyVisitorPrimaryMode = false;
                    churchId = null;
                    host?.classList.add('hidden');
                    el('visitor-admin-workspace')?.classList.add('hidden');
                    el('visitor-worker-workspace')?.classList.remove('hidden');
                    el('visitor-worker-workspace')?.addEventListener('submit', workerSubmit);
                    el('visitor-worker-workspace')?.addEventListener('click', workerClick);
                    await loadAssigned();
                    feedback('Your Visitor Branch Admin access has been removed. Only your current assigned follow-ups remain available.', 'error');
                    return;
                }

                churchId = visitorAdminBranchOptions.find(option => option.is_primary)?.branch_id ||
                    visitorAdminBranchOptions[0].branch_id;
                select.value = churchId;
                try { localStorage.setItem('bmActiveVisitorBranch:v1:' + visitorUserId, churchId); } catch (_) {}
                await loadAdmin();
                window.dispatchEvent(new CustomEvent('bm:visitor-branch-changed', {
                    detail: { branchId: churchId }
                }));
                feedback('That branch is no longer available to your Visitor Admin role. The workspace has switched to a branch you can still administer.', 'error');
                return;
            }

            visitorAdminBranchOptions = latest;
            churchId = permitted.branch_id;
            try { localStorage.setItem('bmActiveVisitorBranch:v1:' + visitorUserId, churchId); } catch (_) {}
            await loadAdmin();
            window.dispatchEvent(new CustomEvent('bm:visitor-branch-changed', {
                detail: { branchId: churchId }
            }));
        } catch (error) {
            if (!churchId) churchId = previous;
            select.value = churchId || previous || '';
            feedback(error?.message || 'Could not switch the visitor branch.', 'error');
        } finally {
            select.disabled = false;
            host?.removeAttribute('aria-busy');
        }
    }

    function wireAdmin() {
        el('visitor-branch-select')?.addEventListener('change', visitorBranchChanged);
        el('visitor-settings-form').addEventListener('submit', saveSettings);
        el('visitor-staff-form').addEventListener('submit', createVisitor);
        el('visitor-register-refresh').addEventListener('click', loadAdmin);
        el('visitor-register-list').addEventListener('click', adminClick);
        el('visitor-register-list').addEventListener('submit', assignSubmit);
        el('visitor-register-list').addEventListener('submit', linkMemberSubmit);
        el('visitor-copy-public-link').addEventListener('click', copyLink);
    }

    async function loadAdmin() {
        feedback('Refreshing the church visitor workspace…');
        const visitorArgs = legacyVisitorPrimaryMode ? {} : { p_church_id: churchId };
        const results = await Promise.allSettled([
            legacyVisitorPrimaryMode
                ? rpc('get_church_visitor_intake_settings')
                : rpc('get_church_visitor_intake_settings', visitorArgs),
            legacyVisitorPrimaryMode
                ? rpc('get_church_visitor_followup_workers')
                : rpc('get_church_visitor_followup_workers', visitorArgs),
            legacyVisitorPrimaryMode
                ? rpc('get_church_visitor_linkable_members')
                : rpc('get_church_visitor_linkable_members', visitorArgs),
            rpc('get_church_visitors', legacyVisitorPrimaryMode
                ? { p_limit: 100, p_offset: 0 }
                : { p_church_id: churchId, p_limit: 100, p_offset: 0 }),
            loadServices()
        ]);

        if (results[0].status === 'fulfilled') {
            intakeSettings = results[0].value || null;
            renderSettings();
        } else feedback('Could not load visitor intake settings: ' + (results[0].reason?.message || 'Please retry.'), 'error');

        workers = results[1].status === 'fulfilled' && Array.isArray(results[1].value)
            ? results[1].value : [];
        linkableMembers = results[2].status === 'fulfilled' && Array.isArray(results[2].value)
            ? results[2].value : [];
        visitors = results[3].status === 'fulfilled' && Array.isArray(results[3].value)
            ? results[3].value : [];

        if (results[3].status === 'rejected') {
            el('visitor-register-list').innerHTML =
                '<div class="bm-visitor-empty text-rose-700">The church visitor register could not be loaded.</div>';
            feedback(results[3].reason?.message || 'Could not load visitors.', 'error');
        } else renderRegister();

        updateStats();
        if (results.every(r => r.status === 'fulfilled')) feedback('Visitor workspace refreshed.', 'success');
    }

    function renderSettings() {
        const s = intakeSettings || {};
        el('visitor-consent-version').value = s.consent_version || 'welcome-v1';
        el('visitor-consent-text').value = s.consent_text ||
            'By requesting a church welcome, I agree that this church may use the contact details I provide to contact me about my visit and ways to connect with this church. This is optional and is not permission for general marketing. I can withdraw my request by contacting the church through its published contact details.';
        el('visitor-retention-days').value = s.retention_days || '';
        const retentionReady = s.retention_job_ready === true;
        const retentionLastRun = s.retention_job_last_run_at ? dateText(s.retention_job_last_run_at) : 'No successful run recorded';
        const configuredEnabled = s.intake_enabled === true;
        const enabled = configuredEnabled && retentionReady;
        el('visitor-intake-enabled').checked = enabled;

        const health = el('visitor-retention-health');
        if (retentionReady) {
            health.className = 'mt-3 rounded-lg border border-emerald-200 bg-emerald-50 px-3 py-2 text-[11px] leading-5 text-emerald-800';
            health.textContent = 'Automatic retention is healthy. Last successful run: ' + retentionLastRun +
                '. Schedule: daily at 02:15 Africa/Kampala. New visitor intake is protected by this check.';
        } else {
            health.className = 'mt-3 rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-[11px] leading-5 text-amber-900';
            health.textContent = 'Automatic retention is not healthy yet. Last successful run: ' + retentionLastRun +
                '. Public and staff-assisted contact capture stay disabled until the retention job reports a successful run within 36 hours. Schedule: daily at 02:15 Africa/Kampala.';
        }

        const pill = el('visitor-intake-status');
        pill.className = 'bm-visitor-pill ' + (enabled
            ? 'bg-emerald-50 text-emerald-800'
            : retentionReady ? 'bg-blue-50 text-blue-800' : 'bg-amber-50 text-amber-900');
        pill.textContent = enabled
            ? 'Public intake enabled'
            : retentionReady ? 'Retention healthy · intake disabled' : 'Retention job needs attention';
        const panel = el('visitor-public-link-panel');
        if (enabled) {
            const link = new URL('visitor-welcome.html', location.href);
            link.searchParams.set('church_id', churchId);
            link.searchParams.set('source', 'church_qr');
            el('visitor-public-link').value = link.toString();
            const qrOutput = el('visitor-qr-output');
            qrOutput.innerHTML = '';
            if (window.QRCode) {
                new window.QRCode(qrOutput, {
                    text: link.toString(),
                    width: 156,
                    height: 156,
                    correctLevel: window.QRCode.CorrectLevel?.M || 0
                });
            } else {
                qrOutput.textContent = 'QR code is unavailable in this browser. Use the link above.';
                qrOutput.classList.add('p-3', 'text-xs', 'text-slate-500');
            }
            panel.classList.remove('hidden');
        } else panel.classList.add('hidden');
    }

    async function saveSettings(event) {
        event.preventDefault();
        const button = el('visitor-settings-save');
        button.disabled = true;
        try {
            const version = el('visitor-consent-version').value.trim();
            const text = el('visitor-consent-text').value.trim();
            const retention = Number(el('visitor-retention-days').value);
            if (!version || version.length > 40) throw new Error('Enter a consent version up to 40 characters.');
            if (text.length < 40 || text.length > 2000) throw new Error('Consent wording must be 40–2,000 characters.');
            if (!Number.isInteger(retention) || retention < 30 || retention > 3650) {
                throw new Error('Set a church-approved retention period from 30 to 3,650 days.');
            }
            const enabled = el('visitor-intake-enabled').checked;
            await rpc('configure_church_visitor_intake', {
                ...(legacyVisitorPrimaryMode ? {} : { p_church_id: churchId }),
                p_intake_enabled: enabled,
                p_consent_version: version,
                p_consent_text: text,
                p_retention_days: retention
            });
            feedback(enabled ? 'Visitor intake enabled. Share the church-specific welcome link.' : 'Public intake disabled. Existing records remain available to authorised church staff. New contact capture remains blocked if the daily retention heartbeat is stale.', 'success');
            await loadAdmin();
        } catch (e) {
            feedback(e?.message || 'Could not save intake settings.', 'error');
        } finally { button.disabled = false; }
    }

    async function createVisitor(event) {
        event.preventDefault();
        const button = el('visitor-staff-submit');
        button.disabled = true;
        try {
            const name = el('visitor-staff-name').value.trim();
            const phone = el('visitor-staff-phone').value.trim();
            const email = el('visitor-staff-email').value.trim().toLowerCase();
            const preference = el('visitor-staff-preference').value;
            if (!el('visitor-staff-consent').checked) throw new Error('Confirm the visitor explicitly requested follow-up.');
            if (!intakeSettings?.consent_version) throw new Error('Save the church consent and retention settings first.');
            if (!email && !phone) throw new Error('Enter at least one contact method requested by the visitor.');
            if (preference === 'phone' && !phone) throw new Error('Enter a phone number or select email.');
            if (preference === 'email' && !email) throw new Error('Enter an email address or select phone.');
            await rpc('create_church_visitor', {
                ...(legacyVisitorPrimaryMode ? {} : { p_church_id: churchId }),
                p_display_name: name,
                p_email: email || null,
                p_phone: phone || null,
                p_preferred_contact_method: preference,
                p_capture_source: 'staff_assisted',
                p_consent_version: intakeSettings.consent_version,
                p_consent_confirmed: true,
                p_event_id: null
            });
            event.target.reset();
            el('visitor-staff-preference').value = 'phone';
            feedback('Visitor saved. Assign a follow-up worker from the register.', 'success');
            await loadAdmin();
        } catch (e) {
            feedback(e?.message || 'Could not save visitor.', 'error');
        } finally { button.disabled = false; }
    }

    async function loadServices() {
        const select = el('visitor-service-session');
        const from = new Date(Date.now() - 30 * 86400000).toISOString();
        const to = new Date(Date.now() + 90 * 86400000).toISOString();
        const rows = await rpc('attendance_list_sessions', {
            p_church_id: churchId, p_from: from, p_to: to
        });
        services = (Array.isArray(rows) ? rows : []).filter(row =>
            row.session_type === 'church_service' && !row.group_id && row.status !== 'cancelled'
        );
        select.innerHTML = '<option value="">Choose a service session</option>' + services.map(row => {
            const id = row.session_id || row.id;
            return '<option value="' + esc(id) + '">' + esc(row.title || 'Church service') +
                ' · ' + esc(dateText(row.starts_at)) + '</option>';
        }).join('');
    }

    function renderRegister() {
        const root = el('visitor-register-list');
        if (!visitors.length) {
            root.innerHTML = '<div class="bm-visitor-empty">No consented visitor records yet. People who do not request follow-up remain anonymous in Attendance.</div>';
            updateStats();
            return;
        }

        const workerOptions = workers.length
            ? '<option value="">Choose a follow-up worker</option>' + workers.map(w =>
                '<option value="' + esc(w.profile_id) + '">' + esc(w.display_name) + ' · ' + esc(w.role) + '</option>'
            ).join('')
            : '<option value="">No eligible follow-up workers available</option>';
        const noWorkerHint = workers.length ? '' :
            '<p class="text-[10px] leading-4 text-amber-800">No eligible follow-up workers are available. Active, unblocked Pastors, Deacons and Ushers can be assigned directly by the Church Admin for visitor follow-up. Other roles must complete normal profile verification first.</p>';

        root.innerHTML = '<div class="bm-visitor-table-wrap"><table class="bm-visitor-table">' +
            '<thead><tr><th>Visitor</th><th>Contact</th><th>Visits</th><th>Follow-up assignment</th><th>Member link</th><th>Actions</th></tr></thead><tbody>' +
            visitors.map(v => {
                const selectedWorker = workers.find(w => w.profile_id === v.assigned_profile_id);
                const phone = v.phone ? '<a class="font-semibold text-blue-700 hover:underline" href="tel:' + esc(v.phone) + '">' + esc(v.phone) + '</a>' : '';
                const email = v.email ? '<a class="mt-1 block font-semibold text-blue-700 hover:underline" href="mailto:' + esc(v.email) + '">' + esc(v.email) + '</a>' : '';
                const currentWorker = selectedWorker ? '<span class="block text-[10px] text-slate-500">Assigned to ' + esc(selectedWorker.display_name) + '</span>' : '<span class="block text-[10px] text-slate-500">Not assigned</span>';
                return '<tr><td><strong class="block text-slate-900">' + esc(v.display_name) + '</strong>' +
                    '<span class="mt-1 block text-[10px] text-slate-500">' + esc(String(v.capture_source || '').replace(/_/g, ' ')) +
                    ' · ' + esc(dateText(v.created_at, false)) + '</span></td>' +
                    '<td>' + (phone || email ? phone + email : '<span class="text-slate-400">No contact</span>') + '</td>' +
                    '<td><strong>' + Number(v.visit_count || 0) + '</strong><span class="mt-1 block text-[10px] text-slate-500">Last: ' + esc(dateText(v.last_visit_at, false)) + '</span></td>' +
                    '<td><form class="space-y-2" data-assign-visitor="' + esc(v.visitor_id) + '">' +
                    '<select class="bm-visitor-input" name="workerId" required' + (workers.length ? '' : ' disabled') + '>' +
                    workerOptions.replace('value="' + esc(v.assigned_profile_id || '') + '"', 'value="' + esc(v.assigned_profile_id || '') + '" selected') +
                    '</select><input class="bm-visitor-input" name="dueAt" type="datetime-local" aria-label="Follow-up due date">' +
                    '<button class="bm-visitor-secondary w-full" type="submit"' + (workers.length ? '' : ' disabled title="No eligible follow-up workers are available"') + '>' + (v.assignment_status === 'active' ? 'Reassign / update due date' : 'Assign follow-up') + '</button>' +
                    noWorkerHint + currentWorker + '</form></td>' +
                    '<td>' + (v.linked_profile_id
                        ? '<span class="bm-visitor-pill bg-emerald-50 text-emerald-800">Linked</span><span class="mt-1 block text-[10px] text-slate-600">' + esc(v.linked_profile_name || 'Verified member') + '</span>'
                        : '<details class="min-w-[190px]"><summary class="cursor-pointer text-xs font-bold text-blue-700">Link to verified member</summary>' +
                          (linkableMembers.length
                            ? '<form class="mt-2 space-y-2" data-link-visitor="' + esc(v.visitor_id) + '">' +
                              '<select class="bm-visitor-input" name="profileId" required><option value="">Choose member</option>' +
                              linkableMembers.map(member => '<option value="' + esc(member.profile_id) + '">' + esc(member.display_name) + ' · ' + esc(member.role) + '</option>').join('') +
                              '</select><input class="bm-visitor-input" name="reason" minlength="5" maxlength="250" required placeholder="How was identity confirmed?" aria-label="Identity confirmation reason">' +
                              '<button type="submit" class="bm-visitor-secondary w-full">Confirm member link</button></form>'
                            : '<p class="mt-2 text-[10px] leading-4 text-slate-500">No eligible unlinked verified members are available.</p>') +
                          '</details>') + '</td>' +
                    '<td><div class="bm-visitor-row-actions">' +
                    '<button type="button" class="bm-visitor-secondary" data-action="visit-other" data-visitor-id="' + esc(v.visitor_id) + '">Record visit</button>' +
                    '<button type="button" class="bm-visitor-secondary" data-action="visit-service" data-visitor-id="' + esc(v.visitor_id) + '"' + (services.length ? '' : ' disabled') + '>Service attendance</button>' +
                    '<button type="button" class="bm-visitor-secondary" data-action="withdraw" data-visitor-id="' + esc(v.visitor_id) + '">Withdraw consent</button>' +
                    '</div></td></tr>';
            }).join('') + '</tbody></table></div>';
        updateStats();
    }

    async function linkMemberSubmit(event) {
        const form = event.target.closest('form[data-link-visitor]');
        if (!form) return;
        event.preventDefault();
        const button = form.querySelector('button[type="submit"]');
        button.disabled = true;
        try {
            const profileId = form.elements.profileId.value;
            const reason = form.elements.reason.value.trim();
            if (!profileId) throw new Error('Choose an eligible verified member of this church.');
            if (reason.length < 5 || reason.length > 250) {
                throw new Error('Explain briefly how the member identity was confirmed (5–250 characters).');
            }
            if (!window.confirm('Link this visitor record to the selected verified member? This action is audited and does not create or change the member account.')) {
                return;
            }
            await rpc('link_church_visitor_to_member', {
                p_visitor_id: form.dataset.linkVisitor,
                p_profile_id: profileId,
                p_reason: reason
            });
            feedback('Visitor linked to the verified member. The original visitor and visit history is preserved.', 'success');
            await loadAdmin();
        } catch (e) {
            feedback(e?.message || 'Could not link the visitor to the member.', 'error');
        } finally {
            button.disabled = false;
        }
    }

    async function assignSubmit(event) {
        const form = event.target.closest('form[data-assign-visitor]');
        if (!form) return;
        event.preventDefault();
        const button = form.querySelector('button[type="submit"]');
        button.disabled = true;
        try {
            const workerId = form.elements.workerId.value;
            if (!workerId) throw new Error('Choose an active member of this church.');
            await rpc('assign_church_visitor', {
                p_visitor_id: form.dataset.assignVisitor,
                p_assigned_profile_id: workerId,
                p_due_at: toIso(form.elements.dueAt.value)
            });
            feedback('Visitor follow-up assignment saved.', 'success');
            await loadAdmin();
        } catch (e) {
            feedback(e?.message || 'Could not assign visitor follow-up.', 'error');
        } finally { button.disabled = false; }
    }

    async function adminClick(event) {
        const button = event.target.closest('button[data-action]');
        if (!button) return;
        const visitorId = button.dataset.visitorId;
        button.disabled = true;
        try {
            if (button.dataset.action === 'withdraw') {
                if (!confirm('Withdraw this visitor’s follow-up consent and clear their contact details?')) return;
                await rpc('withdraw_church_visitor_consent', { p_visitor_id: visitorId });
                feedback('Consent withdrawn. Contact details cleared and active assignments revoked.', 'success');
            } else if (button.dataset.action === 'visit-other') {
                await rpc('record_church_visitor_visit', {
                    p_visitor_id: visitorId, p_visit_type: 'other',
                    p_attendance_session_id: null, p_source_event_id: null,
                    p_visited_at: new Date().toISOString()
                });
                feedback('Return visit recorded.', 'success');
            } else if (button.dataset.action === 'visit-service') {
                const sessionId = el('visitor-service-session').value;
                if (!sessionId) throw new Error('Choose a service session first.');
                await rpc('record_church_visitor_visit', {
                    p_visitor_id: visitorId, p_visit_type: 'service',
                    p_attendance_session_id: sessionId, p_source_event_id: null,
                    p_visited_at: new Date().toISOString()
                });
                feedback('Service return visit recorded. Duplicate session visits are protected.', 'success');
            }
            await loadAdmin();
        } catch (e) {
            feedback(e?.message || 'Could not update visitor record.', 'error');
        } finally { button.disabled = false; }
    }

    async function loadAssigned() {
        const root = el('visitor-assigned-list');
        root.innerHTML = '<div class="bm-visitor-empty">Loading your assigned follow-ups…</div>';
        try {
            const rows = await rpc('get_my_assigned_church_visitors', { p_limit: 100, p_offset: 0 });
            assigned = Array.isArray(rows) ? rows : [];
            renderAssigned();
            feedback(assigned.length
                ? 'Only your active visitor assignments are shown.'
                : 'You have no active visitor follow-ups assigned at the moment.', 'success');
        } catch (e) {
            root.innerHTML = '<div class="bm-visitor-empty text-rose-700">Your assigned follow-ups could not be loaded.</div>';
            feedback(e?.message || 'Could not load assigned follow-ups.', 'error');
        }
    }

    function renderAssigned() {
        const root = el('visitor-assigned-list');
        if (!assigned.length) {
            root.innerHTML = '<div class="bm-visitor-empty">You have no active visitor follow-ups assigned to you. Unassigned members cannot browse the church visitor register.</div>';
            return;
        }
        root.innerHTML = assigned.map(v =>
            '<article class="bm-visitor-card p-5 sm:p-6"><div class="flex flex-wrap items-start justify-between gap-3">' +
            '<div><p class="bm-visitor-eyebrow">Your assigned visitor</p><h3 class="mt-1 text-lg font-extrabold text-slate-900">' + esc(v.display_name) + '</h3>' +
            '<p class="mt-1 text-xs text-slate-500">Visits: ' + Number(v.visit_count || 0) + ' · Last: ' + esc(dateText(v.last_visit_at, false)) + '</p></div>' +
            '<span class="bm-visitor-pill bg-blue-50 text-blue-800">Assigned to you</span></div>' +
            '<div class="mt-4 grid gap-2 sm:grid-cols-2">' +
            (v.phone ? '<a class="rounded-lg border border-slate-200 p-3 text-sm font-semibold text-blue-700" href="tel:' + esc(v.phone) + '">' + esc(v.phone) + '</a>' : '') +
            (v.email ? '<a class="rounded-lg border border-slate-200 p-3 text-sm font-semibold text-blue-700" href="mailto:' + esc(v.email) + '">' + esc(v.email) + '</a>' : '') + '</div>' +
            '<form class="mt-5 grid gap-3 rounded-xl border border-slate-200 bg-slate-50 p-4 sm:grid-cols-2" data-followup-form="' + esc(v.assignment_id) + '">' +
            '<div><label class="bm-visitor-label">Action</label><select name="action" class="bm-visitor-input" required>' +
            '<option value="contact_attempted">Contact attempt</option><option value="contacted">Contact completed</option>' +
            '<option value="follow_up_scheduled">Schedule follow-up</option><option value="meeting_scheduled">Meeting scheduled</option>' +
            '<option value="completed">Complete follow-up</option><option value="declined">Visitor declined further contact</option></select></div>' +
            '<div><label class="bm-visitor-label">Contact method</label><select name="contactMethod" class="bm-visitor-input"><option value="">Not applicable</option><option value="phone">Phone</option><option value="email">Email</option><option value="in_person">In person</option><option value="message">Message</option><option value="other">Other</option></select></div>' +
            '<div><label class="bm-visitor-label">Outcome</label><select name="outcome" class="bm-visitor-input"><option value="">Choose outcome</option>' +
            '<option value="attempted_no_answer">Attempted; no answer</option><option value="invalid_contact">Invalid contact</option><option value="follow_up_required">Follow-up required</option>' +
            '<option value="contacted">Contacted</option><option value="meeting_scheduled">Meeting scheduled</option><option value="not_interested">Not interested</option><option value="completed">Completed</option><option value="declined">Declined</option></select></div>' +
            '<div><label class="bm-visitor-label">Next follow-up</label><input name="nextFollowup" class="bm-visitor-input" type="datetime-local"></div>' +
            '<div class="sm:col-span-2"><label class="bm-visitor-label">Short operational note (max 500 characters)</label><textarea name="note" class="bm-visitor-input" rows="2" maxlength="500" placeholder="No counselling or sensitive case details."></textarea></div>' +
            '<div class="sm:col-span-2 flex flex-wrap items-center justify-between gap-2"><span class="text-[10px] leading-4 text-slate-500">Activity is recorded with your account and timestamp.</span><button type="submit" class="bm-visitor-primary">Save follow-up</button></div></form>' +
            '<div class="mt-3 flex justify-end"><button type="button" class="bm-visitor-secondary" data-action="worker-withdraw" data-visitor-id="' + esc(v.visitor_id) + '">Process consent withdrawal</button></div></article>'
        ).join('');
    }

    async function workerSubmit(event) {
        const form = event.target.closest('form[data-followup-form]');
        if (!form) return;
        event.preventDefault();
        const button = form.querySelector('button[type="submit"]');
        button.disabled = true;
        try {
            await rpc('record_my_church_visitor_followup', {
                p_assignment_id: form.dataset.followupForm,
                p_action: form.elements.action.value,
                p_next_follow_up_at: toIso(form.elements.nextFollowup.value),
                p_contact_method: form.elements.contactMethod.value || null,
                p_outcome: form.elements.outcome.value || null,
                p_operational_note: form.elements.note.value.trim() || null
            });
            feedback('Follow-up activity saved.', 'success');
            await loadAssigned();
        } catch (e) {
            feedback(e?.message || 'Could not save follow-up activity.', 'error');
        } finally { button.disabled = false; }
    }

    async function workerClick(event) {
        const button = event.target.closest('button[data-action="worker-withdraw"]');
        if (!button) return;
        button.disabled = true;
        try {
            if (!confirm('Process this visitor’s request to stop follow-up and clear contact details?')) return;
            await rpc('withdraw_church_visitor_consent', { p_visitor_id: button.dataset.visitorId });
            feedback('Consent withdrawal processed and follow-up assignment revoked.', 'success');
            await loadAssigned();
        } catch (e) {
            feedback(e?.message || 'Could not process consent withdrawal.', 'error');
        } finally { button.disabled = false; }
    }

    async function copyLink() {
        const input = el('visitor-public-link');
        if (!input?.value) return;
        try {
            await navigator.clipboard.writeText(input.value);
            feedback('Church welcome link copied.', 'success');
        } catch (_) {
            input.focus();
            input.select();
            feedback('Select and copy the church welcome link.', 'info');
        }
    }

    function updateStats() {
        const due = visitors.filter(v => v.assignment_status === 'active' && v.next_follow_up_at &&
            new Date(v.next_follow_up_at).getTime() <= Date.now()).length;
        el('visitor-stat-total').textContent = String(visitors.length);
        el('visitor-stat-due').textContent = String(due);
        el('visitor-stat-visits').textContent = String(visitors.reduce((sum, v) => sum + Number(v.visit_count || 0), 0));
    }

    document.addEventListener('DOMContentLoaded', init);
})();
