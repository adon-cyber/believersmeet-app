/**
 * js/notifications.js
 * In-App Notification System
 * - Real-time fetching from `notifications` table (id, user_id, title, message, is_read, created_at)
 * - Navbar Notification Bell UI with unread red indicator badge
 * - Dropdown menu with recent notifications and 'Mark all as read' button
 * - markAsRead(notificationId) and markAllAsRead() functions
 * - Global sendNotification(targetUserId, title, message) helper
 */

(function () {
    let sbClient = null;
    let currentUser = null;
    let notificationsChannel = null;

    async function updateNotificationCount() {
        if (!sbClient || !currentUser) return;
        try {
            const { count, error } = await sbClient
                .from('notifications')
                .select('*', { count: 'exact', head: true })
                .eq('is_read', false)
                .eq('user_id', currentUser.id);

            if (error) {
                console.error('Error getting notification count:', error);
                return;
            }

            const unreadCount = count || 0;
            const badgeElements = document.querySelectorAll('#notification-badge, .notification-count, #notification-badge-count');
            badgeElements.forEach(el => {
                if (unreadCount > 0) {
                    const displayVal = unreadCount > 99 ? '99+' : unreadCount;
                    el.innerText = displayVal;
                    el.setAttribute('aria-label', `${unreadCount} unread notifications`);
                    el.classList.remove('hidden');
                } else {
                    el.classList.add('hidden');
                }
            });

            // Also support the numeric badge specifically if present or main #notification-badge
            const mainBadge = document.getElementById('notification-badge');
            if (mainBadge) {
                if (unreadCount > 0) {
                    const displayVal = unreadCount > 99 ? '99+' : unreadCount;
                    mainBadge.innerText = displayVal;
                    mainBadge.setAttribute('aria-label', `${unreadCount} unread notifications`);
                    mainBadge.classList.remove('hidden');
                } else {
                    mainBadge.classList.add('hidden');
                }
            }

            // Also support the dot indicator if present
            const badgeDot = document.getElementById('notification-badge-dot');
            if (badgeDot) {
                if (unreadCount > 0) {
                    badgeDot.classList.remove('hidden');
                } else {
                    badgeDot.classList.add('hidden');
                }
            }
        } catch (err) {
            console.error('Error in updateNotificationCount:', err);
        }
    }

    window.updateNotificationCount = updateNotificationCount;

    // Receive incoming video-call invitations on authenticated pages.
    function setupIncomingVideoCallSubscription() {
        if (!sbClient || !currentUser?.id) return;

        const userId = currentUser.id;
        const uuidPattern =
            /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

        const processedInvitations = new Set();
        let channel = null;
        let queue = Promise.resolve();
        let pendingLoaded = false;

        async function handleIncomingInvitation(invitation) {
            if (
                !invitation ||
                !uuidPattern.test(invitation.id || '') ||
                invitation.recipient_id !== userId ||
                invitation.status !== 'ringing' ||
                processedInvitations.has(invitation.id)
            ) {
                return;
            }

            processedInvitations.add(invitation.id);

            try {
                // Ask PostgreSQL to decide whether the invitation
                // is still active. Do not rely on the browser clock.
                const { data: currentStatus, error: expiryError } =
                    await sbClient.rpc('expire_video_call_invitation', {
                        p_invitation_id: invitation.id
                    });

                if (expiryError) throw expiryError;
                if (currentStatus !== 'ringing') return;

                let callerName = 'a member';

                const { data: caller, error: callerError } = await sbClient
                    .from('profiles')
                    .select('full_name')
                    .eq('id', invitation.caller_id)
                    .maybeSingle();

                if (callerError) {
                    console.warn('Could not retrieve caller name:', callerError);
                } else {
                    callerName = caller?.full_name || callerName;
                }

                const accepted = await showIncomingCallPrompt(callerName);

                const { data: responseStatus, error } = await sbClient.rpc(
                    'respond_to_video_call_invitation',
                    {
                        p_invitation_id: invitation.id,
                        p_action: accepted ? 'accepted' : 'declined'
                    }
                );

                if (error) throw error;

                if (accepted && responseStatus === 'accepted') {
                    window.location.assign(
                        `video-call.html?invitation=${encodeURIComponent(invitation.id)}`
                    );
                    return;
                }

                if (accepted) {
                    const messages = {
                        expired: 'This video-call invitation has expired.',
                        cancelled: 'This video-call invitation is no longer available.',
                        ended: 'This video call has already ended.'
                    };

                    window.alert(
                        messages[responseStatus] ||
                        'The video-call invitation could not be accepted.'
                    );
                }
            } catch (error) {
                processedInvitations.delete(invitation.id);
                console.error('Incoming video-call invitation failed:', error);
                window.alert(
                    error.message ||
                    'Could not process the incoming video-call invitation.'
                );
            }
        }

        function enqueueInvitation(invitation) {
            queue = queue.then(
                () => handleIncomingInvitation(invitation)
            );
        }

        async function loadPendingInvitations() {
            try {
                const { data, error } = await sbClient
                    .from('video_call_invitations')
                    .select('id, caller_id, recipient_id, status, created_at')
                    .eq('recipient_id', userId)
                    .eq('status', 'ringing')
                    .order('created_at', { ascending: false })
                    .limit(10);

                if (error) throw error;

                for (const invitation of data || []) {
                    enqueueInvitation(invitation);
                }
            } catch (error) {
                console.error('Could not load pending video-call invitations:', error);
            }
        }

        channel = sbClient
            .channel(`video-call-invitations-recipient-${userId}`)
            .on(
                'postgres_changes',
                {
                    event: 'INSERT',
                    schema: 'public',
                    table: 'video_call_invitations',
                    filter: `recipient_id=eq.${userId}`
                },
                payload => enqueueInvitation(payload.new)
            )
            .subscribe(status => {
                if (status === 'SUBSCRIBED' && !pendingLoaded) {
                    pendingLoaded = true;
                    void loadPendingInvitations();
                }

                if (
                    status === 'CHANNEL_ERROR' ||
                    status === 'TIMED_OUT'
                ) {
                    console.error(
                        'Video-call invitation subscription status:',
                        status
                    );
                }
            });

        window.addEventListener('pagehide', () => {
            if (channel) void sbClient.removeChannel(channel);
        }, { once: true });

        console.log('Incoming video-call listener initialized.');
    }
    function ensureNotificationStyles() {
        if (document.getElementById('bm-notification-styles')) return;
        const style = document.createElement('style');
        style.id = 'bm-notification-styles';
        style.textContent = `
            .bm-notification-dropdown {
                width: min(24rem, calc(100vw - 1rem));
                max-height: min(72vh, 38rem);
                max-height: min(72dvh, 38rem);
                right: 0;
                overflow: hidden;
            }
            .bm-notification-list { max-height: calc(min(72vh, 38rem) - 3.5rem); max-height: calc(min(72dvh, 38rem) - 3.5rem); overflow-y: auto; overscroll-behavior: contain; }
            @media (max-width: 480px) {
                .bm-notification-dropdown { position: fixed !important; top: calc(env(safe-area-inset-top) + 4.25rem) !important; right: .5rem !important; left: .5rem !important; width: auto !important; max-width: none !important; margin-top: 0 !important; }
                .bm-notification-list { max-height: calc(72dvh - 3.5rem); }
            }
            .bm-incoming-call-overlay { position:fixed; inset:0; z-index:100000; display:grid; place-items:center; padding:1rem; background:rgba(2,6,23,.72); backdrop-filter:blur(8px); }
            .bm-incoming-call-card { width:min(100%, 25rem); padding:1.5rem; border-radius:1.5rem; background:#fff; color:#0f172a; box-shadow:0 28px 80px rgba(0,0,0,.35); text-align:center; }
            .bm-incoming-call-icon { width:4rem; height:4rem; display:grid; place-items:center; margin:0 auto 1rem; border-radius:1.25rem; background:#dbeafe; color:#1d4ed8; font-size:1.6rem; }
            .bm-incoming-call-actions { display:flex; gap:.75rem; margin-top:1.4rem; }
            .bm-incoming-call-actions button { flex:1; min-height:2.9rem; border:0; border-radius:.85rem; font-weight:800; cursor:pointer; }
            .bm-incoming-call-decline { background:#f1f5f9; color:#334155; }
            .bm-incoming-call-accept { background:#2563eb; color:#fff; }
            .bm-incoming-call-actions button:focus-visible { outline:3px solid #93c5fd; outline-offset:3px; }
        `;
        document.head.appendChild(style);
    }

    let activeIncomingCallPromptFinisher = null;

    function showIncomingCallPrompt(callerName) {
        ensureNotificationStyles();
        return new Promise(resolve => {
            // Settle the previous invitation as declined before replacing its prompt.
            if (activeIncomingCallPromptFinisher) {
                activeIncomingCallPromptFinisher(false);
            }
            document.getElementById('bm-incoming-call-overlay')?.remove();
            const overlay = document.createElement('div');
            overlay.id = 'bm-incoming-call-overlay';
            overlay.className = 'bm-incoming-call-overlay';
            const card = document.createElement('section');
            card.className = 'bm-incoming-call-card';
            card.setAttribute('role', 'dialog');
            card.setAttribute('aria-modal', 'true');
            card.setAttribute('aria-labelledby', 'bm-incoming-call-title');
            const icon = document.createElement('div');
            icon.className = 'bm-incoming-call-icon';
            icon.innerHTML = '<i class="fas fa-video" aria-hidden="true"></i>';
            const title = document.createElement('h2');
            title.id = 'bm-incoming-call-title';
            title.className = 'text-xl font-extrabold';
            title.textContent = 'Incoming video call';
            const detail = document.createElement('p');
            detail.className = 'mt-2 text-sm text-slate-600';
            detail.textContent = `${callerName || 'A member'} is inviting you to a private video call.`;
            const actions = document.createElement('div');
            actions.className = 'bm-incoming-call-actions';
            const decline = document.createElement('button');
            decline.type = 'button';
            decline.className = 'bm-incoming-call-decline';
            decline.textContent = 'Decline';
            const accept = document.createElement('button');
            accept.type = 'button';
            accept.className = 'bm-incoming-call-accept';
            accept.innerHTML = '<i class="fas fa-phone mr-1" aria-hidden="true"></i> Accept';
            let settled = false;
            const onKeyDown = event => {
                if (event.key === 'Escape') finish(false);
            };
            const finish = value => {
                if (settled) return;
                settled = true;
                document.removeEventListener('keydown', onKeyDown);
                overlay.remove();
                if (activeIncomingCallPromptFinisher === finish) {
                    activeIncomingCallPromptFinisher = null;
                }
                resolve(value);
            };
            activeIncomingCallPromptFinisher = finish;
            document.addEventListener('keydown', onKeyDown);
            decline.addEventListener('click', () => finish(false));
            accept.addEventListener('click', () => finish(true));
            overlay.addEventListener('click', event => { if (event.target === overlay) finish(false); });
            actions.append(decline, accept);
            card.append(icon, title, detail, actions);
            overlay.appendChild(card);
            document.body.appendChild(overlay);
            accept.focus();
        });
    }

    async function initInAppNotifications() {
        // Wait for Supabase client
        let attempts = 0;
        while (!window.sbClient && attempts < 20) {
            await new Promise(r => setTimeout(r, 150));
            attempts++;
        }
        sbClient = window.sbClient;
        if (!sbClient) return;

        try {
            const { data: { user } } = await sbClient.auth.getUser();
            if (!user) return;
            currentUser = user;
            setupIncomingVideoCallSubscription();

            // 1. Inject Notification Bell UI into nav bars if not already present
            ensureNotificationStyles();
            injectNotificationBellUI();

            // 2. Fetch initial notifications & update count
            await loadNotifications();
            await updateNotificationCount();

            // 3. Setup real-time subscription for new notifications
            setupRealtimeSubscription();

        } catch (err) {
            console.error('Error initializing in-app notifications:', err);
        }
    }

    function injectNotificationBellUI() {
        // Prevent duplicate insertion
        if (document.getElementById('notification-bell-container')) return;

        // Try to find the right-side nav container (e.g. where user profile / logout button resides)
        // Usually headers have a flex container with profile.html link or logout button
        let targetContainer = null;

        // The shared workspace shell has a stable action container. Prefer it
        // over legacy header heuristics so the bell cannot be stranded in page content.
        const sharedWorkspaceNavbar = document.getElementById('navbar');
        const workspaceNavLoaded = Array.from(document.scripts).some(script => {
            if (!script.src) return false;
            try {
                return new URL(script.src, window.location.href).pathname.endsWith('/js/workspace-nav.js');
            } catch (_) {
                return false;
            }
        });

        if (sharedWorkspaceNavbar && workspaceNavLoaded) {
            targetContainer = sharedWorkspaceNavbar.querySelector('.bm-workspace-topbar-actions');
            if (!targetContainer) {
                const observer = new MutationObserver(() => {
                    if (sharedWorkspaceNavbar.querySelector('.bm-workspace-topbar-actions')) {
                        observer.disconnect();
                        injectNotificationBellUI();
                    }
                });
                observer.observe(sharedWorkspaceNavbar, { childList: true, subtree: true });
                setTimeout(() => observer.disconnect(), 15000);
                return;
            }
        }


        if (!targetContainer) {
            // Strategy 1: Look for the right-side icons container (contains profile link or logout button)
            const logoutBtns = document.querySelectorAll('button[onclick*="logout"], button[title*="Logout"], button[title*="Log out"], button[aria-label*="Log out"], button[onclick*="auth.signOut"]');
            for (const btn of logoutBtns) {
                const container = btn.closest('div');
                if (container && (container.classList.contains('flex') || container.classList.contains('items-center'))) {
                    targetContainer = container;
                    break;
                }
            }

            // Fallback to profile links outside navigation dropdowns.
            if (!targetContainer) {
                const profileLinks = document.querySelectorAll('a[href*="profile.html"]');
                for (const profileLink of profileLinks) {
                    if (profileLink.closest('#all-features-dropdown-menu, .bm-dropdown-menu')) continue;
                    const container = profileLink.closest('div.flex');
                    if (container) {
                        targetContainer = container;
                        break;
                    }
                }
            }
            // Strategy 2: Fallback to theme toggles if any exist
            if (!targetContainer) {
                const themeToggles = document.querySelectorAll('button[onclick*="toggleTheme"], button[onclick*="window.toggleTheme"]');
                for (const toggleBtn of themeToggles) {
                    const container = toggleBtn.closest('div');
                    if (container) {
                        targetContainer = container;
                        break;
                    }
                }
            }

            // Strategy 3: Fallback to header flex container right-end
            if (!targetContainer) {
                const headerFlex = document.querySelector('header .max-w-7xl, header .container, header div');
                if (headerFlex) {
                    targetContainer = headerFlex.lastElementChild;
                }
            }

            }

        if (!targetContainer) {
            // Feed navigation is rendered asynchronously by js/nav.js.
            const sharedNavbar = document.getElementById('navbar');

            if (sharedNavbar && !sharedNavbar.querySelector('nav')) {
                const observer = new MutationObserver(() => {
                    if (sharedNavbar.querySelector('nav')) {
                        observer.disconnect();
                        injectNotificationBellUI();
                    }
                });

                observer.observe(sharedNavbar, { childList: true, subtree: true });
                setTimeout(() => observer.disconnect(), 10000);
            }

            return;
        }

        const bellWrapper = document.createElement('div');
        bellWrapper.id = 'notification-bell-container';
        bellWrapper.className = 'relative inline-block flex-shrink-0 ml-2 sm:ml-3';
        bellWrapper.innerHTML = `
            <button id="notification-bell-btn" onclick="toggleNotificationDropdown(event)"
                    class="relative p-2.5 rounded-xl bg-slate-800 dark:bg-slate-700 text-amber-400 dark:text-blue-300 hover:bg-slate-700 dark:hover:bg-slate-600 border border-slate-700 transition-all shadow-sm focus:outline-none flex items-center justify-center"
                    title="Notifications"
                    aria-label="Notifications"
                    aria-haspopup="true"
                    aria-controls="notification-dropdown"
                    aria-expanded="false">
                <i class="fas fa-bell text-lg"></i>
                <span id="notification-badge" class="absolute -top-1.5 -right-1.5 px-1.5 py-0.5 text-[10px] font-bold leading-none text-white bg-red-600 rounded-full border-2 border-white dark:border-gray-900 hidden shadow-md" aria-label="3 unread notifications"></span>
                <span id="notification-badge-dot" class="absolute -top-1 -right-1 w-3 h-3 bg-red-500 rounded-full border-2 border-white dark:border-gray-900 hidden"></span>
            </button>

            <!-- Dropdown / Slide-out panel -->
            <div id="notification-dropdown" class="bm-notification-dropdown hidden absolute right-0 mt-2 bg-white dark:bg-gray-900 rounded-2xl shadow-2xl border border-gray-200 dark:border-gray-800 z-50 transition-all duration-200 text-left">
                <div class="px-4 py-3 bg-gray-50 dark:bg-gray-800/80 border-b border-gray-200 dark:border-gray-800 flex justify-between items-center">
                    <h3 class="font-bold text-gray-900 dark:text-white text-sm flex items-center gap-2">
                        <i class="fas fa-bell text-blue-600"></i> Notifications
                    </h3>
                    <button onclick="markAllAsRead()" class="text-xs font-semibold text-blue-600 dark:text-blue-400 hover:underline">
                        Mark all as read
                    </button>
                </div>
                <div id="notification-list" class="bm-notification-list divide-y divide-gray-100 dark:divide-gray-800">
                    <div class="p-6 text-center text-sm text-gray-500 dark:text-gray-400">Loading notifications...</div>
                </div>
            </div>
        `;

        // Keep the bell beside the account controls in the shared shell.
        const workspaceAnchor = targetContainer.querySelector('.bm-workspace-notification-anchor');
        const workspaceProfileLink = targetContainer.querySelector('#bm-workspace-profile-link');

        // Insert before a logout control on legacy pages, or before the profile
        // control in the new workspace shell. Append only when neither exists.
        const logoutBtn = targetContainer.querySelector('button[onclick*="logout"], button[title*="Logout"], button[title*="Log out"], button[aria-label*="Log out"], button[onclick*="auth.signOut"]');
        if (logoutBtn && logoutBtn.parentNode === targetContainer) {
            targetContainer.insertBefore(bellWrapper, logoutBtn);
        } else if (workspaceAnchor && workspaceAnchor.parentNode === targetContainer) {
            targetContainer.insertBefore(bellWrapper, workspaceAnchor);
        } else if (workspaceProfileLink && workspaceProfileLink.parentNode === targetContainer) {
            targetContainer.insertBefore(bellWrapper, workspaceProfileLink);
        } else {
            targetContainer.appendChild(bellWrapper);
        }

        // Close dropdown when clicking outside
        document.addEventListener('click', (e) => {
            const dropdown = document.getElementById('notification-dropdown');
            const bellBtn = document.getElementById('notification-bell-btn');
            if (dropdown && !dropdown.classList.contains('hidden')) {
                if (!dropdown.contains(e.target) && !bellBtn.contains(e.target)) {
                    dropdown.classList.add('hidden');
                    bellBtn.setAttribute('aria-expanded', 'false');
                }
            }
        });
    }

    window.toggleNotificationDropdown = function(event) {
        if (event) event.stopPropagation();
        const dropdown = document.getElementById('notification-dropdown');
        if (dropdown) {
            dropdown.classList.toggle('hidden');
            const isOpen = !dropdown.classList.contains('hidden');
            document.getElementById('notification-bell-btn')?.setAttribute('aria-expanded', String(isOpen));
            if (isOpen) loadNotifications();
        }
    };

    document.addEventListener('keydown', event => {
        if (event.key !== 'Escape') return;
        const dropdown = document.getElementById('notification-dropdown');
        if (dropdown && !dropdown.classList.contains('hidden')) {
            dropdown.classList.add('hidden');
            const bell = document.getElementById('notification-bell-btn');
            bell?.setAttribute('aria-expanded', 'false');
            bell?.focus();
        }
    });

    window.loadNotifications = async function() {
        if (!sbClient || !currentUser) return [];

        let aggregated = [];

        try {
            // 1. Fetch user-specific notifications and general church-wide broadcasts
            const { data: sysNotifs, error: sysErr } = await sbClient
                .from('notifications')
                .select('*')
                .eq('user_id', currentUser.id)
                .order('created_at', { ascending: false })
                .limit(40);

            if (!sysErr && sysNotifs) {
                aggregated.push(...sysNotifs);
            }

            // Also update live badge counter whenever notifications are loaded / fetched
            await updateNotificationCount();


            // 3. If user is admin/leader, check for pending ministry / prayer requests
            const { data: profile } = await sbClient
                .from('profiles')
                .select('role, church_id')
                .eq('id', currentUser.id)
                .maybeSingle();

            if (profile && (profile.role === 'admin' || profile.role === 'super_admin' || profile.role === 'super-admin')) {
                const churchId = profile.church_id;
                if (churchId) {
                    const { data: pendingConversions } = await sbClient
                        .from('conversion_requests')
                        .select('id, full_name, created_at')
                        .eq('church_id', churchId)
                        .eq('status', 'pending')
                        .limit(5);

                    if (pendingConversions && pendingConversions.length > 0) {
                        pendingConversions.forEach(c => {
                            aggregated.push({
                                id: 'conversion-' + c.id,
                                user_id: currentUser.id,
                                title: 'New Join / Conversion Request',
                                message: `${c.full_name || 'A believer'} submitted a conversion/join request.`,
                                is_read: true,
                                created_at: c.created_at,
                                type: 'action_required'
                            });
                        });
                    }

                    const { data: pendingPrayers, error: prayerNotificationError } = await sbClient
                        .rpc('get_church_pending_prayer_notifications');

                    if (prayerNotificationError) throw prayerNotificationError;

                    if (pendingPrayers && pendingPrayers.length > 0) {
                        pendingPrayers.forEach(p => {
                            aggregated.push({
                                id: 'prayer-' + p.id,
                                user_id: currentUser.id,
                                title: 'New Prayer Request',
                                message: `${p.full_name || 'Someone'} submitted a prayer request.`,
                                is_read: true,
                                created_at: p.created_at,
                                type: 'action_required'
                            });
                        });
                    }
                }
            }

            // 4. Check directory approvals for regular users
            const { data: myBiz } = await sbClient
                .from('business_directory')
                .select('id, business_name, status, is_approved, updated_at')
                .eq('user_id', currentUser.id)
                .limit(5);

            if (myBiz && myBiz.length > 0) {
                myBiz.forEach(b => {
                    const status = b.status || (b.is_approved ? 'approved' : 'pending');
                    if (status === 'approved' || status === 'rejected') {
                        aggregated.push({
                            id: 'biz-' + b.id,
                            user_id: currentUser.id,
                            title: `Business Listing ${status.toUpperCase()}`,
                            message: `Your business "${b.business_name}" status has been updated to ${status}.`,
                            is_read: true,
                            created_at: b.updated_at || new Date().toISOString(),
                            type: 'approval'
                        });
                    }
                });
            }

            // Sort aggregated by created_at descending
            aggregated.sort((a, b) => new Date(b.created_at) - new Date(a.created_at));

            renderNotificationsList(aggregated);
            return aggregated;
        } catch (err) {
            console.error('Error in loadNotifications:', err);
            renderNotificationsList([]);
            return [];
        } finally {
            // Ensure loading state is always cleared or handled gracefully
        }
    };

    window.fetchGlobalNotifications = window.loadNotifications;

    function resolveNotificationLink(rawLink) {
        if (!rawLink || rawLink === '#') return '#';
        try {
            const url = new URL(String(rawLink), window.location.href);
            if (!['http:', 'https:'].includes(url.protocol) || url.origin !== window.location.origin) return '#';
            return url.href;
        } catch (_) { return '#'; }
    }

    function renderNotificationsList(notifications) {
        const listContainer = document.getElementById('notification-list');
        const badgeDot = document.getElementById('notification-badge-dot');
        if (!listContainer) return;

        const unreadCount = notifications.filter(n => !n.is_read && !['action_required'].includes(n.type)).length;
        if (badgeDot) badgeDot.classList.toggle('hidden', unreadCount === 0);

        if (!listContainer.dataset.clickHandlerBound) {
            listContainer.addEventListener('click', event => {
                const link = event.target.closest('a[data-notification-id]');
                if (!link) return;
                void window.handleNotificationClick(event, link.dataset.notificationId, link.dataset.notificationLink || link.getAttribute('href'));
            });
            listContainer.dataset.clickHandlerBound = 'true';
        }

        if (!notifications.length) {
            listContainer.innerHTML = `
                <div class="p-8 text-center text-gray-500 dark:text-gray-400 text-sm">
                    <i class="fas fa-bell-slash text-2xl mb-2 text-gray-400"></i>
                    <p>No notifications yet.</p>
                </div>`;
            return;
        }

        listContainer.innerHTML = notifications.map(n => {
            const timeAgo = formatTimeAgo(n.created_at);
            const targetLink = resolveNotificationLink(n.link);
            const readClass = n.is_read
                ? 'bg-white dark:bg-gray-900 text-gray-700 dark:text-gray-300 hover:bg-gray-50 dark:hover:bg-gray-800'
                : 'bg-blue-50/70 dark:bg-blue-950/40 text-gray-900 dark:text-white font-semibold hover:bg-blue-100/70 dark:hover:bg-blue-900/40 border-l-4 border-blue-600';
            const actionBadge = n.type === 'action_required'
                ? '<span class="inline-flex mt-2 px-2 py-1 rounded-full bg-amber-50 text-amber-800 text-[10px] font-bold">Pending action</span>'
                : '';
            return `
                <a href="${escapeHtml(targetLink)}" data-notification-id="${escapeHtml(n.id)}" data-notification-link="${escapeHtml(targetLink)}" class="block p-4 transition-colors text-decoration-none ${readClass}" style="white-space:normal;">
                    <div class="flex justify-between items-start gap-2 mb-1">
                        <h4 class="font-semibold text-sm text-gray-900 dark:text-white">${escapeHtml(n.title)}</h4>
                        <span class="text-[10px] text-gray-400 whitespace-nowrap">${escapeHtml(timeAgo)}</span>
                    </div>
                    <p class="text-xs text-gray-600 dark:text-gray-300 leading-relaxed">${escapeHtml(n.message)}</p>
                    ${actionBadge}
                    ${!n.is_read ? '<span class="inline-block mt-2 w-2 h-2 bg-blue-600 rounded-full" aria-label="Unread"></span>' : ''}
                </a>`;
        }).join('');
    }

    // Keep track of ongoing markAsRead requests to avoid duplicate PATCH requests
    const activeMarkAsReadRequests = new Map();

    window.handleNotificationClick = async function(event, notificationId, targetLink) {
        event?.preventDefault();
        const safeLink = resolveNotificationLink(targetLink);
        try {
            await markAsRead(notificationId);
        } catch (err) {
            console.warn('Notification mark-as-read failed; continuing to destination:', err);
        }

        const dropdown = document.getElementById('notification-dropdown');
        dropdown?.classList.add('hidden');
        if (!safeLink || safeLink === '#') return;

        const destination = new URL(safeLink, window.location.href);
        if (destination.pathname === window.location.pathname && destination.search === window.location.search && destination.hash) {
            const targetElement = document.getElementById(decodeURIComponent(destination.hash.slice(1)));
            if (targetElement) {
                targetElement.scrollIntoView({ behavior: 'smooth', block: 'start' });
                targetElement.classList.add('ring-4', 'ring-blue-400', 'transition-all', 'duration-500');
                window.setTimeout(() => targetElement.classList.remove('ring-4', 'ring-blue-400'), 2000);
            }
            return;
        }
        window.location.assign(destination.href);
    };

    window.markAsRead = async function(notificationId) {
        if (!sbClient || !currentUser) return;

        // Extract the raw UUID if a prefix was attached (e.g. 'prayer-1234-...')
        let cleanId = notificationId;
        const uuidMatch = notificationId.match(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i);
        
        if (uuidMatch) {
            cleanId = uuidMatch[0];
        } else {
            console.warn('Invalid UUID format passed to markAsRead:', notificationId);
            return;
        }

        // Avoid duplicate PATCH requests if the same notification is clicked multiple times
        if (activeMarkAsReadRequests.has(cleanId)) {
            return activeMarkAsReadRequests.get(cleanId);
        }
        let resolvePendingRequest;
        const pendingRequest = new Promise(resolve => { resolvePendingRequest = resolve; });
        activeMarkAsReadRequests.set(cleanId, pendingRequest);

        try {
            // 1. Retrieve current session
            let { data: { session }, error: sessionError } = await sbClient.auth.getSession();

            // 2. If no session or session expired / expiring, try refreshing if refresh_token is available
            if (!session || sessionError) {
                if (sbClient.auth.refreshSession) {
                    try {
                        const { data: refreshData, error: refreshError } = await sbClient.auth.refreshSession();
                        if (!refreshError && refreshData && refreshData.session) {
                            session = refreshData.session;
                        }
                    } catch (refErr) {
                        console.warn('Session refresh attempt threw error:', refErr);
                    }
                }
            }

            // 3. Recheck session validity after refresh attempt
            if (!session) {
                console.warn('Session is missing or expired. Asking user to sign in again.');
                if (typeof window.showToast === 'function') {
                    window.showToast('Your session has expired. Please sign in again.', 'error');
                } else {
                    alert('Your session has expired. Please sign in again.');
                }
                return;
            }

            // 4. Perform the update using the authenticated client
            let { error } = await sbClient
                .from('notifications')
                .update({ is_read: true })
                .eq('id', cleanId)
                .eq('user_id', currentUser.id);

            // 5. If update returns an authorization error (JWT expired / 401 / PGRST303), try one manual refresh and retry once
            if (error && (error.code === 'PGRST303' || error.status === 401 || (error.message && error.message.toLowerCase().includes('jwt')))) {
                console.warn('Encountered authorization error, attempting token refresh and single retry:', error);
                if (sbClient.auth.refreshSession) {
                    const { data: retryRefreshData, error: retryRefreshError } = await sbClient.auth.refreshSession();
                    if (!retryRefreshError && retryRefreshData && retryRefreshData.session) {
                        const retryRes = await sbClient
                            .from('notifications')
                            .update({ is_read: true })
                            .eq('id', cleanId)
                .eq('user_id', currentUser.id);
                        error = retryRes.error;
                    }
                }
            }

            if (error) {
                console.error('Error marking notification as read after session validation/refresh:', error);
                if (error.code === 'PGRST303' || error.status === 401) {
                    if (typeof window.showToast === 'function') {
                        window.showToast('Authentication failed. Please sign in again.', 'error');
                    }
                }
                return;
            }

            // Refresh list and unread counts
            await loadNotifications();
        } catch (err) {
            console.error('Error in markAsRead:', err);
        } finally {
            activeMarkAsReadRequests.delete(cleanId);
            resolvePendingRequest();
        }
    };

    window.markAllAsRead = async function() {
        if (!sbClient || !currentUser) return;
        try {
            const { error } = await sbClient
                .from('notifications')
                .update({ is_read: true })
                .eq('user_id', currentUser.id)
                .eq('is_read', false);

            if (error) {
                console.error('Error marking all notifications as read:', error);
                return;
            }

            await loadNotifications();
        } catch (err) {
            console.error('Error in markAllAsRead:', err);
        }
    };

    function setupRealtimeSubscription() {
        if (!sbClient || !currentUser) return;
        if (notificationsChannel) {
            sbClient.removeChannel(notificationsChannel);
        }

        notificationsChannel = sbClient
            .channel(`notifications-${currentUser.id}`)
            .on('postgres_changes', {
                event: 'INSERT',
                schema: 'public',
                table: 'notifications',
                filter: `user_id=eq.${currentUser.id}`
            }, payload => {
                if (payload.new?.user_id === currentUser.id) {
                    void loadNotifications();
                }
            })
            .on('postgres_changes', {
                event: 'UPDATE',
                schema: 'public',
                table: 'notifications',
                filter: `user_id=eq.${currentUser.id}`
            }, payload => {
                if (payload.new?.user_id === currentUser.id) {
                    void loadNotifications();
                }
            })
            .subscribe(status => {
                if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT') {
                    console.warn('Notification realtime subscription status:', status);
                }
            });
    }

    /**
     * Global Trigger Function: sendNotification
     * Inserts a new row into the notifications table.
     */
    /**
     * Legacy client-side notification creation is intentionally disabled.
     * Browsers must not choose arbitrary notification recipients or insert
     * into public.notifications. Trusted database events create message notices;
     * other system notices must use narrowly scoped server-side workflows.
     */
    window.sendNotification = async function() {
        const error = 'Direct client-side notification creation is disabled.';
        console.warn(error);
        return { success: false, error };
    };

    function formatTimeAgo(dateString) {
        if (!dateString) return '';
        const date = new Date(dateString);
        const now = new Date();
        const seconds = Math.floor((now - date) / 1000);

        if (seconds < 60) return 'Just now';
        const minutes = Math.floor(seconds / 60);
        if (minutes < 60) return `${minutes}m ago`;
        const hours = Math.floor(minutes / 60);
        if (hours < 24) return `${hours}h ago`;
        const days = Math.floor(hours / 24);
        if (days < 7) return `${days}d ago`;
        return date.toLocaleDateString();
    }

    function escapeHtml(str) {
        if (str === null || str === undefined) return '';
        return String(str)
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;')
            .replace(/"/g, '&quot;')
            .replace(/'/g, '&#039;');
    }

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initInAppNotifications);
    } else {
        initInAppNotifications();
    }
})();
