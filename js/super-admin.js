/**
 * Super Admin Panel Script (`js/super-admin.js`)
 * Handles authentication checks for super_admin role, fetches profiles & churches,
 * allows role updates, trial extensions, account deletion, and live searching.
 */

function escapeHTML(str) {
    if (!str) return '';
    return str.toString().replace(/[&<>'"]/g, 
        tag => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', "'": '&#39;', '"': '&quot;' }[tag] || tag)
    );
}

let currentUserProfile = null;
let allUsersData = [];
let allChurchesMap = {}; // Maps church_id -> { name, trial_ends_at }
let platformAnnouncementsCache = [];

function setSuperAdminAccessState(state, label) {
    const badge = document.getElementById('super-admin-badge');
    if (!badge) return;
    badge.dataset.state = state;
    badge.textContent = label;
}

async function logoutSuperAdmin(event) {
    if (event) event.preventDefault();
    const button = event?.currentTarget || document.getElementById('super-admin-logout-button');
    if (button) button.disabled = true;

    try {
        const client = window.sbClient || window.supabaseClient;
        if (!client?.auth) throw new Error('The sign-in service is unavailable.');
        const { error } = await client.auth.signOut();
        if (error) throw error;
        window.location.replace('login.html');
    } catch (error) {
        console.error('Super Admin sign-out failed:', error);
        showNotification(error?.message || 'Unable to log out. Please try again.', 'error');
        if (button) button.disabled = false;
    }
}


async function initSuperAdmin() {
    setSuperAdminAccessState("checking", "Verifying Super Admin access…");
    console.log("Initializing Super Admin Control Center...");

    // Wait for Supabase client initialization
    let attempts = 0;
    while (!window.sbClient && attempts < 20) {
        await new Promise(r => setTimeout(r, 200));
        attempts++;
    }

    if (!window.sbClient) {
        setSuperAdminAccessState("error", "Backend connection unavailable");
        console.error("Supabase client engine initialization timed out.");
        alert("Failed to connect to Supabase backend configuration.");
        window.location.replace('login.html');
        return;
    }

    // Require an authenticated session first.
    const { data: { session }, error: sessionError } = await window.sbClient.auth.getSession();
    if (sessionError || !session?.user) {
        setSuperAdminAccessState("error", "Sign-in required");
        console.warn("Unauthorized access or invalid session. Redirecting to login.");
        window.location.replace('login.html');
        return;
    }

    const user = session.user;

    // Platform-wide authority is determined only by the private database allowlist.
    const { data: platformAdmin, error: platformAdminError } =
        await window.sbClient.rpc('is_super_admin');
    if (platformAdminError || platformAdmin !== true) {
        setSuperAdminAccessState("error", "Access not verified");
        console.warn("Platform Admin allowlist check failed. Redirecting.", platformAdminError);
        window.location.replace('login.html');
        return;
    }

    // The Foundation requires the allowlisted account to have its canonical profile.
    const { data: profile, error: profileError } = await window.sbClient
        .from('profiles')
        .select('id,email,role,church_id,full_name')
        .eq('id', user.id)
        .maybeSingle();

    if (profileError || !profile || profile.role !== 'super_admin') {
        setSuperAdminAccessState("error", "Profile setup required");
        console.error("Platform Admin profile is missing or not provisioned with the canonical role.", profileError);
        alert("Your Platform Admin identity is allowlisted, but its profile is not correctly provisioned. Contact the system administrator.");
        window.location.replace('login.html');
        return;
    }

    currentUserProfile = profile;
    setSuperAdminAccessState('verified', 'Super Admin Verified');
    console.log("Platform Admin verified by database allowlist.");
    // If verified as super_admin, load all users and churches
    await loadAllUsersAndChurches();
    await loadPendingChurches();
    await loadPendingOrganizationAffiliations();
    await loadViolationReports();
    populateChurchDropdowns();
    await populateEventPesapalChurchDropdown();
    initializeBroadcastScheduleFields();
    await loadPlatformAnnouncements();
    await loadPlatformAnnouncementAudit();
    await loadSuperAdminRoleAudit();
    await loadSuperAdminVerificationAudit();
    await loadSuperAdminModerationAudit();
    await loadSignupAttributionSummary();

    // Wire up search input filter
    const searchInput = document.getElementById('user-search-input');
    if (searchInput) {
        searchInput.addEventListener('input', (e) => {
            filterAndRenderUsers(e.target.value);
        });
    }
}

function toggleChurchSelect(value) {
    const container = document.getElementById('broadcast-church-container');
    if (container) {
        if (value === 'church') {
            container.classList.remove('hidden');
        } else {
            container.classList.add('hidden');
        }
    }
}

function populateChurchDropdowns() {
    const select = document.getElementById('broadcast-church-id');
    if (!select) return;
    select.innerHTML = '<option value="">Select Church...</option>';
    for (const [id, data] of Object.entries(allChurchesMap)) {
        select.innerHTML += `<option value="${escapeHTML(id)}">${escapeHTML(data.name)}</option>`;
    }
}

async function populateEventPesapalChurchDropdown() {
    const select = document.getElementById('event-pesapal-church-select');
    if (!select) return;

    const previous = select.value;
    const churches = Object.entries(allChurchesMap)
        .sort((left, right) => String(left[1]?.name || '').localeCompare(String(right[1]?.name || '')));

    select.innerHTML = '<option value="">Select a church…</option>' + churches.map(([id, church]) =>
        `<option value="${escapeHTML(id)}">${escapeHTML(church?.name || 'Church')}</option>`
    ).join('');

    select.disabled = churches.length === 0;
    if (previous && allChurchesMap[previous]) select.value = previous;
    else if (churches.length) select.value = churches[0][0];

    if (select.dataset.currencyBound !== 'true') {
        select.addEventListener('change', loadEventPesapalCurrencyCapabilities);
        select.dataset.currencyBound = 'true';
    }

    await loadEventPesapalCurrencyCapabilities();
}

async function loadEventPesapalCurrencyCapabilities() {
    const select = document.getElementById('event-pesapal-church-select');
    const status = document.getElementById('event-pesapal-currency-status');
    const container = document.getElementById('event-pesapal-currency-list');
    if (!select || !container) return;

    const churchId = select.value;
    if (!churchId) {
        if (status) status.textContent = 'Select a church to review its currency capabilities.';
        container.innerHTML = '<p class="rounded-xl border border-slate-200 p-4 text-sm text-slate-500">No church selected.</p>';
        return;
    }

    if (status) status.textContent = 'Loading Accounting-enabled currencies and verified merchant capabilities…';
    container.innerHTML = '<p class="rounded-xl border border-slate-200 p-4 text-sm text-slate-500">Loading currency capabilities…</p>';

    try {
        const { data, error } = await window.sbClient.rpc(
            'super_admin_list_church_pesapal_currency_capabilities',
            { p_church_id: churchId }
        );
        if (error) throw error;

        const rows = Array.isArray(data) ? data : [];
        if (status) status.textContent = rows.length
            ? 'Only currencies enabled in this church’s Accounting settings are listed. Online checkout also requires a verified merchant capability and a current approved Accounting/FX setup.'
            : 'This church has no currently supported currencies enabled in Accounting. Enable the required currency there before configuring its Pesapal merchant capability.';

        if (!rows.length) {
            container.innerHTML = '<p class="rounded-xl border border-slate-200 p-4 text-sm text-slate-500">No Accounting-enabled event currencies are available for this church.</p>';
            return;
        }

        container.innerHTML = '<table class="min-w-full divide-y divide-slate-200 text-sm">' +
            '<thead class="bg-slate-50"><tr>' +
            '<th class="px-3 py-3 text-left text-xs font-bold uppercase text-slate-500">Currency</th>' +
            '<th class="px-3 py-3 text-left text-xs font-bold uppercase text-slate-500">Accounting</th>' +
            '<th class="px-3 py-3 text-left text-xs font-bold uppercase text-slate-500">Church Pesapal</th>' +
            '<th class="px-3 py-3 text-left text-xs font-bold uppercase text-slate-500">Verification record</th>' +
            '<th class="px-3 py-3 text-right text-xs font-bold uppercase text-slate-500">Action</th>' +
            '</tr></thead><tbody class="divide-y divide-slate-100">' +
            rows.map(row => {
                const code = String(row.currency_code || '').toUpperCase();
                const validCode = /^[A-Z]{3}$/.test(code);
                const enabled = row.pesapal_enabled === true;
                const stateClass = enabled ? 'bg-emerald-50 text-emerald-700' : 'bg-amber-50 text-amber-800';
                const stateLabel = enabled ? 'Verified for online checkout' : 'Not verified';
                const reason = row.change_reason ? String(row.change_reason) : '';
                const evidence = row.evidence_reference ? String(row.evidence_reference) : '';
                return '<tr class="align-top">' +
                    '<td class="px-3 py-3"><span class="font-bold text-slate-900">' + escapeHTML(code) + '</span>' +
                    '<span class="block text-xs text-slate-500">' + escapeHTML(row.currency_name || '') + '</span>' +
                    '<span class="block text-[11px] text-slate-400">ISO precision: ' + Number(row.minor_unit_exponent) + ' decimal place(s)</span></td>' +
                    '<td class="px-3 py-3 text-xs font-semibold text-emerald-700">Enabled</td>' +
                    '<td class="px-3 py-3"><span class="inline-flex rounded-full px-2.5 py-1 text-[10px] font-bold ' + stateClass + '">' + stateLabel + '</span>' +
                    (row.verified_at ? '<span class="mt-1 block text-[10px] text-slate-500">Verified: ' + escapeHTML(formatSuperAdminDateTime(row.verified_at)) + '</span>' : '') +
                    '</td>' +
                    '<td class="px-3 py-3 text-xs text-slate-600">' +
                    (evidence ? '<span class="block break-all font-semibold">' + escapeHTML(evidence) + '</span>' : '<span class="block text-slate-400">No confirmation reference</span>') +
                    (reason ? '<span class="mt-1 block max-w-xs">' + escapeHTML(reason) + '</span>' : '') +
                    '</td>' +
                    '<td class="px-3 py-3 text-right">' +
                    (validCode
                        ? '<button type="button" onclick="setEventPesapalCurrencyCapability(\'' + escapeHTML(code) + '\',' + (enabled ? 'false' : 'true') + ')" class="rounded-lg border px-3 py-2 text-xs font-bold ' +
                          (enabled ? 'border-rose-200 bg-rose-50 text-rose-700 hover:bg-rose-100' : 'border-indigo-200 bg-indigo-50 text-indigo-700 hover:bg-indigo-100') + '">' +
                          (enabled ? 'Disable online' : 'Verify & enable') + '</button>'
                        : '<span class="text-xs text-rose-600">Invalid code</span>') +
                    '</td></tr>';
            }).join('') +
            '</tbody></table>';
    } catch (error) {
        console.error('Church event Pesapal currency capabilities could not load:', error);
        if (status) status.textContent = 'The currency capability register could not be loaded.';
        container.innerHTML = '<p class="rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-700">' +
            escapeHTML(error?.message || 'Could not load the currency capability register.') + '</p>';
    }
}

async function setEventPesapalCurrencyCapability(currencyCode, enabled) {
    const select = document.getElementById('event-pesapal-church-select');
    const churchId = select?.value || '';
    const code = String(currencyCode || '').trim().toUpperCase();
    if (!churchId || !/^[A-Z]{3}$/.test(code)) {
        showNotification('Select a church and a valid ISO currency.', 'error');
        return;
    }

    let evidenceReference = null;
    if (enabled === true) {
        evidenceReference = prompt(
            'Enter the exact written Pesapal confirmation reference recorded in an Evidence accepted conversation for this same church and currency (3–300 characters). Do not enter credentials.',
            ''
        );
        if (evidenceReference === null) return;
        evidenceReference = evidenceReference.trim();
        if (evidenceReference.length < 3 || evidenceReference.length > 300) {
            showNotification('A confirmation reference between 3 and 300 characters is required.', 'error');
            return;
        }
    } else if (!confirm('Disable online Pesapal checkout in ' + code + ' for this church? Existing ticket prices and payment records will not be changed.')) {
        return;
    }

    const reason = prompt(
        enabled === true
            ? 'Explain what provider confirmation was received (10–500 characters).'
            : 'Why is this currency capability being disabled? (10–500 characters)',
        ''
    );
    if (reason === null) return;
    if (reason.trim().length < 10 || reason.trim().length > 500) {
        showNotification('A reason between 10 and 500 characters is required.', 'error');
        return;
    }

    try {
        const { data, error } = await window.sbClient.rpc(
            'super_admin_set_church_pesapal_currency_capability',
            {
                p_church_id: churchId,
                p_currency_code: code,
                p_is_enabled: enabled === true,
                p_evidence_reference: evidenceReference,
                p_reason: reason.trim()
            }
        );
        if (error) throw error;
        if (data?.audit_recorded !== true) throw new Error('The currency decision was not confirmed as audited.');
        showNotification(
            enabled === true
                ? code + ' online event-ticket checkout enabled for this church merchant.'
                : code + ' online event-ticket checkout disabled for this church merchant.',
            'success'
        );
        await loadEventPesapalCurrencyCapabilities();
    } catch (error) {
        showNotification('Could not update the church Pesapal currency capability: ' + (error?.message || 'Please try again.'), 'error');
        await loadEventPesapalCurrencyCapabilities();
    }
}

function formatBroadcastLocalDateTime(date) {
    const localDate = new Date(date.getTime() - date.getTimezoneOffset() * 60000);
    return localDate.toISOString().slice(0, 16);
}

function initializeBroadcastScheduleFields() {
    const startInput = document.getElementById('broadcast-starts-at');
    const expiryInput = document.getElementById('broadcast-expires-at');
    if (!startInput || !expiryInput) return;
    const currentLocal = formatBroadcastLocalDateTime(new Date());
    startInput.min = currentLocal;
    if (!startInput.value) startInput.value = currentLocal;
    expiryInput.min = startInput.value;
    if (startInput.dataset.rangeBound !== 'true') {
        startInput.addEventListener('change', () => {
            expiryInput.min = startInput.value;
            if (expiryInput.value && expiryInput.value <= startInput.value) expiryInput.value = '';
        });
        startInput.dataset.rangeBound = 'true';
    }
}

function getBroadcastSchedule() {
    const startValue = document.getElementById('broadcast-starts-at')?.value || '';
    const expiryValue = document.getElementById('broadcast-expires-at')?.value || '';
    if (!startValue || !expiryValue) throw new Error('Choose both the announcement start and expiry date/time.');
    const startsAt = new Date(startValue);
    const expiresAt = new Date(expiryValue);
    if (!Number.isFinite(startsAt.getTime()) || !Number.isFinite(expiresAt.getTime())) {
        throw new Error('Enter valid announcement dates.');
    }
    if (expiresAt.getTime() <= startsAt.getTime()) {
        throw new Error('The expiry date and time must be after the start date and time.');
    }
    if (expiresAt.getTime() <= Date.now()) {
        throw new Error('The expiry date and time must still be in the future.');
    }
    return { starts_at: startsAt.toISOString(), expires_at: expiresAt.toISOString() };
}

async function handleSendBroadcast(event) {
    event.preventDefault();
    const announcementId = document.getElementById('broadcast-announcement-id')?.value || '';
    const targetType = document.getElementById('broadcast-target-type').value;
    const selectedTargetId = document.getElementById('broadcast-church-id').value || null;
    const title = document.getElementById('broadcast-title').value.trim();
    const content = document.getElementById('broadcast-content').value.trim();
    const pinned = document.getElementById('broadcast-pinned')?.checked === true;

    let schedule;
    try {
        schedule = getBroadcastSchedule();
    } catch (scheduleError) {
        showNotification(scheduleError.message, 'error');
        return;
    }

    if (title.length < 2 || title.length > 160 || !content || content.length > 10000) {
        showNotification('Enter a title (2–160 characters) and message (up to 10,000 characters).', 'error');
        return;
    }
    if (targetType === 'church' && !selectedTargetId) {
        showNotification('Choose an approved church for this announcement.', 'error');
        return;
    }

    let reason = '';
    if (announcementId) {
        reason = prompt('Why are you changing this platform announcement? (10–500 characters)', '');
        if (reason === null) return;
        reason = reason.trim();
        if (reason.length < 10 || reason.length > 500) {
            showNotification('The change reason must contain 10 to 500 characters.', 'error');
            return;
        }
    }

    const submitButton = document.getElementById('send-broadcast-btn');
    if (submitButton) {
        submitButton.disabled = true;
        submitButton.innerHTML = '<i class="fas fa-spinner fa-spin"></i> Saving…';
    }

    try {
        await window.BMCommunityModeration.review('announcement', {
            title,
            content
        });
        let error = null;
        if (announcementId) {
            ({ error } = await window.sbClient.rpc('super_admin_update_platform_announcement', {
                p_announcement_id: announcementId,
                p_title: title,
                p_content: content,
                p_target_type: targetType,
                p_target_id: targetType === 'church' ? selectedTargetId : null,
                p_starts_at: schedule.starts_at,
                p_expires_at: schedule.expires_at,
                p_pinned: pinned,
                p_reason: reason
            }));
        } else {
            const { error: createError } = await window.sbClient.rpc('super_admin_create_platform_announcement', {
                p_title: title,
                p_content: content,
                p_target_type: targetType,
                p_target_id: targetType === 'church' ? selectedTargetId : null,
                p_starts_at: schedule.starts_at,
                p_expires_at: schedule.expires_at,
                p_pinned: pinned
            });
            error = createError;
        }
        if (error) throw error;

        showNotification(
            announcementId ? 'Platform announcement updated and recorded in the audit history.' :
                'Platform announcement published/scheduled. It will appear in the recipient Feed during its active date range.',
            'success'
        );
        resetBroadcastEditor();
        await Promise.all([loadPlatformAnnouncements(), loadPlatformAnnouncementAudit()]);
    } catch (err) {
        showNotification('Failed to save platform announcement: ' + (err?.message || 'Please try again.'), 'error');
    } finally {
        if (submitButton) submitButton.disabled = false;
        if (!document.getElementById('broadcast-announcement-id')?.value && submitButton) {
            submitButton.innerHTML = '<i class="fas fa-paper-plane"></i> Publish / Schedule Announcement';
        }
    }
}

function formatSuperAdminDateTime(value) {
    if (!value) return '—';
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return 'Date unavailable';
    return date.toLocaleString('en-UG', {
        timeZone: 'Africa/Kampala',
        dateStyle: 'medium',
        timeStyle: 'short'
    });
}

function getPlatformAnnouncementStatus(row) {
    const now = Date.now();
    const starts = new Date(row.starts_at || row.created_at).getTime();
    const expires = row.expires_at ? new Date(row.expires_at).getTime() : Infinity;
    if (!Number.isFinite(starts) || expires <= now) return 'Expired';
    return starts > now ? 'Scheduled' : 'Active';
}

function platformAudienceLabel(row) {
    if (row.target_type === 'admins') return 'Administrators only';
    if (row.target_type === 'church') return row.target_church_name || allChurchesMap[row.target_id]?.name || 'Selected church';
    return 'All registered members';
}

function resetBroadcastEditor() {
    const form = document.getElementById('broadcast-form');
    form?.reset();
    const idInput = document.getElementById('broadcast-announcement-id');
    if (idInput) idInput.value = '';
    toggleChurchSelect('all');
    const button = document.getElementById('send-broadcast-btn');
    if (button) button.innerHTML = '<i class="fas fa-paper-plane"></i> Publish / Schedule Announcement';
    document.getElementById('broadcast-cancel-edit')?.classList.add('hidden');
    initializeBroadcastScheduleFields();
}

function editPlatformAnnouncement(announcementId) {
    const row = platformAnnouncementsCache.find(item => item.announcement_id === announcementId);
    if (!row) {
        showNotification('This announcement is no longer in the current list. Refresh and try again.', 'error');
        return;
    }
    const idInput = document.getElementById('broadcast-announcement-id');
    if (idInput) idInput.value = row.announcement_id;
    document.getElementById('broadcast-title').value = row.title || '';
    document.getElementById('broadcast-content').value = row.content || '';
    document.getElementById('broadcast-target-type').value = row.target_type || 'all';
    document.getElementById('broadcast-church-id').value = row.target_id || '';
    document.getElementById('broadcast-pinned').checked = row.pinned === true;
    document.getElementById('broadcast-starts-at').value = row.starts_at
        ? formatBroadcastLocalDateTime(new Date(row.starts_at)) : '';
    document.getElementById('broadcast-expires-at').value = row.expires_at
        ? formatBroadcastLocalDateTime(new Date(row.expires_at)) : '';
    toggleChurchSelect(row.target_type);
    const submit = document.getElementById('send-broadcast-btn');
    if (submit) submit.innerHTML = '<i class="fas fa-save"></i> Save Announcement Changes';
    document.getElementById('broadcast-cancel-edit')?.classList.remove('hidden');
    document.getElementById('super-admin-announcements-section')?.scrollIntoView({ behavior: 'smooth', block: 'start' });
    document.getElementById('broadcast-title')?.focus();
}

async function loadPlatformAnnouncements() {
    const tbody = document.getElementById('platform-announcements-tbody');
    if (!tbody) return;
    tbody.innerHTML = '<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-slate-500"><i class="fas fa-spinner fa-spin mr-2"></i>Loading announcements…</td></tr>';
    try {
        const { data, error } = await window.sbClient.rpc('super_admin_list_platform_announcements', { p_limit: 100 });
        if (error) throw error;
        platformAnnouncementsCache = Array.isArray(data) ? data : [];
        if (!platformAnnouncementsCache.length) {
            tbody.innerHTML = '<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-slate-500">No platform announcements have been created.</td></tr>';
            return;
        }
        tbody.innerHTML = platformAnnouncementsCache.map(row => {
            const status = getPlatformAnnouncementStatus(row);
            const statusClass = status === 'Active' ? 'bg-emerald-50 text-emerald-700'
                : status === 'Scheduled' ? 'bg-blue-50 text-blue-700'
                    : 'bg-slate-100 text-slate-500';
            const expiry = formatSuperAdminDateTime(row.expires_at);
            const canExpire = status !== 'Expired';
            return `
                <tr class="align-top hover:bg-slate-50">
                    <td class="px-4 py-3">
                        <div class="flex flex-wrap items-center gap-2">
                            <span class="text-sm font-bold text-slate-900">${escapeHTML(row.title || 'Untitled')}</span>
                            ${row.pinned ? '<span class="rounded-full bg-amber-50 px-2 py-0.5 text-[10px] font-bold text-amber-700">Pinned</span>' : ''}
                        </div>
                        <p class="mt-1 max-w-md text-xs text-slate-500">${escapeHTML(String(row.content || '').slice(0, 140))}${String(row.content || '').length > 140 ? '…' : ''}</p>
                    </td>
                    <td class="px-4 py-3 text-xs font-semibold text-slate-600">${escapeHTML(platformAudienceLabel(row))}</td>
                    <td class="px-4 py-3">
                        <span class="inline-flex rounded-full px-2.5 py-1 text-[10px] font-extrabold ${statusClass}">${status}</span>
                        <p class="mt-1 text-[10px] text-slate-500">From: ${escapeHTML(formatSuperAdminDateTime(row.starts_at))}</p>
                        <p class="text-[10px] text-slate-500">Until: ${escapeHTML(expiry)}</p>
                    </td>
                    <td class="px-4 py-3">
                        <div class="flex flex-wrap justify-end gap-1.5">
                            <button type="button" onclick="editPlatformAnnouncement('${escapeHTML(row.announcement_id)}')" class="rounded-lg border border-blue-200 bg-blue-50 px-2.5 py-1.5 text-[11px] font-bold text-blue-700 hover:bg-blue-100">Edit</button>
                            <button type="button" ${canExpire ? '' : 'disabled'} onclick="expirePlatformAnnouncement('${escapeHTML(row.announcement_id)}')" class="rounded-lg border border-amber-200 bg-amber-50 px-2.5 py-1.5 text-[11px] font-bold text-amber-700 hover:bg-amber-100 disabled:opacity-40">Expire now</button>
                            <button type="button" onclick="deletePlatformAnnouncement('${escapeHTML(row.announcement_id)}')" class="rounded-lg border border-rose-200 bg-rose-50 px-2.5 py-1.5 text-[11px] font-bold text-rose-700 hover:bg-rose-100">Delete</button>
                        </div>
                    </td>
                </tr>`;
        }).join('');
    } catch (error) {
        console.error('Platform announcement management could not load:', error);
        tbody.innerHTML = `<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-rose-600">${escapeHTML(error?.message || 'Could not load platform announcements.')}</td></tr>`;
    }
}

async function expirePlatformAnnouncement(announcementId) {
    const reason = prompt('Why should this platform announcement expire now? (10–500 characters)', '');
    if (reason === null) return;
    if (reason.trim().length < 10 || reason.trim().length > 500) {
        showNotification('The expiry reason must contain 10 to 500 characters.', 'error');
        return;
    }
    try {
        const { error } = await window.sbClient.rpc('super_admin_expire_platform_announcement', {
            p_announcement_id: announcementId,
            p_reason: reason.trim()
        });
        if (error) throw error;
        showNotification('Announcement expired. It will no longer appear in recipient feeds.', 'success');
        await Promise.all([loadPlatformAnnouncements(), loadPlatformAnnouncementAudit()]);
    } catch (error) {
        showNotification('Could not expire announcement: ' + (error?.message || 'Please try again.'), 'error');
    }
}

async function deletePlatformAnnouncement(announcementId) {
    const reason = prompt('Why should this platform announcement be permanently deleted? The action will be retained in the audit log. (10–500 characters)', '');
    if (reason === null) return;
    if (reason.trim().length < 10 || reason.trim().length > 500) {
        showNotification('The deletion reason must contain 10 to 500 characters.', 'error');
        return;
    }
    if (!confirm('Delete this platform announcement permanently? The audit record will remain.')) return;
    try {
        const { error } = await window.sbClient.rpc('super_admin_delete_platform_announcement', {
            p_announcement_id: announcementId,
            p_reason: reason.trim()
        });
        if (error) throw error;
        if (document.getElementById('broadcast-announcement-id')?.value === announcementId) resetBroadcastEditor();
        showNotification('Platform announcement deleted and audited.', 'success');
        await Promise.all([loadPlatformAnnouncements(), loadPlatformAnnouncementAudit()]);
    } catch (error) {
        showNotification('Could not delete announcement: ' + (error?.message || 'Please try again.'), 'error');
    }
}

async function loadPlatformAnnouncementAudit() {
    const tbody = document.getElementById('platform-announcement-audit-tbody');
    if (!tbody) return;
    try {
        const { data, error } = await window.sbClient.rpc('super_admin_list_platform_announcement_audit', { p_limit: 100 });
        if (error) throw error;
        if (!Array.isArray(data) || !data.length) {
            tbody.innerHTML = '<tr><td colspan="3" class="px-4 py-8 text-center text-sm text-slate-500">No platform announcement changes recorded yet.</td></tr>';
            return;
        }
        tbody.innerHTML = data.map(row => `
            <tr class="align-top hover:bg-slate-50">
                <td class="px-4 py-3">
                    <span class="block text-xs font-bold uppercase text-slate-700">${escapeHTML(row.action)}</span>
                    <span class="mt-1 block text-[10px] text-slate-500">${escapeHTML(formatSuperAdminDateTime(row.created_at))}</span>
                </td>
                <td class="px-4 py-3">
                    <span class="block text-xs font-bold text-slate-900">${escapeHTML(row.announcement_title || 'Announcement')}</span>
                    <span class="mt-1 block text-[10px] text-slate-500">${escapeHTML(row.actor_name || 'Super Admin')}</span>
                </td>
                <td class="px-4 py-3 text-xs text-slate-600">${escapeHTML(row.reason || '—')}</td>
            </tr>`).join('');
    } catch (error) {
        tbody.innerHTML = `<tr><td colspan="3" class="px-4 py-8 text-center text-sm text-rose-600">${escapeHTML(error?.message || 'Could not load announcement audit.')}</td></tr>`;
    }
}

async function loadSuperAdminModerationAudit() {
    const tbody = document.getElementById('super-admin-moderation-audit-tbody');
    if (!tbody) return;
    try {
        const { data, error } = await window.sbClient.rpc(
            'super_admin_list_moderation_audit_log',
            { p_limit: 100 }
        );
        if (error) throw error;
        if (!Array.isArray(data) || !data.length) {
            tbody.innerHTML = '<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-slate-500">No moderation actions have been recorded yet.</td></tr>';
            return;
        }

        const actionLabel = action => ({
            block_account: 'Account blocked',
            unblock_account: 'Account unblocked',
            update_violation_status: 'Violation status changed'
        }[action] || action || 'Moderation action');

        tbody.innerHTML = data.map(row => `
            <tr class="align-top hover:bg-slate-50">
                <td class="px-4 py-3 text-[10px] text-slate-500">${escapeHTML(formatSuperAdminDateTime(row.created_at))}</td>
                <td class="px-4 py-3">
                    <span class="block text-xs font-bold text-slate-800">${escapeHTML(actionLabel(row.action_type))}</span>
                    <span class="mt-1 block text-[10px] text-slate-500">By: ${escapeHTML(row.actor_name || 'Platform Admin')}</span>
                </td>
                <td class="px-4 py-3 text-xs text-slate-600">
                    <span class="block">${escapeHTML(row.target_name || '—')}</span>
                    <span class="mt-1 block text-[10px] text-slate-500">Report: ${escapeHTML(row.violation_id || '—')}</span>
                </td>
                <td class="px-4 py-3 text-xs text-slate-600">
                    <span class="block">${escapeHTML(row.previous_value || '—')} <i class="fas fa-arrow-right mx-1 text-slate-400"></i> <strong class="text-slate-800">${escapeHTML(row.new_value || '—')}</strong></span>
                </td>
            </tr>`).join('');
    } catch (error) {
        console.error('Moderation audit history could not be loaded:', error);
        tbody.innerHTML = `<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-rose-600">${escapeHTML(error?.message || 'Could not load moderation history.')}</td></tr>`;
    }
}

async function loadSignupAttributionSummary() {
    const tbody = document.getElementById('signup-attribution-tbody');
    const totalCell = document.getElementById('signup-attribution-total');
    if (!tbody) return;

    const sourceLabels = {
            social_media: 'Social media',
            friend_family: 'Friend or family',
            church_or_ministry: 'My church or a ministry leader',
            search_engine: 'Google or another search engine',
            event_conference: 'A church event or conference',
            online_advertisement: 'An online advertisement',
            website_article: 'A website, blog or online article',
            other: 'Other',
            prefer_not_to_say: 'Prefer not to say'
    };

    try {
        tbody.innerHTML = '<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-slate-500">Loading referral insights…</td></tr>';
        const { data, error } = await window.sbClient.rpc('super_admin_get_signup_attribution_summary', { p_days: 90 });
        if (error) throw error;
        const rows = Array.isArray(data) ? data : [];
        const total = rows.reduce((sum, row) => sum + Number(row.signup_count || 0), 0);
        if (totalCell) totalCell.textContent = total.toLocaleString();

        if (!rows.length) {
            tbody.innerHTML = '<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-slate-500">No referral answers have been recorded in the last 90 days.</td></tr>';
            return;
        }

        tbody.innerHTML = rows.map(row => `
            <tr class="align-top hover:bg-slate-50">
                <td class="px-4 py-3 text-xs font-semibold text-slate-600">${escapeHTML(row.account_type === 'church' ? 'Church account' : 'Member account')}</td>
                <td class="px-4 py-3 text-xs font-semibold text-slate-800">${escapeHTML(sourceLabels[row.referral_source] || 'Other / unrecognised')}</td>
                <td class="px-4 py-3 text-right text-sm font-extrabold tabular-nums text-slate-900">${Number(row.signup_count || 0).toLocaleString()}</td>
                <td class="px-4 py-3 text-xs text-slate-500">${escapeHTML(row.latest_signup_at ? formatSuperAdminDateTime(row.latest_signup_at) : '—')}</td>
            </tr>`).join('');
    } catch (error) {
        console.error('Signup referral insights could not be loaded:', error);
        if (totalCell) totalCell.textContent = '—';
        tbody.innerHTML = `<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-rose-600">${escapeHTML(error?.message || 'Could not load referral insights.')}</td></tr>`;
    }
}

async function loadSuperAdminRoleAudit() {
    const tbody = document.getElementById('super-admin-role-audit-tbody');
    if (!tbody) return;
    try {
        const { data, error } = await window.sbClient.rpc('super_admin_list_role_audit_log', { p_limit: 100 });
        if (error) throw error;
        if (!Array.isArray(data) || !data.length) {
            tbody.innerHTML = '<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-slate-500">No role-change history is recorded yet.</td></tr>';
            return;
        }
        tbody.innerHTML = data.map(row => `
            <tr class="align-top hover:bg-slate-50">
                <td class="px-4 py-3 text-[10px] text-slate-500">${escapeHTML(formatSuperAdminDateTime(row.changed_at))}</td>
                <td class="px-4 py-3">
                    <span class="block text-xs font-semibold text-slate-800">${escapeHTML(row.actor_name || 'Platform Admin')}</span>
                    <span class="mt-1 block text-[10px] text-slate-500">For: ${escapeHTML(row.target_name || 'Unknown account')}</span>
                </td>
                <td class="px-4 py-3 text-xs">
                    <span class="font-semibold text-slate-500">${escapeHTML(row.old_role || '—')}</span>
                    <i class="fas fa-arrow-right mx-1 text-slate-400"></i>
                    <span class="font-bold text-indigo-700">${escapeHTML(row.new_role || '—')}</span>
                </td>
                <td class="px-4 py-3 text-xs text-slate-600">${escapeHTML(row.church_name || 'Platform')}</td>
            </tr>`).join('');
    } catch (error) {
        tbody.innerHTML = `<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-rose-600">${escapeHTML(error?.message || 'Could not load role-change history.')}</td></tr>`;
    }
}
async function loadSuperAdminVerificationAudit() {
    const tbody = document.getElementById('super-admin-verification-audit-tbody');
    if (!tbody) return;
    try {
        const { data, error } = await window.sbClient.rpc(
            'super_admin_list_profile_verification_audit',
            { p_limit: 100 }
        );
        if (error) throw error;
        const rows = Array.isArray(data) ? data : [];
        if (!rows.length) {
            tbody.innerHTML = '<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-slate-500">No profile verification decisions have been recorded yet.</td></tr>';
            return;
        }

        const actionLabels = {
            verified: 'Profile verified',
            verification_method_updated: 'Verification method updated',
            verification_revoked: 'Verification revoked'
        };
        const methodLabels = {
            none: 'Not verified',
            in_person_identity_check: 'In-person identity check',
            official_id_sighted: 'Official ID sighted',
            church_leadership_confirmation: 'Church leadership confirmation',
            phone_identity_check: 'Phone identity check'
        };

        tbody.innerHTML = rows.map(row => {
            const previousMethod = methodLabels[row.previous_verification_type] || row.previous_verification_type || '—';
            const nextMethod = methodLabels[row.new_verification_type] || row.new_verification_type || '—';
            const previousState = row.previous_is_verified ? 'Verified' : 'Not verified';
            const nextState = row.new_is_verified ? 'Verified' : 'Not verified';
            return `
                <tr class="align-top hover:bg-slate-50">
                    <td class="px-4 py-3 text-[10px] text-slate-500">${escapeHTML(formatSuperAdminDateTime(row.created_at))}</td>
                    <td class="px-4 py-3">
                        <span class="block text-xs font-bold text-slate-900">${escapeHTML(row.target_name || 'Unknown account')}</span>
                        <span class="mt-1 block text-[10px] text-slate-500">${escapeHTML(row.target_email || '')} · ${escapeHTML(row.church_name || 'Independent / None')}</span>
                        <span class="mt-1 block text-[10px] text-slate-500">By: ${escapeHTML(row.actor_name || 'Former administrator')}</span>
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-700">
                        <span class="block font-bold text-slate-800">${escapeHTML(actionLabels[row.action] || row.action || 'Verification change')}</span>
                        <span class="mt-1 block">${escapeHTML(previousState)} · ${escapeHTML(previousMethod)}</span>
                        <span class="mt-1 block font-semibold text-indigo-700">${escapeHTML(nextState)} · ${escapeHTML(nextMethod)}</span>
                    </td>
                    <td class="px-4 py-3 text-xs leading-5 text-slate-600">${escapeHTML(row.reason || '—')}</td>
                </tr>`;
        }).join('');
    } catch (error) {
        console.error('Profile verification audit history could not be loaded:', error);
        tbody.innerHTML = `<tr><td colspan="4" class="px-4 py-8 text-center text-sm text-rose-600">${escapeHTML(error?.message || 'Could not load profile verification history.')}</td></tr>`;
    }
}

function getViolationStatusPresentation(status) {
    const styles = {
        pending: { label: 'Pending', chip: 'bg-amber-100 text-amber-800', dot: 'bg-amber-500' },
        reviewed: { label: 'Reviewed', chip: 'bg-blue-100 text-blue-800', dot: 'bg-blue-500' },
        actioned: { label: 'Actioned', chip: 'bg-emerald-100 text-emerald-800', dot: 'bg-emerald-500' },
        dismissed: { label: 'Dismissed', chip: 'bg-slate-100 text-slate-700', dot: 'bg-slate-400' }
    };
    return styles[status] || styles.pending;
}

function getSafeViolationProofUrl(value) {
    if (!value || typeof value !== 'string') return '';
    try {
        const url = new URL(value, window.location.origin);
        return ['https:', 'http:'].includes(url.protocol) ? url.href : '';
    } catch (_) {
        return '';
    }
}

async function loadViolationReports() {
    const container = document.getElementById('violations-list-container');
    const tableTbody = document.getElementById('violations-table-tbody');

    if (container) {
        container.innerHTML = '<div class="py-6 text-center text-sm text-slate-500"><i class="fas fa-circle-notch fa-spin mr-2" aria-hidden="true"></i>Loading recent reports…</div>';
    }
    if (tableTbody) {
        tableTbody.innerHTML = '<tr><td colspan="7" class="px-6 py-8 text-center text-sm text-slate-500">Loading violation report register…</td></tr>';
    }

    try {
        const { data, error } = await window.sbClient.rpc('super_admin_list_violation_reports');
        if (error) throw error;

        const violations = Array.isArray(data) ? data : [];
        const pendingCount = violations.filter(item => (item.status || 'pending') === 'pending').length;
        const actionedCount = violations.filter(item => item.status === 'actioned').length;

        if (container) {
            if (!violations.length) {
                container.innerHTML = `
                    <div class="bm-violation-empty-state">
                        <span class="bm-violation-empty-icon"><i class="fas fa-shield-heart" aria-hidden="true"></i></span>
                        <strong>No violation reports submitted</strong>
                        <span>There are no reports in the moderation queue at the moment.</span>
                    </div>`;
            } else {
                const recent = violations.slice(0, 4);
                container.innerHTML = `
                    <div class="bm-violation-summary-stats">
                        <div><span>Total reports</span><strong>${violations.length}</strong></div>
                        <div><span>Awaiting review</span><strong>${pendingCount}</strong></div>
                        <div><span>Actioned</span><strong>${actionedCount}</strong></div>
                    </div>
                    <div class="bm-violation-summary-list">
                        ${recent.map(item => {
                            const id = escapeHTML(item.id || '');
                            const offender = item.offender_name || item.offender_email || 'Unknown account';
                            const reporter = item.reporter_name || item.reporter_email || 'Anonymous / system';
                            const status = getViolationStatusPresentation(item.status || 'pending');
                            const reason = item.reason || 'No reason supplied';
                            return `
                                <article class="bm-violation-summary-card">
                                    <div class="bm-violation-summary-meta">
                                        <span class="bm-violation-status-pill ${status.chip}">${status.label}</span>
                                        <time>${escapeHTML(formatSuperAdminDateTime(item.created_at))}</time>
                                    </div>
                                    <strong>${escapeHTML(offender)}</strong>
                                    <p>${escapeHTML(reason)}</p>
                                    <div class="bm-violation-summary-footer">
                                        <span>Reported by ${escapeHTML(reporter)}</span>
                                        <a href="#violation-row-${id}">View report <i class="fas fa-arrow-right" aria-hidden="true"></i></a>
                                    </div>
                                </article>`;
                        }).join('')}
                    </div>
                    <a class="bm-violation-open-register" href="#super-admin-moderation-section">
                        Open full report register <i class="fas fa-arrow-right" aria-hidden="true"></i>
                    </a>`;
            }
        }

        if (tableTbody) {
            if (!violations.length) {
                tableTbody.innerHTML = '<tr><td colspan="7" class="px-6 py-8 text-center text-sm text-slate-500">No violation reports have been submitted.</td></tr>';
            } else {
                const allowedStatuses = ['pending', 'reviewed', 'actioned', 'dismissed'];
                tableTbody.innerHTML = violations.map(item => {
                    const id = escapeHTML(item.id || '');
                    const reportedUserId = escapeHTML(item.reported_user_id || '');
                    const reportedName = item.offender_name || item.offender_email || 'Unknown account';
                    const reporterName = item.reporter_name || item.reporter_email || 'Anonymous / system';
                    const isBlocked = item.offender_is_blocked === true;
                    const statusValue = allowedStatuses.includes(item.status) ? item.status : 'pending';
                    const status = getViolationStatusPresentation(statusValue);
                    const proofUrl = getSafeViolationProofUrl(item.proof_url);
                    const proofHtml = proofUrl
                        ? `<a href="${escapeHTML(proofUrl)}" target="_blank" rel="noopener noreferrer" class="bm-violation-proof-link"><i class="fas fa-paperclip" aria-hidden="true"></i> View proof</a>`
                        : '<span class="text-xs text-slate-400">No proof attached</span>';
                    const statusOptions = allowedStatuses.map(value => {
                        const selected = value === statusValue ? ' selected' : '';
                        return `<option value="${value}"${selected}>${getViolationStatusPresentation(value).label}</option>`;
                    }).join('');
                    const accountAction = item.reported_user_id
                        ? (isBlocked
                            ? `<button type="button" onclick="toggleBlockUser('${reportedUserId}', false)" class="bm-violation-unblock-button"><i class="fas fa-unlock" aria-hidden="true"></i> Unblock</button>`
                            : `<button type="button" onclick="toggleBlockUser('${reportedUserId}', true)" class="bm-violation-block-button"><i class="fas fa-ban" aria-hidden="true"></i> Block account</button>`)
                        : '<span class="text-xs text-slate-400">Account unavailable</span>';

                    return `
                        <tr id="violation-row-${id}" class="bm-violation-table-row">
                            <td class="px-5 py-4 text-xs text-slate-500 whitespace-nowrap">${escapeHTML(formatSuperAdminDateTime(item.created_at))}</td>
                            <td class="px-5 py-4 text-sm font-medium text-slate-800">${escapeHTML(reporterName)}</td>
                            <td class="px-5 py-4 text-sm font-semibold text-slate-900">${escapeHTML(reportedName)}</td>
                            <td class="px-5 py-4 text-sm text-slate-700">
                                <div class="font-semibold">${escapeHTML(item.reason || 'No reason supplied')}</div>
                                ${item.details ? `<div class="mt-1 max-w-sm text-xs leading-5 text-slate-500">${escapeHTML(item.details)}</div>` : ''}
                            </td>
                            <td class="px-5 py-4 text-sm">${proofHtml}</td>
                            <td class="px-5 py-4">
                                <span class="bm-violation-status-pill ${status.chip}">${status.label}</span>
                            </td>
                            <td class="px-5 py-4">
                                <div class="bm-violation-row-actions">
                                    <label class="sr-only" for="violation-status-${id}">Report status for ${escapeHTML(reportedName)}</label>
                                    <select id="violation-status-${id}" class="bm-violation-status-select" onchange="updateViolationStatus('${id}', this.value)">
                                        ${statusOptions}
                                    </select>
                                    ${accountAction}
                                </div>
                            </td>
                        </tr>`;
                }).join('');
            }
        }
    } catch (error) {
        console.error('Failed to load violation reports:', error);
        if (container) {
            container.innerHTML = `<div class="bm-violation-load-error"><strong>Could not load violation reports.</strong><span>${escapeHTML(error?.message || 'Please refresh and try again.')}</span></div>`;
        }
        if (tableTbody) {
            tableTbody.innerHTML = `<tr><td colspan="7" class="px-6 py-6 text-center text-sm font-semibold text-rose-600">Could not load the report register: ${escapeHTML(error?.message || 'Please try again.')}</td></tr>`;
        }
    }
}

async function updateViolationStatus(violationId, newStatus) {
    const allowedStatuses = new Set(['pending', 'reviewed', 'actioned', 'dismissed']);
    if (!violationId || !allowedStatuses.has(newStatus)) {
        showNotification('Choose a valid violation report status.', 'error');
        return;
    }
    try {
        const { error } = await window.sbClient.rpc(
            'super_admin_update_violation_status',
            { p_violation_id: violationId, p_new_status: newStatus }
        );
        if (error) throw error;
        showNotification(`Violation report marked ${getViolationStatusPresentation(newStatus).label.toLowerCase()}.`, 'success');
        await loadViolationReports();
        await loadSuperAdminModerationAudit();
    } catch (err) {
        showNotification('Failed to update status: ' + (err?.message || 'Please try again.'), 'error');
        await loadViolationReports();
    }
}

async function toggleBlockUser(targetUserId, blockStatus) {
    if (!targetUserId) return;
    if (!confirm(`Are you sure you want to ${blockStatus ? 'BLOCK' : 'UNBLOCK'} this user account?`)) return;

    try {
        const { error } = await window.sbClient.rpc(
            'super_admin_set_profile_blocked',
            { p_target_user_id: targetUserId, p_is_blocked: blockStatus }
        );
        if (error) throw error;
        showNotification(`User account successfully ${blockStatus ? 'blocked' : 'unblocked'}.`, "success");
        await loadAllUsersAndChurches();
        await loadViolationReports();
    } catch (err) {
        showNotification("Failed to update account status: " + err.message, "error");
    }
}

async function loadAllUsersAndChurches() {
    const tbody = document.getElementById('super-admin-users-tbody');
    const totalUsers = document.getElementById('stat-total-users');
    const totalAdmins = document.getElementById('stat-total-admins');
    const totalChurches = document.getElementById('stat-total-churches');

    if (tbody) {
        tbody.innerHTML = `<tr><td colspan="6" class="px-6 py-8 text-center text-gray-500 italic">Loading platform records securely…</td></tr>`;
    }

    try {
        // Church reporting is isolated from profile loading so a temporary church
        // statistics failure never gets displayed as a genuine zero.
        const { data: churches, error: churchError } = await window.sbClient
            .rpc('super_admin_list_churches');

        if (churchError) {
            allChurchesMap = {};
            if (totalChurches) totalChurches.textContent = '—';
            console.warn('Super Admin church list unavailable:', churchError);
        } else {
            allChurchesMap = {};
            (churches || []).forEach(church => {
                allChurchesMap[church.id] = {
                    name: church.name,
                    trial_ends_at: church.trial_ends_at
                };
            });
            if (totalChurches) totalChurches.textContent = String((churches || []).length);
        }

        const verificationResponse = await window.sbClient
            .rpc('super_admin_list_profile_verification_users');

        let profiles = [];
        if (!verificationResponse.error) {
            profiles = (verificationResponse.data || []).map(profile => ({
                ...profile,
                verification_workflow_available: true
            }));
        } else {
            const message = String(verificationResponse.error.message || '');
            const verificationRpcUnavailable =
                verificationResponse.error.code === 'PGRST202' ||
                /could not find the function|schema cache/i.test(message);
            if (!verificationRpcUnavailable) throw verificationResponse.error;

            // Keep the existing user directory usable before the approved
            // Staging migration is installed. Never expose a Verify action
            // until the database confirms the protected RPC is available.
            const { data: fallbackProfiles, error: fallbackError } = await window.sbClient
                .from('profiles')
                .select('id,church_id,role,email,full_name,is_verified,verification_type,status,is_blocked')
                .order('full_name', { ascending: true });
            if (fallbackError) throw fallbackError;
            profiles = (fallbackProfiles || []).map(profile => ({
                ...profile,
                eligible_for_verification: false,
                verification_workflow_available: false,
                verification_block_reason: 'The audited verification workflow is awaiting its approved Staging database rollout. This fallback view is limited by profile row-level security and is not a complete platform-wide user directory.'
            }));
        }

        allUsersData = profiles;
        const adminRoles = new Set(['admin', 'church_admin', 'super_admin', 'super-admin']);
        const adminCount = allUsersData.filter(profile => adminRoles.has(profile.role)).length;

        if (totalUsers) totalUsers.textContent = String(allUsersData.length);
        if (totalAdmins) totalAdmins.textContent = String(adminCount);

        renderUsersTable(allUsersData);
    } catch (error) {
        console.error('Error loading Super Admin user records:', error);
        allUsersData = [];
        if (totalUsers) totalUsers.textContent = '—';
        if (totalAdmins) totalAdmins.textContent = '—';
        if (tbody) {
            tbody.innerHTML = `
                <tr>
                    <td colspan="5" class="px-6 py-8 text-center">
                        <p class="text-sm font-semibold text-red-700">Platform user records could not be loaded.</p>
                        <p class="mt-1 text-xs text-gray-500">${escapeHTML(error?.message || 'Please try again.')}</p>
                        <button type="button" onclick="loadAllUsersAndChurches()" class="mt-3 rounded-lg bg-indigo-600 px-4 py-2 text-xs font-bold text-white hover:bg-indigo-700">Retry loading users</button>
                    </td>
                </tr>`;
        }
        showNotification('Platform user records could not be loaded. Check the connection and retry.', 'error');
    }
}

function renderUsersTable(users) {
    const tbody = document.getElementById('super-admin-users-tbody');
    if (!tbody) return;

    if (!users || users.length === 0) {
        tbody.innerHTML = `<tr><td colspan="6" class="px-6 py-8 text-center text-gray-500 italic">No user profiles found in database.</td></tr>`;
        return;
    }

    const verificationMethods = [
        ['in_person_identity_check', 'In-person identity check'],
        ['official_id_sighted', 'Official ID sighted (do not store its number)'],
        ['church_leadership_confirmation', 'Confirmed by church leadership'],
        ['phone_identity_check', 'Phone identity check']
    ];
    const verificationLabels = Object.fromEntries(verificationMethods);

    tbody.innerHTML = users.map(user => {
        const churchData = user.church_id && allChurchesMap[user.church_id] ? allChurchesMap[user.church_id] : null;
        const churchName = churchData ? churchData.name : (user.church_id ? `ID: ${user.church_id.substring(0, 8)}...` : 'Independent / None');
        
        // Trial calculation info for church admins
        let trialHtml = '';
        if (user.church_id && churchData) {
            const trialEnd = churchData.trial_ends_at ? new Date(churchData.trial_ends_at) : null;
            const isTrialActive = trialEnd && trialEnd > new Date();
            const trialFormatted = trialEnd ? trialEnd.toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' }) : 'Not Set';
            
            trialHtml = `
                <div class="mt-1 text-xs flex items-center gap-1">
                    <span class="text-gray-500">Trial Ends:</span> 
                    <span class="font-semibold ${isTrialActive ? 'text-green-600' : 'text-red-600'}">${trialFormatted}</span>
                    <button onclick="extendChurchTrial('${user.church_id}')" class="ml-1 px-1.5 py-0.5 bg-indigo-50 hover:bg-indigo-100 text-indigo-700 rounded text-[10px] font-bold border border-indigo-200 transition" title="Extend Church Trial">
                        + Extend Trial
                    </button>
                    <a href="admin.html?church_id=${user.church_id}&tab=dashboard" 
                       class="text-xs bg-slate-800 hover:bg-slate-700 text-blue-400 border border-slate-700 px-3 py-1.5 rounded transition inline-flex items-center ml-3 shadow-sm">
                       ⚙️ Manage Dashboard
                    </a>
                </div>
            `;
        }

        const roleBadgeColor = (user.role === 'super_admin' || user.role === 'super-admin') ? 'bg-red-100 text-red-800 border border-red-300' : (user.role === 'admin' ? 'bg-purple-100 text-purple-800' : 'bg-green-100 text-green-800');
        
        const isProtectedAccount =
            user.id === currentUserProfile?.id ||
            user.role === 'super_admin' ||
            user.role === 'super-admin';
        const allowedRoles = new Set(['member', 'pastor', 'deacon', 'finance', 'church_admin']);
        const currentRole = String(user.role || 'member');
        const legacyRoleOption = allowedRoles.has(currentRole)
            ? ''
            : `<option value="${escapeHTML(currentRole)}" selected disabled>${escapeHTML(currentRole)} · Current role</option>`;
        const roleControls = isProtectedAccount
            ? `<span class="inline-flex items-center gap-1.5 rounded-full bg-emerald-50 px-3 py-2 text-xs font-bold text-emerald-800"><i class="fas fa-lock" aria-hidden="true"></i> Protected</span>`
            : `
                <select id="role-select-${escapeHTML(user.id)}" data-current-role="${escapeHTML(currentRole)}" aria-label="Assign role for ${escapeHTML(user.full_name || user.email || 'user')}" onchange="toggleUserRoleUpdate('${escapeHTML(user.id)}', this.value)" class="text-sm border border-gray-300 rounded-lg px-3 py-2 bg-white focus:outline-none focus:ring-2 focus:ring-indigo-500">
                    ${legacyRoleOption}
                    <option value="member" ${currentRole === 'member' ? 'selected' : ''}>Member</option>
                    <option value="pastor" ${currentRole === 'pastor' ? 'selected' : ''}>Pastor</option>
                    <option value="deacon" ${currentRole === 'deacon' ? 'selected' : ''}>Deacon</option>
                    <option value="finance" ${currentRole === 'finance' ? 'selected' : ''}>Finance</option>
                    <option value="church_admin" ${currentRole === 'church_admin' ? 'selected' : ''}>Church Admin</option>
                </select>
                <button id="role-update-btn-${escapeHTML(user.id)}" type="button" disabled onclick="updateUserRole('${escapeHTML(user.id)}')" class="bg-indigo-600 hover:bg-indigo-700 disabled:opacity-40 disabled:cursor-not-allowed text-white text-xs px-3 py-2 rounded-lg font-semibold shadow transition">Update</button>`;

        const verificationMethod = String(user.verification_type || 'none');
        const isVerified = user.is_verified === true;
        const verificationTypeLabel = verificationLabels[verificationMethod] || verificationMethod;
        const verificationProtected = isProtectedAccount ||
            user.verification_block_reason === 'Platform administrator accounts are protected.';
        let verificationControls = '';
        if (user.verification_workflow_available === false) {
            verificationControls = `
                <span class="inline-flex rounded-full bg-slate-100 px-3 py-1.5 text-xs font-bold text-slate-700">Setup pending</span>
                <p class="mt-1 max-w-[240px] whitespace-normal text-[10px] leading-4 text-slate-500">${escapeHTML(user.verification_block_reason || 'Verification controls are awaiting Staging rollout.')}</p>`;
        } else if (verificationProtected) {
            verificationControls = `<span class="inline-flex items-center gap-1.5 rounded-full bg-slate-100 px-3 py-2 text-xs font-bold text-slate-600"><i class="fas fa-lock" aria-hidden="true"></i> Protected account</span>`;
        } else if (isVerified) {
            verificationControls = `
                <div class="space-y-2">
                    <span class="inline-flex items-center gap-1.5 rounded-full bg-emerald-50 px-3 py-1.5 text-xs font-bold text-emerald-800"><i class="fas fa-check-circle" aria-hidden="true"></i> Verified</span>
                    <p class="text-[10px] leading-4 text-slate-500">${escapeHTML(verificationTypeLabel)}</p>
                    <input id="verification-reason-${escapeHTML(user.id)}" type="text" minlength="10" maxlength="500" placeholder="Reason to revoke (10–500 chars)" aria-label="Reason to revoke verification for ${escapeHTML(user.full_name || user.email || 'profile')}" class="w-full rounded-lg border border-slate-300 px-2.5 py-2 text-xs">
                    <button id="verification-action-${escapeHTML(user.id)}" type="button" onclick="updateUserProfileVerification('${escapeHTML(user.id)}', false)" class="rounded-lg border border-rose-200 bg-rose-50 px-3 py-2 text-xs font-bold text-rose-800 hover:bg-rose-100">Revoke verification</button>
                </div>`;
        } else if (user.eligible_for_verification === true) {
            verificationControls = `
                <div class="space-y-2">
                    <span class="inline-flex rounded-full bg-amber-50 px-3 py-1.5 text-xs font-bold text-amber-900">Not verified</span>
                    <select id="verification-type-${escapeHTML(user.id)}" aria-label="Verification method for ${escapeHTML(user.full_name || user.email || 'profile')}" class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs">
                        ${verificationMethods.map(([value, label]) => `<option value="${value}">${escapeHTML(label)}</option>`).join('')}
                    </select>
                    <input id="verification-reason-${escapeHTML(user.id)}" type="text" minlength="10" maxlength="500" required placeholder="Reason for verification (10–500 chars)" aria-label="Verification reason for ${escapeHTML(user.full_name || user.email || 'profile')}" class="w-full rounded-lg border border-slate-300 px-2.5 py-2 text-xs">
                    <p class="text-[10px] leading-4 text-slate-500">Do not enter ID numbers, passwords or sensitive personal details.</p>
                    <button id="verification-action-${escapeHTML(user.id)}" type="button" onclick="updateUserProfileVerification('${escapeHTML(user.id)}', true)" class="rounded-lg bg-indigo-600 px-3 py-2 text-xs font-bold text-white hover:bg-indigo-700">Verify profile</button>
                </div>`;
        } else {
            verificationControls = `
                <span class="inline-flex rounded-full bg-amber-50 px-3 py-1.5 text-xs font-bold text-amber-900">Not verified</span>
                <p class="mt-1 max-w-[240px] whitespace-normal text-[10px] leading-4 text-slate-500">${escapeHTML(user.verification_block_reason || 'This profile is not eligible for verification.')}</p>`;
        }

        const deletionState = `<button type="button" disabled aria-label="Account deletion unavailable" title="Account deletion is disabled until a secure Auth-user deletion workflow with audit logging is implemented" class="inline-flex items-center gap-1.5 rounded-lg border border-slate-200 bg-slate-50 px-3 py-2 text-xs font-semibold text-slate-400 cursor-not-allowed"><i class="fas fa-lock" aria-hidden="true"></i><span>Unavailable</span></button>`;

        return `
            <tr class="hover:bg-gray-50 transition-colors">
                <td class="px-6 py-4 whitespace-nowrap">
                    <div class="flex items-center space-x-3">
                        <div class="w-9 h-9 rounded-full bg-indigo-100 text-indigo-700 font-bold flex items-center justify-center text-sm flex-shrink-0">
                            ${escapeHTML((user.full_name || user.email || 'U').charAt(0).toUpperCase())}
                        </div>
                        <div>
                            <div class="text-sm font-bold text-gray-900">${escapeHTML(user.full_name || 'Unnamed Member')}</div>
                            <div class="text-xs text-gray-400">ID: ${escapeHTML(user.id.substring(0, 8))}...</div>
                        </div>
                    </div>
                </td>
                <td class="px-6 py-4 whitespace-nowrap text-sm text-gray-600">${escapeHTML(user.email || 'No email stored')}</td>
                <td class="px-6 py-4 text-sm text-gray-600">
                    <span class="px-2.5 py-1 bg-gray-100 text-gray-800 rounded-lg text-xs font-medium inline-block">${escapeHTML(churchName)}</span>
                    ${trialHtml}
                </td>
                <td class="px-6 py-4 whitespace-nowrap">
                    <span class="px-3 py-1 inline-flex text-xs leading-5 font-bold rounded-full ${roleBadgeColor}">${escapeHTML(user.role || 'user')}</span>
                </td>
                <td class="px-6 py-4 min-w-[260px]">
                    ${verificationControls}
                </td>
                <td class="px-6 py-4 text-right text-sm font-medium">
                    <div class="flex flex-wrap items-center justify-end gap-2">
                        ${roleControls}
                        ${deletionState}
                    </div>
                </td>
            </tr>
        `;
    }).join('');
}


async function updateUserProfileVerification(profileId, shouldVerify) {
    const methodInput = document.getElementById(`verification-type-${profileId}`);
    const reasonInput = document.getElementById(`verification-reason-${profileId}`);
    const actionButton = document.getElementById(`verification-action-${profileId}`);
    const method = shouldVerify ? String(methodInput?.value || '') : 'none';
    const reason = String(reasonInput?.value || '').trim();

    if (!profileId || !reasonInput || !actionButton) {
        showNotification('The verification controls could not be found. Refresh the user directory and try again.', 'error');
        return;
    }
    if (reason.length < 10 || reason.length > 500) {
        showNotification('Enter a reason between 10 and 500 characters. Do not include ID numbers, passwords or sensitive personal details.', 'error');
        reasonInput.focus();
        return;
    }
    if (shouldVerify && !method) {
        showNotification('Choose how the person’s identity was checked.', 'error');
        methodInput?.focus();
        return;
    }

    const action = shouldVerify ? 'verify this profile' : 'revoke this profile verification';
    if (!window.confirm(`Are you sure you want to ${action}? The decision and reason will be recorded in the private audit log.`)) {
        return;
    }

    actionButton.disabled = true;
    actionButton.textContent = shouldVerify ? 'Verifying…' : 'Revoking…';
    try {
        const { data, error } = await window.sbClient.rpc(
            'super_admin_set_profile_verification',
            {
                p_target_profile_id: profileId,
                p_is_verified: shouldVerify,
                p_verification_type: method,
                p_reason: reason
            }
        );
        if (error) throw error;
        showNotification(data?.message || (shouldVerify ? 'Profile verification saved.' : 'Profile verification revoked.'), 'success');
        await loadAllUsersAndChurches();
    } catch (error) {
        console.error('Super Admin profile verification failed:', error);
        showNotification(error?.message || 'Profile verification could not be saved.', 'error');
        actionButton.disabled = false;
        actionButton.textContent = shouldVerify ? 'Verify profile' : 'Revoke verification';
    }
}

async function extendChurchTrial(churchId) {
    if (typeof window.openSuperAdminTrialExtension !== "function") {
        showNotification(
            "The Billing trial-extension dialog is unavailable. Refresh the page and try again.",
            "error"
        );
        return;
    }

    return window.openSuperAdminTrialExtension(churchId);
}
function filterAndRenderUsers(query) {
    if (!query || query.trim() === '') {
        renderUsersTable(allUsersData);
        return;
    }
    const q = query.toLowerCase();
    const filtered = allUsersData.filter(u => 
        (u.full_name && u.full_name.toLowerCase().includes(q)) ||
        (u.email && u.email.toLowerCase().includes(q)) ||
        (u.role && u.role.toLowerCase().includes(q))
    );
    renderUsersTable(filtered);
}


function toggleUserRoleUpdate(userId, selectedRole) {
    const select = document.getElementById(`role-select-${userId}`);
    const button = document.getElementById(`role-update-btn-${userId}`);
    if (!select || !button) return;

    const assignableRoles = ['member', 'pastor', 'deacon', 'finance', 'church_admin'];
    const changed = String(selectedRole || '') !== String(select.dataset.currentRole || '');
    button.disabled = !assignableRoles.includes(selectedRole) || !changed;
}

async function updateUserRole(userId) {
    const selectEl = document.getElementById(`role-select-${userId}`);
    if (!selectEl) return;

    const newRole = selectEl.value;
    const assignableRoles = new Set(['member', 'pastor', 'deacon', 'finance', 'church_admin']);
    if (!assignableRoles.has(newRole) || newRole === selectEl.dataset.currentRole) {
        showNotification('Choose a supported role that is different from the current role.', 'error');
        return;
    }

    if (!confirm(`Are you sure you want to update this user's role to "${newRole}"?`)) {
        return;
    }

    selectEl.disabled = true;

    try {
        // Call the protected Super Admin RPC.
        const { error } = await window.sbClient.rpc(
            'super_admin_update_user_role',
            {
                target_user_id: userId,
                new_role: newRole
            }
        );

        // Never bypass the protected function with a direct table update.
        if (error) {
            throw error;
        }

        // Verify that the database actually saved the new role.
        const { data: updatedProfile, error: verifyError } =
            await window.sbClient
                .from('profiles')
                .select('role')
                .eq('id', userId)
                .maybeSingle();

        if (verifyError) {
            throw new Error(
                'Role update was submitted, but verification failed: ' +
                verifyError.message
            );
        }

        if (!updatedProfile) {
            throw new Error(
                'Could not find the updated user profile.'
            );
        }

        if (updatedProfile.role !== newRole) {
            throw new Error(
                `Role mismatch. Expected "${newRole}", but database returned "${updatedProfile.role}".`
            );
        }

        // Reload the dashboard only after confirming the database change.
        await loadAllUsersAndChurches();

        showNotification(
            'User role updated successfully!',
            'success'
        );

    } catch (err) {
        console.error('USER ROLE UPDATE ERROR:', err);

        showNotification(
            'Failed to update role: ' + err.message,
            'error'
        );

        // Restore the displayed roles from the database.
        await loadAllUsersAndChurches();

    } finally {
        // The element may have been replaced during the table reload.
        const currentSelect = document.getElementById(
            `role-select-${userId}`
        );

        if (currentSelect) {
            currentSelect.disabled = false;
        }
    }
}


async function deleteUserAccount(userId, userName) {
    showNotification(
        'Account deletion is temporarily disabled until a server-side Auth-user deletion workflow with audit logging is implemented.',
        'error'
    );
    return;
}
let pendingChurchesData = [];

async function loadPendingChurches() {
    const tbody = document.getElementById('super-admin-churches-tbody');
    const statBadge = document.getElementById('stat-pending-churches');
    if (tbody) {
        tbody.innerHTML = `<tr><td colspan="5" class="px-6 py-8 text-center text-gray-500 italic"><svg class="animate-spin h-6 w-6 text-amber-600 mx-auto mb-2" xmlns="http://www.w3.org/2000/svg" fill="none" viewBox="0 0 24 24"><circle class="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" stroke-width="4"></circle><path class="opacity-75" fill="currentColor" d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"></path></svg>Loading pending church applications...</td></tr>`;
    }

    try {
        const { data: churches, error } = await window.sbClient.rpc('list_church_applications_v2');

        if (error) throw error;

        // Parent-organisation metadata is separate from the established church
        // application contract, so older church records remain unchanged.
        const { data: organizationApplications, error: organizationApplicationsError } = await window.sbClient.rpc(
            'super_admin_list_organization_registration_applications'
        );
        if (organizationApplicationsError) {
            console.warn('Organisation registration details are not available yet:', organizationApplicationsError);
        }
        const organizationApplicationsByChurch = new Map(
            (organizationApplications || []).map(application => [application.primary_church_id, application])
        );

        // Map RPC fields to standard view format:
        // application_id → church ID
        // church_name → church name
        // church_location → location
        // church_address → address
        // submitted_at → registration date
        // application_status → status
        // applicant_full_name and applicant_email → applicant details
        // admin_feedback → review feedback
        pendingChurchesData = (churches || []).map(c => ({
            id: c.application_id,
            organization_application: organizationApplicationsByChurch.get(c.application_id) || null,
            name: c.church_name,
            location: c.church_location,
            address: c.church_address,
            description: c.church_description,
            registered_at: c.registered_at,
            created_at: c.registered_at,
            submitted_at: c.submitted_at,
            status: c.application_status,
            subscription_status: c.subscription_status,
            trial_ends_at: c.trial_ends_at,
            applicant_user_id: c.applicant_user_id,
            applicant_full_name: c.applicant_full_name,
            applicant_email: c.applicant_email,
            applicant_phone: c.applicant_phone,
            applicant_profile_status: c.applicant_profile_status,
            applicant_is_verified: c.applicant_is_verified,
            applicant_is_blocked: c.applicant_is_blocked,
            country_code: c.country_code,
            billing_currency: c.billing_currency,
            logo_url: c.logo_url,
            admin_feedback: c.admin_feedback,
            documents: Array.isArray(c.documents) ? c.documents : [],
            history: Array.isArray(c.history) ? c.history : []
        }));

        if (statBadge) statBadge.innerText = pendingChurchesData.length;

        renderPendingChurchesTable(pendingChurchesData);

        await loadPendingOrganizationBranchApplications();

        // Also fetch stats using RPC
        const { data: statsData, error: statsError } = await window.sbClient.rpc('get_super_admin_church_stats');
        const stats = Array.isArray(statsData) ? statsData[0] : statsData;
        if (!statsError && stats) {
            if (stats.total_churches !== undefined) {
                const statChurchesEl = document.getElementById('stat-total-churches');
                if (statChurchesEl) statChurchesEl.innerText = stats.total_churches;
            }
            const pendingCount = stats.pending_approvals ?? stats.pending_churches;
            if (pendingCount !== undefined && statBadge) statBadge.innerText = pendingCount;
        }
    } catch (err) {
        console.error("Error loading pending churches:", err);
        if (tbody) {
            tbody.innerHTML = `<tr><td colspan="5" class="px-6 py-8 text-center text-red-500 font-semibold">Error loading church registrations: ${escapeHTML(err.message)}</td></tr>`;
        }
        if (statBadge) statBadge.innerText = '—';
    }
}

let pendingOrganizationBranchApplications = [];

async function loadPendingOrganizationBranchApplications() {
    const tbody = document.getElementById('super-admin-organization-branches-tbody');
    if (!tbody) return;
    tbody.innerHTML = '<tr><td colspan="5" class="px-6 py-6 text-center text-gray-500">Loading organisation branch applications…</td></tr>';

    try {
        const { data, error } = await window.sbClient.rpc('super_admin_list_organization_branch_registration_applications');
        if (error) throw error;
        pendingOrganizationBranchApplications = Array.isArray(data) ? data : [];
        renderPendingOrganizationBranchApplications(pendingOrganizationBranchApplications);
    } catch (error) {
        console.error('Organisation branch applications could not be loaded:', error);
        tbody.innerHTML = '<tr><td colspan="5" class="px-6 py-6 text-center text-amber-700">Organisation branch applications are unavailable. Refresh the list or check the M2 branch-onboarding migration.</td></tr>';
    }
}

function renderPendingOrganizationBranchApplications(applications) {
    const tbody = document.getElementById('super-admin-organization-branches-tbody');
    if (!tbody) return;
    if (!applications?.length) {
        tbody.innerHTML = '<tr><td colspan="5" class="px-6 py-8 text-center text-gray-500 italic">No organisation branch applications are awaiting review.</td></tr>';
        return;
    }

    tbody.innerHTML = applications.map(application => {
        const submittedAt = application.submitted_at ? new Date(application.submitted_at) : null;
        const dateLabel = submittedAt && !Number.isNaN(submittedAt.getTime())
            ? submittedAt.toLocaleString('en-UG', { timeZone: 'Africa/Kampala', dateStyle: 'medium', timeStyle: 'short' })
            : 'Date unavailable';
        const status = String(application.application_status || 'pending').toLowerCase();
        const statusClass = status === 'changes_requested'
            ? 'bg-amber-100 text-amber-800'
            : 'bg-blue-100 text-blue-800';
        const applicant = application.applicant_name || 'Organisation Owner';
        const email = application.applicant_email || 'Email unavailable';
        return `
            <tr class="hover:bg-slate-50">
                <td class="px-6 py-4 min-w-[180px]">
                    <div class="text-sm font-bold text-slate-900">${escapeHTML(application.organization_name || 'Organisation')}</div>
                    <div class="mt-1 text-xs text-slate-500">${escapeHTML(application.organization_id || '')}</div>
                </td>
                <td class="px-6 py-4 min-w-[220px]">
                    <div class="text-sm font-bold text-slate-900">${escapeHTML(application.branch_name || 'New branch')}</div>
                    <div class="mt-1 text-xs text-slate-500">${escapeHTML(application.location || '')} · ${escapeHTML(application.country_code || '')}</div>
                    <div class="mt-1 text-xs text-slate-500">${escapeHTML(application.address || '')}</div>
                    <div class="mt-1 text-[11px] text-slate-400">${escapeHTML(application.billing_currency || '')}${application.branch_code ? ' · ' + escapeHTML(application.branch_code) : ''}</div>
                </td>
                <td class="px-6 py-4 min-w-[160px]">
                    <div class="text-sm font-semibold text-slate-800">${escapeHTML(applicant)}</div>
                    <div class="mt-1 text-xs text-slate-500">${escapeHTML(email)}</div>
                </td>
                <td class="px-6 py-4 whitespace-nowrap text-xs text-slate-500">${dateLabel}</td>
                <td class="px-6 py-4 min-w-[240px]">
                    <span class="inline-flex rounded-full px-2.5 py-1 text-[11px] font-bold ${statusClass}">${escapeHTML(status.replace(/_/g, ' ').toUpperCase())}</span>
                    <div class="mt-2 flex flex-wrap gap-2">
                        <button type="button" onclick="reviewOrganizationBranchApplication('${escapeHTML(application.application_id)}','approve')" class="rounded-lg bg-green-600 px-3 py-2 text-xs font-semibold text-white hover:bg-green-700">Approve branch</button>
                        <button type="button" onclick="reviewOrganizationBranchApplication('${escapeHTML(application.application_id)}','request_changes')" class="rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-xs font-semibold text-amber-800 hover:bg-amber-100">Request changes</button>
                        <button type="button" onclick="reviewOrganizationBranchApplication('${escapeHTML(application.application_id)}','reject')" class="rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-xs font-semibold text-red-700 hover:bg-red-100">Reject</button>
                    </div>
                </td>
            </tr>
        `;
    }).join('');
}

let pendingOrganizationAffiliationApplications = [];

async function loadPendingOrganizationAffiliations() {
    const tbody = document.getElementById('super-admin-organization-affiliations-tbody');
    if (!tbody) return;
    tbody.innerHTML = '<tr><td colspan="5" class="px-6 py-6 text-center text-gray-500">Loading organisation affiliation applications…</td></tr>';

    try {
        const { data, error } = await window.sbClient.rpc('super_admin_list_organization_affiliation_applications');
        if (error) throw error;
        pendingOrganizationAffiliationApplications = Array.isArray(data) ? data : [];
        renderPendingOrganizationAffiliations(pendingOrganizationAffiliationApplications);
    } catch (error) {
        console.error('Organisation affiliation applications could not be loaded:', error);
        tbody.innerHTML = '<tr><td colspan="5" class="px-6 py-6 text-center text-amber-700">Affiliation applications are unavailable. Confirm the M2 organisation-affiliation review migration is present.</td></tr>';
    }
}

function renderPendingOrganizationAffiliations(applications) {
    const tbody = document.getElementById('super-admin-organization-affiliations-tbody');
    if (!tbody) return;
    if (!applications?.length) {
        tbody.innerHTML = '<tr><td colspan="5" class="px-6 py-8 text-center text-gray-500 italic">No affiliation applications are awaiting Super Admin review.</td></tr>';
        return;
    }

    tbody.innerHTML = applications.map(application => {
        const submitted = application.submitted_at ? new Date(application.submitted_at) : null;
        const submittedLabel = submitted && !Number.isNaN(submitted.getTime())
            ? submitted.toLocaleString('en-UG', { timeZone: 'Africa/Kampala', dateStyle: 'medium', timeStyle: 'short' })
            : 'Date unavailable';
        const sourceConsent = application.source_consent_at
            ? new Date(application.source_consent_at).toLocaleString('en-UG', { timeZone: 'Africa/Kampala', dateStyle: 'medium', timeStyle: 'short' })
            : 'Missing';
        const targetConsent = application.target_consent_at
            ? new Date(application.target_consent_at).toLocaleString('en-UG', { timeZone: 'Africa/Kampala', dateStyle: 'medium', timeStyle: 'short' })
            : 'Missing';
        return `
            <tr class="hover:bg-slate-50">
                <td class="px-6 py-4 min-w-[210px]">
                    <div class="text-sm font-bold text-slate-900">${escapeHTML(application.source_organization_name || 'Source organisation')}</div>
                    <div class="mt-1 text-xs text-slate-600">${escapeHTML(application.source_primary_church_name || '')}</div>
                    <div class="mt-1 text-xs text-slate-500">Requested by ${escapeHTML(application.requested_by_name || 'Organisation Owner')}</div>
                    <div class="text-xs text-slate-500">${escapeHTML(application.requested_by_email || '')}</div>
                </td>
                <td class="px-6 py-4 min-w-[180px]">
                    <div class="text-sm font-bold text-slate-900">${escapeHTML(application.target_organization_name || 'Proposed network')}</div>
                </td>
                <td class="px-6 py-4 min-w-[220px]">
                    <span class="inline-flex rounded-full bg-indigo-50 px-2.5 py-1 text-[11px] font-bold text-indigo-800">${escapeHTML(String(application.affiliation_type || '').replace(/_/g, ' ').toUpperCase())}</span>
                    <p class="mt-2 max-w-sm whitespace-pre-wrap text-xs leading-5 text-slate-600">${escapeHTML(application.reason || '')}</p>
                    <p class="mt-2 text-[11px] text-slate-500">Submitted ${escapeHTML(submittedLabel)}</p>
                </td>
                <td class="px-6 py-4 min-w-[200px]">
                    <div class="text-xs font-semibold text-emerald-800">Source Owner: confirmed</div>
                    <div class="text-[11px] text-slate-500">${escapeHTML(sourceConsent)}</div>
                    <div class="mt-2 text-xs font-semibold text-emerald-800">Network Owner: ${escapeHTML(application.target_consent_name || 'confirmed')}</div>
                    <div class="text-[11px] text-slate-500">${escapeHTML(targetConsent)}</div>
                </td>
                <td class="px-6 py-4 min-w-[225px]">
                    <span class="inline-flex rounded-full bg-amber-100 px-2.5 py-1 text-[11px] font-bold text-amber-800">PENDING PLATFORM REVIEW</span>
                    <div class="mt-2 flex flex-wrap gap-2">
                        <button type="button" onclick="reviewOrganizationAffiliationApplication('${escapeHTML(application.application_id)}','approve')" class="rounded-lg bg-green-600 px-3 py-2 text-xs font-semibold text-white hover:bg-green-700">Approve directory link</button>
                        <button type="button" onclick="reviewOrganizationAffiliationApplication('${escapeHTML(application.application_id)}','request_changes')" class="rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-xs font-semibold text-amber-800 hover:bg-amber-100">Request changes</button>
                        <button type="button" onclick="reviewOrganizationAffiliationApplication('${escapeHTML(application.application_id)}','reject')" class="rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-xs font-semibold text-red-700 hover:bg-red-100">Reject</button>
                    </div>
                </td>
            </tr>
        `;
    }).join('');
}

async function reviewOrganizationAffiliationApplication(applicationId, decision) {
    const application = pendingOrganizationAffiliationApplications.find(item => item.application_id === applicationId);
    if (!application) {
        showNotification('The selected affiliation application could not be found. Refresh the list and try again.', 'error');
        return;
    }

    let feedback = null;
    if (decision === 'approve') {
        const summary = `Approve the directory-only affiliation between "${application.source_organization_name}" and "${application.target_organization_name}"? Both Owners have consented. This does not move the church, members, roles, subscriptions, billing or financial records.`;
        if (!window.confirm(summary)) return;
    } else {
        const promptText = decision === 'reject'
            ? 'Enter the reason for rejecting this affiliation (10–1000 characters):'
            : 'Enter the changes required before this affiliation can be reviewed again (10–1000 characters):';
        feedback = window.prompt(promptText);
        if (feedback === null) return;
        feedback = feedback.trim();
        if (feedback.length < 10 || feedback.length > 1000) {
            showNotification('Review feedback must contain 10 to 1000 characters.', 'error');
            return;
        }
    }

    try {
        const { data, error } = await window.sbClient.rpc(
            'super_admin_review_organization_affiliation_application',
            {
                p_application_id: applicationId,
                p_decision: decision,
                p_feedback: feedback
            }
        );
        if (error) throw error;
        const result = Array.isArray(data) ? data[0] : data;
        if (decision === 'approve' && result?.affiliation_id) {
            showNotification('Directory-only affiliation approved. No church, membership or financial records were transferred.', 'success');
        } else if (decision === 'request_changes') {
            showNotification('Changes requested. The source Owner may revise and resubmit; the network Owner must consent again.', 'success');
        } else {
            showNotification('The affiliation was rejected and the decision was recorded.', 'success');
        }
        await loadPendingOrganizationAffiliations();
    } catch (error) {
        console.error('Organisation affiliation review failed:', error);
        showNotification(error?.message || 'The affiliation review could not be saved.', 'error');
    }
}

async function reviewOrganizationBranchApplication(applicationId, decision) {
    const application = pendingOrganizationBranchApplications.find(item => item.application_id === applicationId);
    if (!application) {
        showNotification('The selected branch application could not be found. Refresh the list and try again.', 'error');
        return;
    }

    let feedback = null;
    if (decision === 'approve') {
        const summary = `Approve "${application.branch_name}" as an additional branch of "${application.organization_name}"? This creates the branch inside that existing organisation, preserves its current billing account and issues a new member join code. It does not create a second Organization Owner.`;
        if (!window.confirm(summary)) return;
    } else {
        const promptText = decision === 'reject'
            ? 'Enter the reason for rejecting this branch application (10–1000 characters):'
            : 'Enter the changes required before this branch can be approved (10–1000 characters):';
        feedback = window.prompt(promptText);
        if (feedback === null) return;
        feedback = feedback.trim();
        if (feedback.length < 10 || feedback.length > 1000) {
            showNotification('Review feedback must contain 10 to 1000 characters.', 'error');
            return;
        }
    }

    try {
        const { data, error } = await window.sbClient.rpc(
            'super_admin_review_organization_branch_registration_application',
            {
                p_application_id: applicationId,
                p_decision: decision,
                p_feedback: feedback
            }
        );
        if (error) throw error;
        const result = Array.isArray(data) ? data[0] : data;
        if (decision === 'approve' && result?.join_code) {
            showNotification(`Branch approved. New member join code: ${result.join_code}`, 'success');
        } else if (decision === 'request_changes') {
            showNotification('Changes requested. The organisation Owner can review the feedback in Organization Governance.', 'success');
        } else {
            showNotification('The branch application was rejected and the decision was recorded.', 'success');
        }
        await loadPendingOrganizationBranchApplications();
        await loadAllUsersAndChurches();
    } catch (error) {
        console.error('Organisation branch application review failed:', error);
        showNotification(error?.message || 'The branch application review could not be saved.', 'error');
    }
}

function renderPendingChurchesTable(churches) {
    const tbody = document.getElementById('super-admin-churches-tbody');
    if (!tbody) return;

    if (!churches || churches.length === 0) {
        tbody.innerHTML = `<tr><td colspan="5" class="px-6 py-8 text-center text-gray-500 italic bg-gray-50">No church applications are currently awaiting review.</td></tr>`;
        return;
    }

    tbody.innerHTML = churches.map(church => {
        const submittedAt = church.submitted_at ? new Date(church.submitted_at) : null;
        const dateStr = submittedAt && !Number.isNaN(submittedAt.getTime())
            ? submittedAt.toLocaleString('en-UG', { timeZone: 'Africa/Kampala', dateStyle: 'medium', timeStyle: 'short' })
            : 'Date unavailable';
        const status = String(church.status || church.subscription_status || 'pending').replace(/_/g, ' ');
        const statusColor = status === 'approved' ? 'bg-green-100 text-green-800'
            : status === 'rejected' ? 'bg-red-100 text-red-800'
            : status === 'changes requested' ? 'bg-amber-100 text-amber-800'
            : 'bg-amber-100 text-amber-800';
        const applicantName = church.applicant_full_name || 'Applicant name not available';
        const applicantEmail = church.applicant_email || 'Email not available';
        const applicantPhone = church.applicant_phone || 'Phone not provided';
        const applicantState = church.applicant_is_blocked ? 'Blocked'
            : church.applicant_profile_status || 'Status unavailable';
        const organization = church.organization_application;
        const organizationTypeLabels = {
            denomination: 'Denomination',
            church_network: 'Church network',
            ministry_network: 'Ministry network',
            faith_based_organization: 'Faith-based organisation',
            other: 'Other organisation'
        };
        const organizationSummary = organization
            ? `<div class="mt-2 rounded-lg border border-blue-100 bg-blue-50 px-2.5 py-2 text-[11px] text-blue-900"><strong>Organisation application:</strong> ${escapeHTML(organization.organization_name || 'Unnamed organisation')} · ${escapeHTML(organizationTypeLabels[organization.organization_type] || 'Organisation')}</div>`
            : '<div class="mt-1 text-[11px] text-slate-400">Independent church registration</div>';

        return `
            <tr class="hover:bg-gray-50 transition-colors">
                <td class="px-6 py-4">
                    <div class="flex items-center space-x-3">
                        <div class="w-10 h-10 rounded-full bg-amber-100 text-amber-700 font-bold flex items-center justify-center text-base flex-shrink-0">
                            ⛪
                        </div>
                        <div>
                            <div class="text-sm font-bold text-gray-900">${escapeHTML(church.name)}</div>
                            <div class="text-xs text-gray-500">${escapeHTML(church.location || church.address || 'Location not specified')}</div>
                            ${organizationSummary}
                            <div class="mt-1 text-[11px] text-gray-400">${escapeHTML(church.country_code || 'Country missing')} · ${escapeHTML(church.billing_currency || 'Currency missing')}</div>
                        </div>
                    </div>
                </td>
                <td class="px-6 py-4 whitespace-nowrap text-sm text-gray-700">
                    <div class="font-semibold">${escapeHTML(applicantName)}</div>
                    <div class="text-xs text-gray-500">${escapeHTML(applicantEmail)}</div>
                    <div class="text-xs text-gray-500">${escapeHTML(applicantPhone)}</div>
                    <div class="text-[11px] text-gray-400">${escapeHTML(applicantState)} · ${church.applicant_is_verified ? 'Profile verified' : 'Profile not verified'}</div>
                </td>
                <td class="px-6 py-4 whitespace-nowrap text-xs text-gray-500">${dateStr}</td>
                <td class="px-6 py-4 whitespace-nowrap">
                    <span class="px-2.5 py-1 inline-flex text-xs font-bold rounded-full ${statusColor}">${escapeHTML(status.toUpperCase())}</span>
                </td>
                <td class="px-6 py-4 whitespace-nowrap text-right text-sm font-medium">
                    <div class="flex items-center justify-end space-x-2">
                        <button onclick="openChurchReviewModal('${church.id}')" class="bg-indigo-50 hover:bg-indigo-100 text-indigo-700 text-xs px-3 py-2 rounded-lg font-semibold transition">
                            <i class="fas fa-eye mr-1"></i> Review
                        </button>
                        <button onclick="requestChangesChurchApplication('${church.id}')" class="bg-amber-50 hover:bg-amber-100 text-amber-700 text-xs px-3 py-2 rounded-lg font-semibold border border-amber-200 transition">
                            <i class="fas fa-edit mr-1"></i> Changes
                        </button>
                        <button onclick="approveChurchApplication('${church.id}')" class="bg-green-600 hover:bg-green-700 text-white text-xs px-3 py-2 rounded-lg font-semibold shadow transition">
                            <i class="fas fa-check mr-1"></i> Approve
                        </button>
                        <button onclick="rejectChurchApplication('${church.id}')" class="bg-red-50 hover:bg-red-600 text-red-600 hover:text-white text-xs px-3 py-2 rounded-lg font-semibold border border-red-200 transition">
                            <i class="fas fa-times mr-1"></i> Reject
                        </button>
                    </div>
                </td>
            </tr>
        `;
    }).join('');
}

async function openChurchReviewModal(churchId) {
    const church = pendingChurchesData.find(c => c.id === churchId) || allChurchesMap[churchId];
    if (!church) {
        alert("Church details not found in local state.");
        return;
    }

    // Create modal dynamically
    const existingModal = document.getElementById('church-review-modal');
    if (existingModal) existingModal.remove();

    // The Foundation RPC returns applicant identity fields directly; churches has
    // applicant_user_id, not the legacy admin_user_id column.
    const applicantName = church.applicant_full_name || 'Not linked / Unknown';
    const applicantEmail = church.applicant_email || 'No email';
    const applicantUserId = church.applicant_user_id || null;
    const applicantPhone = church.applicant_phone || 'Not provided';
    const applicantState = church.applicant_is_blocked ? 'Blocked' : (church.applicant_profile_status || 'Unknown');
    const organization = church.organization_application || null;
    const organizationTypeLabels = {
        denomination: 'Denomination',
        church_network: 'Church network',
        ministry_network: 'Ministry network',
        faith_based_organization: 'Faith-based organisation',
        other: 'Other organisation'
    };
    const organizationReviewHtml = organization ? `
        <div class="border-t border-blue-100 pt-3">
            <h5 class="mb-2 flex items-center gap-1.5 text-sm font-bold text-blue-950"><i class="fas fa-sitemap text-blue-600"></i> Parent Organisation Application</h5>
            <div class="space-y-1 rounded-xl border border-blue-100 bg-blue-50 p-4 text-sm text-blue-950">
                <p><strong>Registered name:</strong> ${escapeHTML(organization.organization_name || 'Not provided')}</p>
                <p><strong>Organisation type:</strong> ${escapeHTML(organizationTypeLabels[organization.organization_type] || 'Not provided')}</p>
                <p><strong>Registration reference:</strong> ${escapeHTML(organization.registration_number || 'Not provided')}</p>
                <p><strong>Authorised representative:</strong> ${escapeHTML(organization.representative_full_name || 'Not provided')}</p>
                <p><strong>Official website:</strong> ${escapeHTML(organization.website_url || 'Not provided')}</p>
                <p><strong>Representative position:</strong> ${escapeHTML(organization.representative_title || 'Not provided')}</p>
                <p><strong>Organisation review state:</strong> ${escapeHTML(String(organization.application_status || 'pending').replace(/_/g, ' ').toUpperCase())}</p>
            </div>
        </div>
    ` : '';
    const documentRows = (church.documents || []).map(document => {
        const type = document.document_type === 'registration_certificate' ? 'Registration certificate'
            : document.document_type === 'authorization_letter' ? 'Authorisation letter' : 'Other evidence';
        const size = Number(document.file_size_bytes || 0);
        const sizeLabel = size >= 1048576 ? `${(size / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(size / 1024))} KB`;
        return `<div class="flex items-center justify-between gap-3 rounded-lg border border-gray-200 p-3"><div class="min-w-0"><p class="truncate text-sm font-semibold text-gray-800">${escapeHTML(document.original_filename || type)}</p><p class="text-xs text-gray-500">${escapeHTML(type)} · ${sizeLabel}</p></div><button type="button" onclick="openChurchApplicationDocument('${escapeHTML(document.id)}')" class="shrink-0 rounded-lg bg-indigo-50 px-3 py-2 text-xs font-semibold text-indigo-700 hover:bg-indigo-100">Open securely</button></div>`;
    }).join('');
    const historyRows = (church.history || []).map(event => {
        const when = event.occurred_at ? new Date(event.occurred_at).toLocaleString('en-UG', { timeZone: 'Africa/Kampala', dateStyle: 'medium', timeStyle: 'short' }) : 'Date unavailable';
        const type = String(event.event_type || 'application_status_updated').replace(/_/g, ' ');
        const feedback = event.new_feedback ? `<p class="mt-1 text-xs text-gray-600">${escapeHTML(event.new_feedback)}</p>` : '';
        const transition = event.previous_status || event.new_status
            ? `${escapeHTML(event.previous_status || 'New')} → ${escapeHTML(event.new_status || 'Updated')}` : '';
        return `<div class="border-l-2 border-indigo-200 pl-3 py-1"><p class="text-xs font-semibold text-gray-800">${escapeHTML(type)}</p><p class="text-[11px] text-gray-500">${escapeHTML(when)}${transition ? ` · ${transition}` : ''}</p>${feedback}</div>`;
    }).join('');
    const modal = document.createElement('div');
    modal.id = 'church-review-modal';
    modal.className = 'fixed inset-0 z-50 flex items-center justify-center bg-black/60 backdrop-blur-sm p-4';
    modal.innerHTML = `
        <div class="bg-white rounded-2xl shadow-2xl max-w-lg w-full overflow-hidden border border-gray-200 animate-fadeIn">
            <div class="bg-indigo-700 text-white px-6 py-4 flex justify-between items-center">
                <h3 class="text-lg font-bold flex items-center gap-2">
                    <i class="fas fa-church text-yellow-300"></i> ${organization ? 'Organisation & Primary Branch Review' : 'Church Application Review'}
                </h3>
                <button onclick="document.getElementById('church-review-modal').remove()" class="text-indigo-200 hover:text-white text-xl font-bold">&times;</button>
            </div>
            <div class="p-6 space-y-4 max-h-[70vh] overflow-y-auto">
                <div class="flex items-center space-x-4 pb-4 border-b border-gray-100">
                    <div class="w-14 h-14 rounded-2xl bg-indigo-50 text-indigo-700 font-bold flex items-center justify-center text-2xl flex-shrink-0">
                        ${church.logo_url ? `<img src="${escapeHTML(church.logo_url)}" class="w-full h-full object-cover rounded-2xl" />` : '⛪'}
                    </div>
                    <div>
                        <h4 class="text-xl font-bold text-gray-900">${escapeHTML(church.name)}</h4>
                        <p class="text-sm text-gray-500"><i class="fas fa-map-marker-alt mr-1 text-red-500"></i> ${escapeHTML(church.location || church.address || 'Not specified')}</p>
                    </div>
                </div>

                <div class="grid grid-cols-2 gap-4 bg-gray-50 p-4 rounded-xl text-sm">
                    <div>
                        <span class="block text-xs font-semibold text-gray-400 uppercase">Join Code</span>
                        <span class="font-bold text-gray-800">Released only after approval</span>
                    </div>
                    <div>
                        <span class="block text-xs font-semibold text-gray-400 uppercase">Registration Date</span>
                        <span class="font-bold text-gray-800">${church.created_at ? new Date(church.created_at).toLocaleDateString() : 'N/A'}</span>
                    </div>
                    <div>
                        <span class="block text-xs font-semibold text-gray-400 uppercase">Street Address</span>
                        <span class="font-bold text-gray-800">${escapeHTML(church.address || 'N/A')}</span>
                    </div>
                    <div>
                        <span class="block text-xs font-semibold text-gray-400 uppercase">Current Status</span>
                        <span class="font-bold text-amber-600">${escapeHTML((church.status || church.subscription_status || 'Pending').toUpperCase())}</span>
                    </div>
                </div>

                ${organizationReviewHtml}

                <div class="border-t border-gray-100 pt-3">
                    <h5 class="text-sm font-bold text-gray-900 mb-2 flex items-center gap-1.5"><i class="fas fa-user-shield text-purple-600"></i> Applicant Leader Information</h5>
                    <div class="bg-purple-50/50 p-4 rounded-xl text-sm space-y-1">
                        <p><strong>Name:</strong> ${escapeHTML(applicantName)}</p>
                        <p><strong>Email:</strong> ${escapeHTML(applicantEmail)}</p>
                        <p><strong>Contact number:</strong> ${escapeHTML(applicantPhone)}</p>
                        <p><strong>Profile:</strong> ${escapeHTML(applicantState)} · ${church.applicant_is_verified ? 'Profile verified' : 'Profile not verified'}</p>
                        <p><strong>Billing:</strong> ${escapeHTML(church.country_code || 'Country missing')} · ${escapeHTML(church.billing_currency || 'Currency missing')}</p>
                        <p><strong>User ID:</strong> <span class="font-mono text-xs text-gray-600">${escapeHTML(applicantUserId || 'N/A')}</span></p>
                    </div>
                </div>

                <div class="border-t border-gray-100 pt-3 space-y-2">
                    <h5 class="text-sm font-bold text-gray-900">Supporting evidence</h5>
                    ${documentRows || '<p class="text-xs text-gray-500">No supporting documents have been attached.</p>'}
                </div>

                <div class="border-t border-gray-100 pt-3 space-y-2">
                    <h5 class="text-sm font-bold text-gray-900">Application review history</h5>
                    ${historyRows || '<p class="text-xs text-gray-500">No historical status changes are recorded for this application yet.</p>'}
                </div>
            </div>
            <div class="bg-gray-50 px-6 py-4 border-t border-gray-200 flex justify-end space-x-3">
                <button onclick="document.getElementById('church-review-modal').remove()" class="px-4 py-2 bg-gray-200 hover:bg-gray-300 text-gray-700 rounded-xl text-sm font-medium transition">Close</button>
                <button onclick="rejectChurchApplication('${church.id}'); document.getElementById('church-review-modal').remove();" class="px-4 py-2 bg-red-600 hover:bg-red-700 text-white rounded-xl text-sm font-semibold transition">Reject Application</button>
                <button onclick="approveChurchApplication('${church.id}'); document.getElementById('church-review-modal').remove();" class="px-4 py-2 bg-green-600 hover:bg-green-700 text-white rounded-xl text-sm font-semibold transition shadow">${organization ? 'Approve Organisation & Primary Branch' : 'Approve & Activate Church'}</button>
            </div>
        </div>
    `;
    document.body.appendChild(modal);
}

async function openChurchApplicationDocument(documentId) {
    // Open synchronously within the click gesture. Opening only after the
    // signed-URL request completes can be blocked by browser popup protection.
    const documentTab = window.open('about:blank', '_blank');
    if (!documentTab) {
        showNotification('Allow pop-ups for this site to open the supporting document.', 'error');
        return;
    }
    documentTab.opener = null;

    try {
        const { data: documentRecord, error } = await window.sbClient
            .from('church_application_documents')
            .select('storage_path, original_filename')
            .eq('id', documentId)
            .maybeSingle();
        if (error) throw error;
        if (!documentRecord?.storage_path) throw new Error('The document record was not found or is not accessible.');

        const { data, error: signedError } = await window.sbClient.storage
            .from('church-application-documents')
            .createSignedUrl(documentRecord.storage_path, 300);
        if (signedError) throw signedError;
        if (!data?.signedUrl) throw new Error('A secure document link was not returned.');
        documentTab.location.href = data.signedUrl;
    } catch (error) {
        documentTab.close();
        showNotification(error.message || 'The supporting document could not be opened.', 'error');
    }
}

async function approveChurchApplication(churchId) {
    const church = pendingChurchesData.find(item => item.id === churchId);
    const confirmation = church?.organization_application
        ? "Approve this parent organisation and its primary church branch? This will activate the organisation workspace, assign the initial Organisation Owner and primary-branch Church Admin, and release the primary church join code."
        : "Are you sure you want to approve this church? This will activate the church workspace, authorize the leader, and release the church join code.";
    if (!confirm(confirmation)) return;

    try {
        const { error } = await window.sbClient.rpc('approve_church_application', {
            p_church_id: churchId
        });

        if (error) throw error;

        showNotification("Church approved. The applicant has been notified and the 60-day trial and first Church Admin access are active.", "success");
        await loadPendingChurches();
        await loadAllUsersAndChurches();
    } catch (err) {
        showNotification("Failed to approve church application: " + err.message, "error");
    }
}

async function rejectChurchApplication(churchId) {
    const reason = prompt("Enter the reason for rejection (10–1000 characters):", "Application requirements not fully met.");
    if (reason === null) return;
    if (reason.trim().length < 10 || reason.trim().length > 1000) {
        showNotification("The rejection reason must contain 10 to 1000 characters.", "error");
        return;
    }

    try {
        const { error } = await window.sbClient.rpc('reject_church_application', {
            p_church_id: churchId,
            p_feedback: reason || null
        });

        if (error) throw error;

        showNotification("Church application rejected successfully.", "success");
        await loadPendingChurches();
        await loadAllUsersAndChurches();
    } catch (err) {
        showNotification("Failed to reject church application: " + err.message, "error");
    }
}

async function requestChangesChurchApplication(churchId) {
    const feedback = prompt("Enter the requested changes for the applicant (10–1000 characters):", "Please update your church address and attach the required supporting documents.");
    if (feedback === null) return;
    if (feedback.trim().length < 10 || feedback.trim().length > 1000) {
        showNotification("Requested changes must contain 10 to 1000 characters.", "error");
        return;
    }

    try {
        const { error } = await window.sbClient.rpc('request_changes_church_application', {
            p_church_id: churchId,
            p_feedback: feedback
        });

        if (error) throw error;

        showNotification("Changes requested. An in-app notification has been sent to the applicant.", "success");
        await loadPendingChurches();
        await loadAllUsersAndChurches();
    } catch (err) {
        showNotification("Failed to request changes: " + err.message, "error");
    }
}
function showNotification(message, type = 'success') {
    const existing = document.getElementById('toast-notification');
    if (existing) existing.remove();

    const toast = document.createElement('div');
    toast.id = 'toast-notification';
    toast.className = `fixed bottom-5 right-5 z-50 px-6 py-3 rounded-xl shadow-xl text-white font-medium flex items-center space-x-2 transition-all duration-300 ${type === 'success' ? 'bg-indigo-600' : 'bg-red-600'}`;
    toast.innerHTML = `<span>${type === 'success' ? '✅' : '⚠️'}</span><span>${escapeHTML(message)}</span>`;
    
    document.body.appendChild(toast);
    setTimeout(() => {
        toast.classList.add('opacity-0', 'translate-y-2');
        setTimeout(() => toast.remove(), 300);
    }, 3500);
}

document.addEventListener('DOMContentLoaded', initSuperAdmin);