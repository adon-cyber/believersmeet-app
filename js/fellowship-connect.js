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
            await Promise.all([loadDiscoveryProfiles(), loadFellowshipStories()]);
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


    let fellowshipStoryGroups = new Map();
    let currentFellowshipStoryOwner = null;
    let currentFellowshipStoryList = [];
    let currentFellowshipStoryIndex = 0;
    let currentFellowshipStoryObjectUrl = null;
    let fellowshipStoryExpiryTimer = null;
    let fellowshipStoryRefreshTimer = null;
    let fellowshipStoryRenderToken = 0;

    function setFellowshipStoryFeedback(message, success = false) {
        const node = document.getElementById('fellowship-stories-feedback');
        if (!node) return;
        if (!message) {
            node.className = 'hidden';
            node.textContent = '';
            return;
        }
        node.textContent = message;
        node.className = success
            ? 'rounded-xl border border-emerald-200 bg-emerald-50 px-4 py-3 text-sm text-emerald-800'
            : 'rounded-xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-900';
    }

    async function cleanupExpiredFellowshipStories() {
        try {
            const db = client();
            const result = await db.rpc('list_my_expired_fellowship_stories');
            if (result.error) throw result.error;
            for (const expired of (Array.isArray(result.data) ? result.data : [])) {
                if (expired.media_path) {
                    const removal = await db.storage.from('fellowship-stories').remove([expired.media_path]);
                    if (removal.error) {
                        console.warn('Expired story photo cleanup will retry later.', removal.error);
                        continue;
                    }
                }
                const deleted = await db.rpc('delete_fellowship_story', { p_story_id: expired.story_id });
                if (deleted.error) console.warn('Expired story metadata cleanup will retry later.', deleted.error);
            }
        } catch (error) {
            console.warn('Expired story cleanup was deferred.', error);
        }
    }

    async function loadFellowshipStories() {
        const strip = document.getElementById('fellowship-stories-strip');
        if (!strip || !loggedInUser || !currentUserProfile) return;
        if (!currentUserProfile.church_id || currentUserProfile.church_id === 'global-fellowship') {
            strip.innerHTML = '<p class="py-8 text-sm text-slate-500">Join an approved church to share and view connected stories.</p>';
            return;
        }
        try {
            await cleanupExpiredFellowshipStories();
            const result = await client().rpc('get_fellowship_stories');
            if (result.error) throw result.error;
            const stories = Array.isArray(result.data) ? result.data : [];
            fellowshipStoryGroups = new Map();
            for (const story of stories) {
                if (!story || !story.owner_id || !story.story_id) continue;
                const expiry = Date.parse(story.expires_at);
                if (!Number.isFinite(expiry) || expiry <= Date.now()) continue;
                if (!fellowshipStoryGroups.has(story.owner_id)) fellowshipStoryGroups.set(story.owner_id, []);
                fellowshipStoryGroups.get(story.owner_id).push(story);
            }
            for (const group of fellowshipStoryGroups.values()) {
                group.sort((a, b) => Date.parse(a.created_at) - Date.parse(b.created_at));
            }
            renderFellowshipStories();
            if (fellowshipStoryRefreshTimer) clearTimeout(fellowshipStoryRefreshTimer);
            const nextExpiry = stories.reduce((next, story) => {
                const expiry = Date.parse(story.expires_at);
                return Number.isFinite(expiry) && expiry > Date.now() ? Math.min(next, expiry) : next;
            }, Number.POSITIVE_INFINITY);
            if (Number.isFinite(nextExpiry)) {
                fellowshipStoryRefreshTimer = setTimeout(
                    () => loadFellowshipStories(),
                    Math.max(50, nextExpiry - Date.now() + 50)
                );
            }
        } catch (error) {
            console.error('Fellowship stories could not be loaded:', error);
            strip.innerHTML = '<p class="py-8 text-sm text-slate-500">Stories are temporarily unavailable. Please refresh and try again.</p>';
            if (fellowshipStoryRefreshTimer) clearTimeout(fellowshipStoryRefreshTimer);
            fellowshipStoryRefreshTimer = setTimeout(() => loadFellowshipStories(), 60000);
        }
    }

    function renderFellowshipStories() {
        const strip = document.getElementById('fellowship-stories-strip');
        if (!strip) return;
        const parts = [];
        const ownStories = loggedInUser ? fellowshipStoryGroups.get(loggedInUser.id) || [] : [];
        const ownLatest = ownStories.length ? ownStories[ownStories.length - 1] : null;
        const ownAvatar = ownLatest?.owner_avatar_url && /^https?:\/\//i.test(ownLatest.owner_avatar_url)
            ? ownLatest.owner_avatar_url
            : 'https://ui-avatars.com/api/?name=You&background=2563eb&color=fff';
        parts.push(
            '<button type="button" onclick="' + (ownStories.length ? 'openFellowshipStoryGroup(\'' + escapeHTML(loggedInUser.id) + '\')' : 'openFellowshipStoryComposer()') + '" class="flex w-24 shrink-0 flex-col items-center gap-2 rounded-xl p-2 text-center transition hover:bg-blue-50">' +
                '<span class="relative flex h-16 w-16 items-center justify-center rounded-full ' + (ownStories.length ? 'bg-gradient-to-br from-blue-600 to-indigo-700 p-[3px]' : 'border-2 border-dashed border-blue-400 bg-blue-50 text-2xl text-blue-700') + '">' +
                    (ownStories.length ? '<img src="' + escapeHTML(ownAvatar) + '" alt="" class="h-full w-full rounded-full border-2 border-white object-cover">' : '<i class="fas fa-plus"></i>') +
                '</span><span class="text-xs font-semibold text-slate-700">' + (ownStories.length ? 'Your story' : 'Add story') + '</span></button>'
        );
        for (const [ownerId, group] of fellowshipStoryGroups.entries()) {
            if (!group.length || ownerId === loggedInUser?.id) continue;
            const first = group[group.length - 1];
            const name = first.owner_id === loggedInUser.id ? 'Your story' : (first.owner_name || 'BelieversMeet member');
            const avatar = typeof first.owner_avatar_url === 'string' && /^https?:\/\//i.test(first.owner_avatar_url)
                ? first.owner_avatar_url
                : 'https://ui-avatars.com/api/?name=' + encodeURIComponent(name) + '&background=2563eb&color=fff';
            const countLabel = group.length > 1 ? '<span class="absolute -right-1 -top-1 flex h-5 min-w-5 items-center justify-center rounded-full bg-blue-700 px-1 text-[10px] font-bold text-white">' + group.length + '</span>' : '';
            parts.push(
                '<button type="button" onclick="openFellowshipStoryGroup(\'' + escapeHTML(ownerId) + '\')" class="flex w-24 shrink-0 flex-col items-center gap-2 rounded-xl p-2 text-center transition hover:bg-blue-50">' +
                    '<span class="relative flex h-16 w-16 items-center justify-center rounded-full bg-gradient-to-br from-blue-600 to-indigo-700 p-[3px]">' +
                        '<img src="' + escapeHTML(avatar) + '" alt="" class="h-full w-full rounded-full border-2 border-white object-cover">' + countLabel +
                    '</span><span class="w-full truncate text-xs font-semibold text-slate-700">' + escapeHTML(name) + '</span></button>'
            );
        }
        strip.innerHTML = parts.join('');
        if (fellowshipStoryGroups.size === 0) {
            strip.insertAdjacentHTML('beforeend', '<p class="self-center px-2 text-sm text-slate-500">No connected stories yet. Share the first update with your church community.</p>');
        }
    }

    function openFellowshipStoryComposer() {
        const modal = document.getElementById('fellowship-story-compose-dialog');
        if (!modal) return;
        const form = modal.querySelector('form');
        if (form) form.reset();
        updateFellowshipStoryComposerFields();
        modal.hidden = false;
        modal.style.display = 'flex';
        document.getElementById('fellowship-story-type')?.focus();
    }

    function closeFellowshipStoryComposer() {
        const modal = document.getElementById('fellowship-story-compose-dialog');
        if (modal) { modal.hidden = true; modal.style.display = 'none'; }
    }

    function updateFellowshipStoryComposerFields() {
        const type = document.getElementById('fellowship-story-type')?.value || 'text';
        const textField = document.getElementById('fellowship-story-text-field');
        const photoField = document.getElementById('fellowship-story-photo-field');
        const textInput = document.getElementById('fellowship-story-text');
        const photoInput = document.getElementById('fellowship-story-photo');
        if (textField) textField.hidden = type !== 'text';
        if (photoField) photoField.hidden = type !== 'image';
        if (textInput) textInput.required = type === 'text';
        if (photoInput) photoInput.required = type === 'image';
    }

    async function submitFellowshipStory() {
        if (!loggedInUser || !currentUserProfile) return;
        const button = document.getElementById('fellowship-story-submit');
        const type = document.getElementById('fellowship-story-type')?.value || 'text';
        const oldText = button?.textContent || 'Share story';
        if (button) { button.disabled = true; button.textContent = 'Sharing...'; }
        try {
            if (type === 'text') {
                const text = String(document.getElementById('fellowship-story-text')?.value || '').trim();
                if (!text || text.length > 500) throw new Error('Write an update of up to 500 characters.');
                await window.BMCommunityModeration.review('fellowship_story', {
                    text_content: text,
                    caption: null
                });
                const result = await client().rpc('create_fellowship_text_story', { p_text_content: text });
                if (result.error) throw result.error;
            } else {
                const file = document.getElementById('fellowship-story-photo')?.files?.[0];
                const allowedTypes = ['image/jpeg', 'image/png', 'image/webp'];
                if (!file || !allowedTypes.includes(file.type)) throw new Error('Choose a JPG, PNG or WebP photo.');
                if (file.size > 4 * 1024 * 1024) throw new Error('Choose a photo that is 4 MB or smaller.');
                const storyId = crypto.randomUUID();
                const extension = file.type === 'image/jpeg' ? 'jpg' : (file.type === 'image/png' ? 'png' : 'webp');
                const path = loggedInUser.id + '/' + storyId + '.' + extension;
                const caption = String(document.getElementById('fellowship-story-caption')?.value || '').trim();
                await window.BMCommunityModeration.review('fellowship_story', {
                    text_content: null,
                    caption: caption || null
                });
                const upload = await client().storage.from('fellowship-stories').upload(path, file, {
                    contentType: file.type, cacheControl: '60', upsert: false
                });
                if (upload.error) throw upload.error;
                const result = await client().rpc('create_fellowship_image_story', {
                    p_story_id: storyId, p_media_path: path, p_caption: caption
                });
                if (result.error) {
                    await client().storage.from('fellowship-stories').remove([path]);
                    throw result.error;
                }
            }
            closeFellowshipStoryComposer();
            setFellowshipStoryFeedback('Your story has been shared. It will disappear automatically after 24 hours.', true);
            await loadFellowshipStories();
        } catch (error) {
            console.error('Fellowship story publishing failed:', error);
            setFellowshipStoryFeedback(
                error?.message && /500 characters|4 MB|JPG, PNG|240 characters|Community Standards|temporarily paused|content could not/i.test(error.message)
                    ? error.message
                    : 'We could not share your story. Please check the photo or text and try again.'
            );
        } finally {
            if (button) { button.disabled = false; button.textContent = oldText; }
        }
    }

    function openFellowshipStoryGroup(ownerId) {
        const group = fellowshipStoryGroups.get(ownerId) || [];
        if (!group.length) return;
        currentFellowshipStoryOwner = ownerId;
        currentFellowshipStoryList = group.slice();
        currentFellowshipStoryIndex = 0;
        const modal = document.getElementById('fellowship-story-viewer-dialog');
        if (modal) { modal.hidden = false; modal.style.display = 'flex'; }
        openCurrentFellowshipStory();
    }

    async function openCurrentFellowshipStory() {
        const story = currentFellowshipStoryList[currentFellowshipStoryIndex];
        if (!story) { closeFellowshipStoryViewer(); return; }
        const token = ++fellowshipStoryRenderToken;
        if (currentFellowshipStoryObjectUrl) URL.revokeObjectURL(currentFellowshipStoryObjectUrl);
        currentFellowshipStoryObjectUrl = null;
        if (fellowshipStoryExpiryTimer) clearTimeout(fellowshipStoryExpiryTimer);
        const remaining = Date.parse(story.expires_at) - Date.now();
        if (!Number.isFinite(remaining) || remaining <= 0) {
            await loadFellowshipStories();
            closeFellowshipStoryViewer();
            return;
        }
        const ownerIsMe = story.owner_id === loggedInUser?.id;
        const title = document.getElementById('fellowship-story-viewer-title');
        const avatar = document.getElementById('fellowship-story-owner-avatar');
        const expiry = document.getElementById('fellowship-story-viewer-expiry');
        const textNode = document.getElementById('fellowship-story-viewer-text');
        const imageNode = document.getElementById('fellowship-story-viewer-image');
        const captionNode = document.getElementById('fellowship-story-viewer-caption');
        const viewersButton = document.getElementById('fellowship-story-viewers-button');
        const deleteButton = document.getElementById('fellowship-story-delete-button');
        const viewersList = document.getElementById('fellowship-story-viewers-list');
        if (title) title.textContent = ownerIsMe ? 'Your story' : (story.owner_name || 'BelieversMeet member');
        if (avatar) {
            avatar.src = story.owner_avatar_url && /^https?:\/\//i.test(story.owner_avatar_url)
                ? story.owner_avatar_url
                : 'https://ui-avatars.com/api/?name=' + encodeURIComponent(story.owner_name || 'Believer') + '&background=2563eb&color=fff';
            avatar.alt = story.owner_name || 'Story author';
        }
        if (expiry) expiry.textContent = 'Expires ' + new Date(story.expires_at).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
        if (textNode) { textNode.hidden = true; textNode.textContent = ''; }
        if (imageNode) { imageNode.hidden = true; imageNode.removeAttribute('src'); }
        if (captionNode) { captionNode.hidden = !story.caption; captionNode.textContent = story.caption || ''; }
        if (viewersButton) {
            viewersButton.hidden = !ownerIsMe;
            viewersButton.textContent = 'Viewers (' + String(story.viewer_count || 0) + ')';
        }
        if (deleteButton) deleteButton.hidden = !ownerIsMe;
        if (viewersList) { viewersList.hidden = true; viewersList.innerHTML = ''; }
        const previous = document.getElementById('fellowship-story-previous');
        const next = document.getElementById('fellowship-story-next');
        if (previous) previous.disabled = currentFellowshipStoryIndex <= 0;
        if (next) next.disabled = currentFellowshipStoryIndex >= currentFellowshipStoryList.length - 1;
        const progress = document.getElementById('fellowship-story-progress');
        if (progress) {
            progress.innerHTML = currentFellowshipStoryList.map((item, index) =>
                '<span class="h-1.5 flex-1 rounded-full ' + (index <= currentFellowshipStoryIndex ? 'bg-blue-500' : 'bg-slate-200') + '"></span>'
            ).join('');
        }

        if (!ownerIsMe) {
            const marked = await client().rpc('mark_fellowship_story_viewed', { p_story_id: story.story_id });
            if (marked.error) {
                console.warn('Story view was not recorded:', marked.error);
                if (token === fellowshipStoryRenderToken) closeFellowshipStoryViewer();
                return;
            }
        }

        try {
            if (story.story_type === 'image') {
                const download = await client().storage.from('fellowship-stories').download(story.media_path);
                if (download.error) throw download.error;
                if (token !== fellowshipStoryRenderToken || Date.now() >= Date.parse(story.expires_at)) return;
                currentFellowshipStoryObjectUrl = URL.createObjectURL(download.data);
                if (imageNode) {
                    imageNode.src = currentFellowshipStoryObjectUrl;
                    imageNode.hidden = false;
                }
            } else if (textNode) {
                textNode.textContent = story.text_content || '';
                textNode.hidden = false;
            }
            if (token !== fellowshipStoryRenderToken) return;
            if (fellowshipStoryExpiryTimer) clearTimeout(fellowshipStoryExpiryTimer);
            fellowshipStoryExpiryTimer = setTimeout(async () => {
                const nextIndex = currentFellowshipStoryIndex + 1;
                await loadFellowshipStories();
                const freshGroup = fellowshipStoryGroups.get(currentFellowshipStoryOwner) || [];
                currentFellowshipStoryList = freshGroup;
                if (nextIndex < freshGroup.length) {
                    currentFellowshipStoryIndex = Math.min(nextIndex, freshGroup.length - 1);
                    openCurrentFellowshipStory();
                } else {
                    closeFellowshipStoryViewer();
                }
            }, Math.max(0, Date.parse(story.expires_at) - Date.now()) + 25);
        } catch (error) {
            console.error('Story content could not be opened:', error);
            if (token === fellowshipStoryRenderToken) {
                setFellowshipStoryFeedback('This story is no longer available. Refresh the stories list and try again.');
                closeFellowshipStoryViewer();
            }
        }
    }

    function moveFellowshipStory(direction) {
        const nextIndex = currentFellowshipStoryIndex + Number(direction || 0);
        if (nextIndex < 0 || nextIndex >= currentFellowshipStoryList.length) return;
        currentFellowshipStoryIndex = nextIndex;
        openCurrentFellowshipStory();
    }

    function closeFellowshipStoryViewer() {
        fellowshipStoryRenderToken++;
        if (fellowshipStoryExpiryTimer) clearTimeout(fellowshipStoryExpiryTimer);
        fellowshipStoryExpiryTimer = null;
        if (currentFellowshipStoryObjectUrl) URL.revokeObjectURL(currentFellowshipStoryObjectUrl);
        currentFellowshipStoryObjectUrl = null;
        const modal = document.getElementById('fellowship-story-viewer-dialog');
        if (modal) { modal.hidden = true; modal.style.display = 'none'; }
        currentFellowshipStoryList = [];
        currentFellowshipStoryOwner = null;
    }

    async function toggleFellowshipStoryViewers() {
        const story = currentFellowshipStoryList[currentFellowshipStoryIndex];
        const list = document.getElementById('fellowship-story-viewers-list');
        if (!story || story.owner_id !== loggedInUser?.id || !list) return;
        if (!list.hidden) { list.hidden = true; return; }
        list.hidden = false;
        list.textContent = 'Loading viewers...';
        try {
            const result = await client().rpc('get_fellowship_story_viewers', { p_story_id: story.story_id });
            if (result.error) throw result.error;
            const viewers = Array.isArray(result.data) ? result.data : [];
            if (!viewers.length) {
                list.textContent = 'No one has viewed this story yet.';
                return;
            }
            list.innerHTML = viewers.map(viewer => {
                const name = escapeHTML(viewer.viewer_name || 'BelieversMeet member');
                const avatar = viewer.viewer_avatar_url && /^https?:\/\//i.test(viewer.viewer_avatar_url)
                    ? viewer.viewer_avatar_url
                    : 'https://ui-avatars.com/api/?name=' + encodeURIComponent(viewer.viewer_name || 'Believer') + '&background=2563eb&color=fff';
                return '<div class="flex items-center gap-3 py-2"><img src="' + escapeHTML(avatar) + '" alt="" class="h-8 w-8 rounded-full object-cover"><span class="min-w-0 flex-1 truncate font-semibold text-slate-700">' + name + '</span><span class="text-xs text-slate-500">' + new Date(viewer.viewed_at).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }) + '</span></div>';
            }).join('');
        } catch (error) {
            console.error('Story viewers could not be loaded:', error);
            list.textContent = 'The viewer list is temporarily unavailable.';
        }
    }

    async function deleteCurrentFellowshipStory() {
        const story = currentFellowshipStoryList[currentFellowshipStoryIndex];
        if (!story || story.owner_id !== loggedInUser?.id) return;
        if (!window.confirm('Delete this story? Members will no longer be able to view it.')) return;
        try {
            const result = await client().rpc('delete_fellowship_story', { p_story_id: story.story_id });
            if (result.error) throw result.error;
            const mediaPath = typeof result.data === 'string' ? result.data : '';
            let cleanupFailed = false;
            if (mediaPath) {
                const removal = await client().storage.from('fellowship-stories').remove([mediaPath]);
                cleanupFailed = Boolean(removal.error);
                if (removal.error) console.warn('Story was removed but its private file cleanup will need a retry.', removal.error);
            }
            const ownerId = currentFellowshipStoryOwner;
            await loadFellowshipStories();
            const updated = fellowshipStoryGroups.get(ownerId) || [];
            if (updated.length) {
                currentFellowshipStoryOwner = ownerId;
                currentFellowshipStoryList = updated;
                currentFellowshipStoryIndex = Math.min(currentFellowshipStoryIndex, updated.length - 1);
                openCurrentFellowshipStory();
            } else {
                closeFellowshipStoryViewer();
            }
            setFellowshipStoryFeedback(
                cleanupFailed ? 'Your story was deleted. Its photo is no longer available and file cleanup will be retried.' : 'Your story has been deleted.',
                true
            );
        } catch (error) {
            console.error('Story deletion failed:', error);
            setFellowshipStoryFeedback('We could not delete this story. Please try again.');
        }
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

    window.openFellowshipStoryComposer = openFellowshipStoryComposer;
    window.closeFellowshipStoryComposer = closeFellowshipStoryComposer;
    window.updateFellowshipStoryComposerFields = updateFellowshipStoryComposerFields;
    window.submitFellowshipStory = submitFellowshipStory;
    window.openFellowshipStoryGroup = openFellowshipStoryGroup;
    window.moveFellowshipStory = moveFellowshipStory;
    window.closeFellowshipStoryViewer = closeFellowshipStoryViewer;
    window.toggleFellowshipStoryViewers = toggleFellowshipStoryViewers;
    window.deleteCurrentFellowshipStory = deleteCurrentFellowshipStory;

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
