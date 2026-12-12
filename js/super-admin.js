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

function setSuperAdminAccessState(state, label) {
    const badge = document.getElementById('super-admin-badge');
    if (!badge) return;
    badge.dataset.state = state;
    badge.textContent = label;
}

async function initSuperAdmin() {
    console.log("Initializing Super Admin Control Center...");
    setSuperAdminAccessState('checking', 'Verifying Super Admin access…');

    try {
        // Wait for Supabase client initialization.
        let attempts = 0;
        while (!window.sbClient && attempts < 20) {
            await new Promise(resolve => setTimeout(resolve, 200));
            attempts++;
        }

        if (!window.sbClient) {
            setSuperAdminAccessState('error', 'Backend connection unavailable');
            console.error("Supabase client initialization timed out.");
            alert("BelieversMeet could not connect to the backend. Please sign in again.");
            window.location.replace('login.html');
            return;
        }

        // Require an authenticated session first.
        const { data: sessionData, error: sessionError } = await window.sbClient.auth.getSession();
        const session = sessionData?.session || null;
        if (sessionError || !session?.user) {
            setSuperAdminAccessState('error', 'Sign-in required');
            console.warn("Unauthorized access or invalid session. Redirecting to login.", sessionError);
            window.location.replace('login.html');
            return;
        }

        const user = session.user;

        // Platform-wide authority is determined only by the private database allowlist.
        const { data: platformAdmin, error: platformAdminError } =
            await window.sbClient.rpc('is_super_admin');
        if (platformAdminError || platformAdmin !== true) {
            setSuperAdminAccessState('error', 'Access not verified');
            console.warn("Platform Admin allowlist check failed. Redirecting.", platformAdminError);
            window.location.replace('login.html');
            return;
        }

        // The allowlisted account must also have its canonical profile.
        const { data: profile, error: profileError } = await window.sbClient
            .from('profiles')
            .select('id,email,role,church_id,full_name')
            .eq('id', user.id)
            .maybeSingle();

        if (profileError || !profile || profile.role !== 'super_admin') {
            setSuperAdminAccessState('error', 'Profile setup required');
            console.error("Platform Admin profile is missing or not provisioned with the canonical role.", profileError);
            alert("Your Platform Admin identity is allowlisted, but its profile is not correctly provisioned. Contact the system administrator.");
            window.location.replace('login.html');
            return;
        }

        currentUserProfile = profile;
        setSuperAdminAccessState('verified', 'Super Admin Verified');
        console.log("Platform Admin verified by the database allowlist.");

        // Load each panel through its existing secured data path.
        await Promise.all([
            loadAllUsersAndChurches(),
            loadPendingChurches(),
            loadViolationReports()
        ]);
        populateChurchDropdowns();
        initializeBroadcastScheduleFields();

        const searchInput = document.getElementById('user-search-input');
        if (searchInput && searchInput.dataset.superAdminBound !== 'true') {
            searchInput.addEventListener('input', event => {
                filterAndRenderUsers(event.target.value);
            });
            searchInput.dataset.superAdminBound = 'true';
        }
    } catch (error) {
        console.error("Super Admin initialization failed:", error);
        setSuperAdminAccessState('error', 'Control center unavailable');
        showNotification(
            'The Super Admin control center could not initialize. Refresh the page and try again.',
            'error'
        );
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
    const targetType = document.getElementById('broadcast-target-type').value;
    const selectedTargetId = document.getElementById('broadcast-church-id').value;
    const title = document.getElementById('broadcast-title').value;
    const content = document.getElementById('broadcast-content').value.trim();
    let schedule;

    try {
        schedule = getBroadcastSchedule();
    } catch (scheduleError) {
        showNotification(scheduleError.message, 'error');
        return;
    }

    if (!title.trim() || !content) {
        showNotification('Enter an announcement title and message.', 'error');
        return;
    }

    if (targetType === 'church' && !selectedTargetId) {
        alert("Please select a target church.");
        return;
    }

    const submitButton = document.getElementById('send-broadcast-btn');
    if (submitButton) submitButton.disabled = true;

    try {
        const { error } = await window.sbClient
            .from('announcements')
            .insert({
                title: title.trim(),
                content,
                sender_id: currentUserProfile.id,
                target_type: targetType,
                target_id: targetType === 'church' ? selectedTargetId : null,
                created_at: new Date().toISOString(),
                starts_at: schedule.starts_at,
                expires_at: schedule.expires_at
            });

        if (error) throw error;

        showNotification("Announcement scheduled successfully. It will stop appearing automatically at its expiry time.", "success");
        const form = document.getElementById('broadcast-form');
        if (form) form.reset();
        initializeBroadcastScheduleFields();
        toggleChurchSelect('all');
    } catch (err) {
        showNotification("Failed to schedule announcement: " + err.message, "error");
    } finally {
        if (submitButton) submitButton.disabled = false;
    }
}

async function loadViolationReports() {
    const container = document.getElementById('violations-list-container');
    const tableTbody = document.getElementById('violations-table-tbody');
    
    if (container) container.innerHTML = `<div class="text-center py-6 text-gray-500 italic">Loading violation reports...</div>`;
    if (tableTbody) tableTbody.innerHTML = `<tr><td colspan="7" class="px-6 py-8 text-center text-gray-500 italic">Loading violation reports table...</td></tr>`;

    try {
        const { data: violations, error } = await window.sbClient
            .rpc('super_admin_list_violation_reports');

        if (error) throw error;

        if (!violations || violations.length === 0) {
            if (container) container.innerHTML = `<div class="text-center py-8 text-gray-500 italic bg-gray-50 rounded-xl border border-dashed border-gray-200">No violation reports found. Platform is fully compliant.</div>`;
            if (tableTbody) tableTbody.innerHTML = `<tr><td colspan="7" class="px-6 py-8 text-center text-gray-500 italic">No violation reports found.</td></tr>`;
            return;
        }

        if (tableTbody) {
            tableTbody.innerHTML = violations.map(v => {
                const reportedName = v.offender_name || v.offender_email || 'Unknown User';
                const reporterName = v.reporter_name || v.reporter_email || 'Anonymous / System';
                const isBlocked = v.offender_is_blocked === true;
                const statusColor = (v.status || 'pending') === 'pending' ? 'bg-red-100 text-red-800' : 'bg-green-100 text-green-800';
                const proofHtml = v.proof_url ? `<a href="${escapeHTML(v.proof_url)}" target="_blank" class="text-indigo-600 hover:text-indigo-900 font-semibold underline flex items-center gap-1">View Proof</a>` : `<span class="text-gray-400 italic">None</span>`;

                return `
                    <tr class="hover:bg-gray-50 transition-colors">
                        <td class="px-6 py-4 whitespace-nowrap text-xs text-gray-500">${new Date(v.created_at).toLocaleDateString()}</td>
                        <td class="px-6 py-4 whitespace-nowrap text-sm font-medium text-gray-900">${escapeHTML(reporterName)}</td>
                        <td class="px-6 py-4 whitespace-nowrap text-sm font-bold text-red-600">${escapeHTML(reportedName)}</td>
                        <td class="px-6 py-4 text-sm text-gray-700">
                            <div class="font-semibold">${escapeHTML(v.reason)}</div>
                            ${v.details ? `<div class="text-xs text-gray-500 truncate max-w-xs">${escapeHTML(v.details)}</div>` : ''}
                        </td>
                        <td class="px-6 py-4 whitespace-nowrap text-sm">${proofHtml}</td>
                        <td class="px-6 py-4 whitespace-nowrap">
                            <span class="px-2.5 py-1 inline-flex text-xs font-bold rounded-full ${statusColor}">${escapeHTML((v.status || 'pending').toUpperCase())}</span>
                        </td>
                        <td class="px-6 py-4 whitespace-nowrap text-right text-sm font-medium">
                            <div class="flex items-center justify-end space-x-2">
                                <button onclick="updateViolationStatus('${v.id}', 'reviewed')" class="bg-gray-100 hover:bg-gray-200 text-gray-700 text-xs px-2.5 py-1.5 rounded-lg font-medium">Review</button>
                                ${v.reported_user_id ? (isBlocked ?
                                    `<button onclick="toggleBlockUser('${v.reported_user_id}', false)" class="bg-green-600 hover:bg-green-700 text-white text-xs px-2.5 py-1.5 rounded-lg font-semibold">Unblock</button>` :
                                    `<button onclick="toggleBlockUser('${v.reported_user_id}', true)" class="bg-red-600 hover:bg-red-700 text-white text-xs px-2.5 py-1.5 rounded-lg font-semibold">Block</button>`
                                ) : `<span class="text-gray-400 text-xs italic">Account no longer available</span>`}
                            </div>
                        </td>
                    </tr>
                `;
            }).join('');
        }
    } catch (err) {
        console.error("Failed to load violations:", err);
        if (container) container.innerHTML = `<div class="text-center py-6 text-red-500 text-sm">Failed to load violations: ${escapeHTML(err.message)}</div>`;
        if (tableTbody) tableTbody.innerHTML = `<tr><td colspan="7" class="px-6 py-6 text-center text-red-500 font-semibold">Error loading violations: ${escapeHTML(err.message)}</td></tr>`;
    }
}

async function updateViolationStatus(violationId, newStatus) {
    try {
        const { error } = await window.sbClient.rpc(
            'super_admin_update_violation_status',
            { p_violation_id: violationId, p_new_status: newStatus }
        );
        if (error) throw error;
        showNotification("Violation report status updated.", "success");
        await loadViolationReports();
    } catch (err) {
        showNotification("Failed to update status: " + err.message, "error");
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
        tbody.innerHTML = `<tr><td colspan="5" class="px-6 py-8 text-center text-gray-500 italic">Loading platform records securely…</td></tr>`;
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

        const { data: profiles, error: profilesError } = await window.sbClient
            .from('profiles')
            .select('id,church_id,role,email,full_name')
            .order('full_name', { ascending: true });

        if (profilesError) throw profilesError;

        allUsersData = profiles || [];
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
        tbody.innerHTML = `<tr><td colspan="5" class="px-6 py-8 text-center text-gray-500 italic">No user profiles found in database.</td></tr>`;
        return;
    }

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
                    <i class="fas fa-church text-yellow-300"></i> Church Application Review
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
                <button onclick="approveChurchApplication('${church.id}'); document.getElementById('church-review-modal').remove();" class="px-4 py-2 bg-green-600 hover:bg-green-700 text-white rounded-xl text-sm font-semibold transition shadow">Approve & Activate Church</button>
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
    if (!confirm("Are you sure you want to approve this church? This will activate the church workspace, authorize the leader, and release the church join code.")) return;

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