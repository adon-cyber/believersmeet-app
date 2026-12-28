/**
 * BelieversMeet Fellowship Connect
 * Dedicated workspace for member discovery and secure connection requests.
 * All member discovery uses the approved get_chat_directory projection.
 */
(() => {
    let loggedInUser = null;
    let currentUserProfile = null;
    let discoveryProfiles = [];
    let sameChurchProfiles = [];
    let otherChurchProfiles = [];
    let approvedChurches = [];
    let fellowshipScope = 'same';
    let currentDiscoveryIndex = 0;
    let renderGeneration = 0;

    const client = () => window.sbClient || window.supabaseClient || window.supabase;
    const isLeadershipRole = role =>
        ['admin', 'super_admin', 'super-admin', 'church_admin', 'leader'].includes(String(role || '').toLowerCase());

    function escapeHTML(value) {
        if (value === null || value === undefined) return '';
        return String(value).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;');
    }

    function showFeedback(message, success = false) {
        const feedback = document.getElementById('fellowship-connect-feedback');
        if (!feedback) return;
        if (!message) {
            feedback.className = 'hidden';
            feedback.textContent = '';
            return;
        }
        feedback.textContent = message;
        feedback.className = success
            ? 'rounded-xl border border-emerald-200 bg-emerald-50 px-4 py-3 text-sm text-emerald-800'
            : 'rounded-xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-900';
    }

    async function waitForClient() {
        let attempts = 0;
        while (!client() && attempts < 30) {
            await new Promise(resolve => setTimeout(resolve, 200));
            attempts++;
        }
        return client();
    }

    async function initializeFellowshipConnect() {
        const db = await waitForClient();
        if (!db) {
            showFeedback('BelieversMeet could not connect. Refresh the page and try again.');
            document.body.style.display = 'flex';
            return;
        }
        try {
            const { data: authData, error: authError } = await db.auth.getUser();
            if (authError) throw authError;
            loggedInUser = authData?.user;
            if (!loggedInUser) {
                window.location.replace('login.html');
                return;
            }

            const { data: profile, error: profileError } = await db.from('profiles')
                .select('id, full_name, role, church_id, status, is_blocked')
                .eq('id', loggedInUser.id)
                .maybeSingle();
            if (profileError) throw profileError;
            if (!profile) {
                showFeedback('Your member profile could not be loaded. Please contact your church administrator.');
                document.body.style.display = 'flex';
                return;
            }

            if (profile.status !== 'active' || profile.is_blocked === true) {
                showFeedback('Your account must be active to use Fellowship Connect.');
                document.body.style.display = 'flex';
                return;
            }

            currentUserProfile = profile;
            document.body.style.display = 'flex';
            await loadDiscoveryProfiles();
        } catch (error) {
            console.error('Fellowship Connect initialization failed:', error);
            showFeedback('We could not load Fellowship Connect. Please refresh and try again.');
            document.body.style.display = 'flex';
        }
    }

    async function loadDiscoveryProfiles() {
        const db = client();
        if (!db || !currentUserProfile || !loggedInUser) return;

        const container = document.getElementById('discovery-card-container');
        renderGeneration++;

        if (!currentUserProfile.church_id || currentUserProfile.church_id === 'global-fellowship') {
            if (container) {
                container.innerHTML = `
                    <div class="max-w-lg py-8 text-center">
                        <div class="mb-3 text-3xl" aria-hidden="true">⛪</div>
                        <h3 class="text-base font-bold text-slate-900">Join a church to discover members</h3>
                        <p class="mt-1 text-sm text-slate-500">Fellowship Connect shows active members from your own church community.</p>
                        <a href="join-church.html" class="mt-4 inline-flex rounded-xl bg-blue-600 px-4 py-2 text-sm font-bold text-white hover:bg-blue-700">Find or join a church</a>
                    </div>`;
            }
            showFeedback('Link your account to a church before discovering members.');
            return;
        }

        if (container) container.innerHTML = '<p class="text-sm text-slate-500">Loading fellowship profiles...</p>';

        try {
            // Use the approved directory projection. Do not read other members'
            // profiles directly; profiles RLS intentionally limits member visibility.
            const [sameResult, otherResult, churchesResult] = await Promise.all([
                db.rpc('get_chat_directory', { p_same_church: true }),
                db.rpc('get_chat_directory', { p_same_church: false }),
                db.from('church_directory').select('id, name, logo_url').order('name')
            ]);
            if (sameResult.error) throw sameResult.error;
            if (otherResult.error) throw otherResult.error;
            sameChurchProfiles = Array.isArray(sameResult.data) ? sameResult.data : [];
            otherChurchProfiles = Array.isArray(otherResult.data) ? otherResult.data : [];
            approvedChurches = Array.isArray(churchesResult.data) ? churchesResult.data : [];
            const churchMap = new Map(approvedChurches.map(church => [church.id, church]));
            sameChurchProfiles = sameChurchProfiles.map(member => ({...member, church_name: churchMap.get(member.church_id)?.name || 'Your church'}));
            otherChurchProfiles = otherChurchProfiles.map(member => ({...member, church_name: churchMap.get(member.church_id)?.name || 'Approved church'}));
            discoveryProfiles = sameChurchProfiles;

            const cellSelect = document.getElementById('discovery-filter-cell');
            if (cellSelect) {
                const cells = [...new Set([...sameChurchProfiles, ...otherChurchProfiles].map(profile => profile.home_cell).filter(Boolean))]
                    .sort((a, b) => String(a).localeCompare(String(b)));
                cellSelect.innerHTML = '<option value="All">All home cells</option>' +
                    cells.map(cell => `<option value="${escapeHTML(cell)}">${escapeHTML(cell)}</option>`).join('');
            }

            currentDiscoveryIndex = 0;
            showFeedback('');
            renderCurrentDiscoveryCard();
        } catch (error) {
            console.error('Unable to load Fellowship Connect profiles:', error);
            if (container) container.innerHTML = '<p class="py-8 text-center text-sm text-slate-500">Fellowship profiles are temporarily unavailable. Please try again.</p>';
            showFeedback('We could not load fellowship profiles. Please try again.');
        }
    }

    function getFilteredProfiles() {
        const cellFilter = document.getElementById('discovery-filter-cell')?.value || 'All';
        const roleFilter = document.getElementById('discovery-filter-role')?.value || 'All';
        const search = (document.getElementById('fellowship-search')?.value || '').trim().toLowerCase();
        discoveryProfiles = fellowshipScope === 'same' ? sameChurchProfiles : otherChurchProfiles;
        return discoveryProfiles.filter(profile => {
            const matchesCell = cellFilter === 'All' || profile.home_cell === cellFilter;
            const leader = isLeadershipRole(profile.role);
            const matchesRole = roleFilter === 'All' ||
                (roleFilter === 'Leadership' && leader) ||
                (roleFilter === 'Member' && !leader);
            const matchesSearch = !search || String(profile.full_name || '').toLowerCase().includes(search) || String(profile.church_name || '').toLowerCase().includes(search);
            return matchesCell && matchesRole && matchesSearch;
        });
    }

    async function renderCurrentDiscoveryCard() {
        const container = document.getElementById('discovery-card-container');
        if (!container) return;
        const renderId = ++renderGeneration;
        const filtered = getFilteredProfiles();

        if (filtered.length === 0) {
            const emptyHeading = discoveryProfiles.length === 0
                ? 'No other active members are available yet'
                : 'No profiles match these filters';
            const emptyDescription = discoveryProfiles.length === 0
                ? 'When other active members join your church community, they will appear here.'
                : 'Try another home cell or member type.';
            container.innerHTML = `<div class="max-w-lg py-8 text-center"><div class="mb-3 text-3xl" aria-hidden="true">🌿</div><h3 class="text-base font-bold text-slate-900">${emptyHeading}</h3><p class="mt-1 text-sm text-slate-500">${emptyDescription}</p></div>`;
            return;
        }
        if (currentDiscoveryIndex >= filtered.length) {
            container.innerHTML = `<div class="max-w-lg py-8 text-center"><div class="mb-3 text-3xl" aria-hidden="true">🌿</div><h3 class="text-base font-bold text-slate-900">You have viewed all available profiles</h3><p class="mt-1 text-sm text-slate-500">Restart discovery to view them again.</p><button type="button" onclick="restartFellowshipDiscovery()" class="mt-4 rounded-xl bg-blue-600 px-4 py-2 text-sm font-bold text-white hover:bg-blue-700">Restart discovery</button></div>`;
            return;
        }

        const profile = filtered[currentDiscoveryIndex];
        const connectionState = String(profile.connection_status || 'none').toLowerCase();
        const requesterId = profile.connection_requester_id || '';

        if (renderId !== renderGeneration || getFilteredProfiles()[currentDiscoveryIndex]?.id !== profile.id) return;

        const rawAvatar = typeof profile.avatar_url === 'string' && /^https?:\/\//i.test(profile.avatar_url) ? profile.avatar_url : '';
        const avatarUrl = rawAvatar || `https://ui-avatars.com/api/?name=${encodeURIComponent(profile.full_name || 'Believer')}&background=2563eb&color=fff`;
        let actionButton = `<button type="button" onclick="sendFellowshipConnectionRequest('${escapeHTML(profile.id)}', this)" class="rounded-xl bg-blue-600 px-6 py-2 text-xs font-bold text-white shadow-sm transition hover:bg-blue-700">Connect</button>`;
        if (connectionState === 'pending' && requesterId === loggedInUser.id) actionButton = '<button type="button" disabled class="cursor-not-allowed rounded-xl border border-amber-200 bg-amber-50 px-5 py-2 text-xs font-semibold text-amber-800">Request Pending</button>';
        else if (connectionState === 'accepted') actionButton = '<button type="button" disabled class="cursor-not-allowed rounded-xl bg-emerald-600 px-5 py-2 text-xs font-bold text-white">Connected</button>';
        else if (connectionState === 'pending') actionButton = '<button type="button" disabled class="cursor-not-allowed rounded-xl border border-blue-200 bg-blue-50 px-5 py-2 text-xs font-semibold text-blue-800">Review request in My Profile</button>';
        else if (connectionState === 'rejected_sent') actionButton = `<button type="button" onclick="sendFellowshipConnectionRequest('${escapeHTML(profile.id)}', this)" class="rounded-xl bg-amber-600 px-5 py-2 text-xs font-bold text-white hover:bg-amber-700">Resend request</button>`;
        else if (connectionState === 'rejected_received') actionButton = '<button type="button" disabled class="cursor-not-allowed rounded-xl bg-slate-100 px-5 py-2 text-xs font-semibold text-slate-500">Request declined</button>';

        container.innerHTML = `
            <article class="bm-connect-profile w-full max-w-3xl bg-white p-5 sm:p-6">
                <div class="flex flex-col items-center gap-5 sm:flex-row">
                    <img src="${escapeHTML(avatarUrl)}" alt="Profile photo for ${escapeHTML(profile.full_name || 'Believer')}" class="h-24 w-24 shrink-0 rounded-full border-4 border-blue-50 object-cover sm:h-32 sm:w-32" loading="lazy">
                    <div class="min-w-0 flex-1 text-center sm:text-left">
                        <div class="flex flex-col gap-1 sm:flex-row sm:items-center sm:justify-between">
                            <h3 class="text-lg font-extrabold text-slate-900">${escapeHTML(profile.full_name || 'Believer')}</h3>
                            <span class="inline-flex self-center rounded-full bg-blue-50 px-3 py-1 text-xs font-semibold text-blue-800 sm:self-auto">${isLeadershipRole(profile.role) ? 'Leadership' : 'Fellowship Member'}</span>
                        </div>
                        <p class="mt-2 text-xs text-slate-600">${escapeHTML(profile.church_name || 'Approved church')}</p>
                        ${profile.home_cell ? `<p class="mt-2 text-xs text-slate-600">Home cell: <strong class="text-slate-800">${escapeHTML(profile.home_cell)}</strong></p>` : ''}
                        <p class="mt-3 text-sm italic leading-6 text-slate-700">${escapeHTML(profile.bio || 'Seeking fellowship and spiritual growth in the body of Christ.')}</p>
                        ${profile.favorite_scripture ? `<div class="mt-3 rounded-lg border-l-2 border-blue-500 bg-blue-50 p-3 text-left text-xs text-blue-900">📖 ${escapeHTML(profile.favorite_scripture)}</div>` : ''}
                        <div class="mt-5 flex flex-wrap justify-center gap-2 sm:justify-start">
                            <button type="button" onclick="passFellowshipProfile()" class="rounded-xl border border-slate-200 bg-slate-50 px-5 py-2 text-xs font-bold text-slate-700 transition hover:bg-slate-100">Pass</button>
                            ${actionButton}
                        </div>
                    </div>
                </div>
                <p class="mt-5 border-t border-slate-100 pt-3 text-center text-xs text-slate-500">Profile ${currentDiscoveryIndex + 1} of ${filtered.length}</p>
            </article>`;
    }

    function setFellowshipScope(scope) {
        fellowshipScope = scope === 'other' ? 'other' : 'same';
        document.getElementById('connect-same-church')?.classList.toggle('bg-blue-600', fellowshipScope === 'same');
        document.getElementById('connect-same-church')?.classList.toggle('text-white', fellowshipScope === 'same');
        document.getElementById('connect-same-church')?.classList.toggle('border', fellowshipScope !== 'same');
        document.getElementById('connect-other-churches')?.classList.toggle('bg-blue-600', fellowshipScope === 'other');
        document.getElementById('connect-other-churches')?.classList.toggle('text-white', fellowshipScope === 'other');
        discoveryProfiles = fellowshipScope === 'same' ? sameChurchProfiles : otherChurchProfiles;
        currentDiscoveryIndex = 0;
        renderCurrentDiscoveryCard();
    }

    function applyFellowshipFilters() { currentDiscoveryIndex = 0; renderCurrentDiscoveryCard(); }
    function passFellowshipProfile() { currentDiscoveryIndex++; renderCurrentDiscoveryCard(); }
    function restartFellowshipDiscovery() { currentDiscoveryIndex = 0; renderCurrentDiscoveryCard(); }

    async function sendFellowshipConnectionRequest(receiverId, buttonElement) {
        if (!buttonElement || !receiverId || !loggedInUser) return;
        const originalHtml = buttonElement.innerHTML;
        const originalClass = buttonElement.className;
        buttonElement.disabled = true;
        buttonElement.textContent = 'Sending...';
        try {
            const { data, error } = await client().rpc('request_connection', { p_recipient_id: receiverId });
            if (error) throw error;
            if (!data || !['pending', 'accepted', 'rejected'].includes(data.status)) throw new Error('Request could not be confirmed.');

            if (data.status === 'accepted') {
                buttonElement.textContent = 'Connected';
                buttonElement.className = 'cursor-not-allowed rounded-xl bg-emerald-600 px-5 py-2 text-xs font-bold text-white';
            } else if (data.status === 'pending') {
                buttonElement.textContent = 'Request Pending';
                buttonElement.className = 'cursor-not-allowed rounded-xl border border-amber-200 bg-amber-50 px-5 py-2 text-xs font-semibold text-amber-800';
            } else {
                buttonElement.textContent = 'Request declined';
                buttonElement.className = 'cursor-not-allowed rounded-xl bg-slate-100 px-5 py-2 text-xs font-semibold text-slate-500';
            }
            showFeedback('Your connection request has been processed.', true);
        } catch (error) {
            console.error('Connection request failed:', error);
            buttonElement.disabled = false;
            buttonElement.innerHTML = originalHtml;
            buttonElement.className = originalClass;
            showFeedback('We could not send that connection request. Please try again.');
        }
    }

    window.applyFellowshipFilters = applyFellowshipFilters;
    window.setFellowshipScope = setFellowshipScope;
    window.refreshFellowshipProfiles = loadDiscoveryProfiles;
    window.passFellowshipProfile = passFellowshipProfile;
    window.restartFellowshipDiscovery = restartFellowshipDiscovery;
    window.sendFellowshipConnectionRequest = sendFellowshipConnectionRequest;

    document.addEventListener('DOMContentLoaded', initializeFellowshipConnect);
})();
