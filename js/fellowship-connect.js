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
            // Private incoming requests are intentionally represented by masked
            // null-ID rows for the Pending Requests widget on My Profile only.
            // Do not render those placeholders as discovery cards.
            otherChurchProfiles = Array.isArray(otherResult.data)
                ? otherResult.data.filter(member => member && member.id)
                : [];
            approvedChurches = Array.isArray(churchesResult.data) ? churchesResult.data : [];
            const churchMap = new Map(approvedChurches.map(church => [church.id, church]));
            sameChurchProfiles = sameChurchProfiles.map(member => ({...member, church_name: churchMap.get(member.church_id)?.name || 'Your church'}));
            otherChurchProfiles = otherChurchProfiles.map(member => ({...member, church_name: churchMap.get(member.church_id)?.name || 'Approved church'}));
            discoveryProfiles = fellowshipScope === 'same' ? sameChurchProfiles : otherChurchProfiles;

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
        const verificationFilter = document.getElementById('discovery-filter-verification')?.value || 'All';
        const search = (document.getElementById('fellowship-search')?.value || '').trim().toLowerCase();
        discoveryProfiles = fellowshipScope === 'same' ? sameChurchProfiles : otherChurchProfiles;
        return discoveryProfiles.filter(profile => {
            const verified = profile.is_verified === true;
            const matchesVerification = verificationFilter === 'All' ||
                (verificationFilter === 'Verified' && verified) ||
                (verificationFilter === 'Unverified' && !verified);
            const matchesSearch = !search || String(profile.full_name || '').toLowerCase().includes(search) || String(profile.church_name || '').toLowerCase().includes(search);
            return matchesVerification && matchesSearch;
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
        const rawConnectionState = String(profile.connection_status || 'none').toLowerCase();
        const requesterId = profile.connection_requester_id || '';
        const connectionState = rawConnectionState === 'rejected'
            ? (requesterId === loggedInUser.id ? 'rejected_sent' : 'rejected_received')
            : rawConnectionState;
        const sameChurch = profile.church_id === currentUserProfile.church_id;

        if (renderId !== renderGeneration || getFilteredProfiles()[currentDiscoveryIndex]?.id !== profile.id) return;

        const rawAvatar = typeof profile.avatar_url === 'string' && /^https?:\/\//i.test(profile.avatar_url) ? profile.avatar_url : '';
        const avatarUrl = rawAvatar || `https://ui-avatars.com/api/?name=${encodeURIComponent(profile.full_name || 'Believer')}&background=2563eb&color=fff`;
        const memberId = escapeHTML(profile.id);
        const memberName = escapeHTML(profile.full_name || 'Believer');
        const canMessage = sameChurch || connectionState === 'accepted';

        let actionButton = `<button type="button" onclick="event.stopPropagation(); sendFellowshipConnectionRequest('${memberId}', this)" class="rounded-xl bg-blue-600 px-6 py-2 text-xs font-bold text-white shadow-sm transition hover:bg-blue-700">Connect</button>`;
        if (sameChurch) actionButton = '<span class="inline-flex items-center gap-2 rounded-full bg-emerald-50 px-4 py-2 text-xs font-bold text-emerald-700"><i class="fas fa-people-group"></i> Your church</span>';
        else if (connectionState === 'pending' && requesterId === loggedInUser.id) actionButton = '<span class="inline-flex items-center gap-2 rounded-full bg-amber-50 px-4 py-2 text-xs font-semibold text-amber-800"><i class="fas fa-clock"></i> Request sent</span>';
        else if (connectionState === 'accepted') actionButton = '<span class="inline-flex items-center gap-2 rounded-full bg-emerald-50 px-4 py-2 text-xs font-bold text-emerald-700"><i class="fas fa-check-circle"></i> Connected</span>';
        else if (connectionState === 'pending') actionButton = '<a href="profile.html#pending-requests-section" onclick="event.stopPropagation()" class="inline-flex items-center gap-2 rounded-xl border border-blue-200 bg-blue-50 px-4 py-2 text-xs font-semibold text-blue-800">Review request <i class="fas fa-arrow-right"></i></a>';
        else if (connectionState === 'rejected_sent') actionButton = `<button type="button" onclick="event.stopPropagation(); sendFellowshipConnectionRequest('${memberId}', this)" class="rounded-xl bg-amber-600 px-5 py-2 text-xs font-bold text-white hover:bg-amber-700">Resend request</button>`;
        else if (connectionState === 'rejected_received') actionButton = '<span class="rounded-full bg-slate-100 px-4 py-2 text-xs font-semibold text-slate-500">Request declined</span>';

        const messageButton = canMessage
            ? `<button type="button" onclick="event.stopPropagation(); openFellowshipChat('${memberId}')" class="inline-flex items-center gap-2 rounded-xl bg-indigo-600 px-5 py-2 text-xs font-bold text-white shadow-sm transition hover:bg-indigo-700"><i class="fas fa-comment-dots"></i> Message</button>`
            : '';
        const profileUrl = `member-profile.html?id=${encodeURIComponent(profile.id)}`;

        container.innerHTML = `
            <article
                class="bm-connect-profile w-full max-w-3xl cursor-pointer bg-white p-5 transition hover:border-blue-200 hover:shadow-md focus-within:ring-2 focus-within:ring-blue-200 sm:p-6"
                role="link"
                tabindex="0"
                aria-label="View full profile for ${memberName}"
                onclick="if (!event.target.closest('button,a')) openFellowshipMemberProfile('${memberId}')"
                onkeydown="if ((event.key === 'Enter' || event.key === ' ') && !event.target.closest('button,a')) { event.preventDefault(); openFellowshipMemberProfile('${memberId}'); }"
            >
                <div class="flex flex-col items-center gap-5 sm:flex-row">
                    <img src="${escapeHTML(avatarUrl)}" alt="Profile photo for ${memberName}" class="h-24 w-24 shrink-0 rounded-full border-4 border-blue-50 object-cover sm:h-32 sm:w-32" loading="lazy">
                    <div class="min-w-0 flex-1 text-center sm:text-left">
                        <div class="flex flex-col gap-1 sm:flex-row sm:items-center sm:justify-between">
                            <h3 class="text-lg font-extrabold text-slate-900">${memberName}</h3>
                            ${profile.is_verified === true ? '<span class="inline-flex self-center items-center gap-1 rounded-full bg-blue-50 px-3 py-1 text-xs font-semibold text-blue-800 sm:self-auto"><i class="fas fa-check-circle"></i> Verified</span>' : '<span class="inline-flex self-center rounded-full bg-slate-100 px-3 py-1 text-xs font-semibold text-slate-600 sm:self-auto">Church member</span>'}
                        </div>
                        <p class="mt-2 text-sm text-slate-600">${escapeHTML(profile.church_name || 'Approved church')}</p>
                        <div class="mt-5 flex flex-wrap justify-center gap-2 sm:justify-start">
                            <button type="button" onclick="event.stopPropagation(); passFellowshipProfile()" class="rounded-xl border border-slate-200 bg-slate-50 px-5 py-2 text-xs font-bold text-slate-700 transition hover:bg-slate-100">Pass</button>
                            ${actionButton}
                            ${messageButton}
                            <a href="${profileUrl}" onclick="event.stopPropagation()" class="inline-flex items-center gap-2 rounded-xl border border-slate-200 bg-white px-4 py-2 text-xs font-semibold text-slate-700 transition hover:border-blue-200 hover:text-blue-700"><i class="fas fa-id-card"></i> View full profile</a>
                        </div>
                        ${canMessage ? '<p class="mt-3 text-xs text-emerald-700"><i class="fas fa-lock mr-1"></i>Private chat is available for connected members.</p>' : '<p class="mt-3 text-xs text-slate-500">Open this card to see the member’s full shared profile. Chat becomes available after a connection is accepted.</p>'}
                    </div>
                </div>
                <p class="mt-5 border-t border-slate-100 pt-3 text-center text-xs text-slate-500">Profile ${currentDiscoveryIndex + 1} of ${filtered.length}</p>
            </article>`;

    }

    function setFellowshipScope(scope) {
        fellowshipScope = scope === 'other' ? 'other' : 'same';
        const sameButton = document.getElementById('connect-same-church');
        const otherButton = document.getElementById('connect-other-churches');
        if (sameButton) {
            sameButton.className = fellowshipScope === 'same'
                ? 'rounded-full bg-blue-600 px-4 py-2 text-sm font-bold text-white'
                : 'rounded-full border border-slate-200 bg-white px-4 py-2 text-sm font-semibold text-slate-700 hover:border-blue-200';
            sameButton.setAttribute('aria-pressed', fellowshipScope === 'same' ? 'true' : 'false');
        }
        if (otherButton) {
            otherButton.className = fellowshipScope === 'other'
                ? 'rounded-full bg-blue-600 px-4 py-2 text-sm font-bold text-white'
                : 'rounded-full border border-slate-200 bg-white px-4 py-2 text-sm font-semibold text-slate-700 hover:border-blue-200';
            otherButton.setAttribute('aria-pressed', fellowshipScope === 'other' ? 'true' : 'false');
        }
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

            const accepted = data?.status === 'accepted' || data?.same_church === true;
            const pending = data?.status === 'pending' || data?.request_sent === true;
            if (!accepted && !pending) throw new Error('The connection request could not be confirmed.');

            showFeedback(
                accepted ? 'You are already connected within your church or across churches.' :
                    (data?.resent ? 'Your connection request has been sent again.' : 'Your connection request has been sent.'),
                true
            );
            await loadDiscoveryProfiles();
        } catch (error) {
            console.error('Connection request failed:', error);
            buttonElement.disabled = false;
            buttonElement.innerHTML = originalHtml;
            buttonElement.className = originalClass;
            showFeedback('We could not send that connection request. Please try again.');
        }
    }

    function openFellowshipMemberProfile(userId) {
        if (!userId) return;
        window.location.href = `member-profile.html?id=${encodeURIComponent(userId)}`;
    }

    async function openFellowshipChat(userId) {
        if (!userId || !loggedInUser) return;
        try {
            // Re-check authorization before opening the chat. Same-church members
            // are returned as accepted by the secure chat-contact projection.
            const { data, error } = await client().rpc('get_chat_contact', { p_user_id: userId });
            if (error) throw error;
            const contact = Array.isArray(data) ? data[0] : null;
            if (!contact || contact.connection_status !== 'accepted') {
                showFeedback('Chat is available only to members of your church or after a connection is accepted.');
                return;
            }
            window.location.href = `chat.html?user=${encodeURIComponent(userId)}`;
        } catch (error) {
            console.error('Unable to open private chat:', error);
            showFeedback('We could not verify this connection. Please refresh and try again.');
        }
    }

    window.applyFellowshipFilters = applyFellowshipFilters;
    window.setFellowshipScope = setFellowshipScope;
    window.refreshFellowshipProfiles = loadDiscoveryProfiles;
    window.passFellowshipProfile = passFellowshipProfile;
    window.restartFellowshipDiscovery = restartFellowshipDiscovery;
    window.sendFellowshipConnectionRequest = sendFellowshipConnectionRequest;
    window.openFellowshipMemberProfile = openFellowshipMemberProfile;
    window.openFellowshipChat = openFellowshipChat;

    document.addEventListener('DOMContentLoaded', initializeFellowshipConnect);
})();
