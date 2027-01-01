/* BelieversMeet Workspace Navigation v2
 * Shared blue/indigo shell for authenticated application pages.
 * Sidebar visibility is a user preference; page and database authorization remain authoritative.
 */
(function () {
    'use strict';

    const root = document.getElementById('navbar');

    // The public Giving route is a donor checkout, not an authenticated workspace page.
    // Its lightweight donor header is rendered by giving.html.
    if (document.documentElement.classList.contains('bm-public-donor-mode')) {
        if (root) root.replaceChildren();
        return;
    }

    if (!root) return;

    const SIDEBAR_PREF_KEY = 'bmWorkspaceSidebarHidden';
    const MOBILE_QUERY = '(max-width: 767px)';

    let resolveBranchContextReady;
    let branchContextReadySettled = false;
    window.BelieversMeetBranchContextReady = new Promise(resolve => {
        resolveBranchContextReady = value => {
            if (branchContextReadySettled) return;
            branchContextReadySettled = true;
            resolve(value);
        };
    });

    // Navigation icons are part of the shared shell. A few legacy pages do not
    // load Font Awesome themselves, so guarantee the icon font before rendering.
    function ensureIconStylesheet() {
        const hasFontAwesome = Array.from(document.querySelectorAll('link[rel="stylesheet"]'))
            .some(link => /font-awesome|fontawesome/i.test(link.href || ''));
        if (hasFontAwesome) return;

        const link = document.createElement('link');
        link.rel = 'stylesheet';
        link.href = 'https://cdnjs.cloudflare.com/ajax/libs/font-awesome/6.5.1/css/all.min.css';
        link.crossOrigin = 'anonymous';
        document.head.appendChild(link);
    }

    const escapeHtml = value => String(value ?? '').replace(/[&<>"']/g, char => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    })[char]);

    async function initializeBranchContext(client, userId) {
        async function fetchOptions() {
            const { data, error } = await client.rpc('list_my_active_branch_context_options');
            if (error) throw error;
            return (Array.isArray(data) ? data : []).filter(option =>
                option &&
                typeof option.organization_id === 'string' &&
                typeof option.branch_id === 'string' &&
                typeof option.branch_name === 'string' &&
                typeof option.organization_name === 'string'
            ).map(option => ({
                organization_id: option.organization_id,
                organization_name: option.organization_name,
                branch_id: option.branch_id,
                branch_name: option.branch_name,
                is_primary: option.is_primary === true,
                branch_roles: Array.isArray(option.branch_roles)
                    ? option.branch_roles.filter(role => typeof role === 'string')
                    : []
            }));
        }

        let options;
        try {
            options = await fetchOptions();
        } catch (error) {
            console.warn('Active branch context options are unavailable; using the legacy church context.', error);
            window.BelieversMeetBranchContext = null;
            return null;
        }

        const storageKey = 'bmActiveBranchContext:v1:' + String(userId || '');
        let preferredId = null;
        try { preferredId = window.localStorage.getItem(storageKey); } catch (_) {}
        let selected = options.find(option => option.branch_id === preferredId) ||
            options.find(option => option.is_primary) || options[0] || null;

        const persist = option => {
            try {
                if (option) window.localStorage.setItem(storageKey, option.branch_id);
                else window.localStorage.removeItem(storageKey);
            } catch (error) {
                console.warn('Active branch preference could not be saved; server authorization remains authoritative.', error);
            }
        };
        persist(selected);

        const api = {
            getOptions: () => options.map(option => ({ ...option, branch_roles: [...option.branch_roles] })),
            getSelectedBranch: () => selected ? { ...selected, branch_roles: [...selected.branch_roles] } : null,
            getSelectedBranchId: () => selected?.branch_id || null,
            async refresh() {
                options = await fetchOptions();
                if (!options.some(option => option.branch_id === selected?.branch_id)) {
                    selected = options.find(option => option.is_primary) || options[0] || null;
                    persist(selected);
                }
                return this.getOptions();
            },
            async select(branchId) {
                // Revalidate against the server before storing a branch preference.
                options = await fetchOptions();
                const next = options.find(option => option.branch_id === branchId);
                if (!next) {
                    selected = options.find(option => option.is_primary) || options[0] || null;
                    persist(selected);
                    throw new Error('That branch is no longer available to your account. Choose an active branch.');
                }
                selected = next;
                persist(selected);
                window.dispatchEvent(new CustomEvent('bm:active-branch-changed', {
                    detail: { branch: this.getSelectedBranch() }
                }));
                return this.getSelectedBranch();
            }
        };

        window.BelieversMeetBranchContext = api;
        return api;
    }

    function mountBranchContextSwitcher() {
        const host = root.querySelector('#bm-workspace-branch-context');
        const select = root.querySelector('#bm-workspace-branch-select');
        const api = window.BelieversMeetBranchContext;
        if (!host || !select ||
            !document.body.hasAttribute('data-bm-active-branch-workspace') || !api) return;

        const options = api.getOptions();
        if (options.length <= 1) return;

        const organizations = new Map();
        options.forEach(option => {
            if (!organizations.has(option.organization_id)) {
                organizations.set(option.organization_id, {
                    name: option.organization_name,
                    branches: []
                });
            }
            organizations.get(option.organization_id).branches.push(option);
        });

        select.replaceChildren();
        organizations.forEach(organization => {
            const group = document.createElement('optgroup');
            group.label = organization.name;
            organization.branches.forEach(branch => {
                const item = document.createElement('option');
                item.value = branch.branch_id;
                item.textContent = branch.branch_name;
                group.appendChild(item);
            });
            select.appendChild(group);
        });
        select.value = api.getSelectedBranchId() || '';
        host.classList.remove('hidden');

        select.addEventListener('change', async () => {
            const previous = api.getSelectedBranchId();
            select.disabled = true;
            host.setAttribute('aria-busy', 'true');
            try {
                await api.select(select.value);
                window.location.reload();
            } catch (error) {
                select.value = previous || '';
                window.alert(error?.message || 'The branch context could not be changed. Refresh and try again.');
            } finally {
                select.disabled = false;
                host.removeAttribute('aria-busy');
            }
        });
    }

    const safeImageUrl = value => {
        if (typeof value !== 'string' || !value.trim()) return '';
        try {
            const url = new URL(value, window.location.href);
            return ['https:', 'http:'].includes(url.protocol) && !url.username && !url.password ? url.href : '';
        } catch (_) {
            return '';
        }
    };

    function currentFile() {
        return (window.location.pathname.split('/').pop() || 'feed.html').toLowerCase();
    }

    function isActiveProfile(profile) {
        return profile?.status === 'active' && profile?.is_blocked !== true;
    }

    function buildSections(profile, isPlatformAdmin, canManageChurchContent, canAccessAccounting = false) {
        const canAccessPastoralCare = profile?.__bmCanAccessPastoralCare === true;
        const canManagePastoralCare = profile?.__bmCanManagePastoralCare === true;
        const canManageOrganizationGovernance = profile?.__bmCanManageOrganizationGovernance === true;
        const canAccessOrganizationGovernanceAudit = profile?.__bmCanAccessOrganizationGovernanceAudit === true;
        const canAccessBranchCollaborations = profile?.__bmCanAccessBranchCollaborations === true;
        const canAccessNetworkIntelligence = profile?.__bmCanAccessNetworkIntelligence === true;
        const canAccessOrganizationAffiliations = profile?.__bmCanAccessOrganizationAffiliations === true;
        const canAccessDiscipleshipAdmin = profile?.__bmCanAccessDiscipleshipAdmin === true;
        const role = String(profile?.role || '').trim().toLowerCase();
        const active = isActiveProfile(profile);
        const canUseLeadershipInbox = active && ['pastor', 'deacon'].includes(role);
        const canManageLeadershipRouting = active &&
            role === 'church_admin' &&
            canManageChurchContent === true;
        // The Church Dashboard is reserved for active, unblocked Church Admins.
        // Keep the legacy Admin Panel role alias separate; it does not grant Dashboard access.
        const canSeeChurchDashboard = active && profile?.is_blocked === false && role === 'church_admin';
        const canSeeAdmin = isPlatformAdmin || (active && ['church_admin', 'admin'].includes(role));
        const canSeeAccounting = isPlatformAdmin || (active && (
            ['finance', 'church_admin', 'admin'].includes(role) || canAccessAccounting === true
        ));

        const sections = [
            {
                label: 'Workspace', icon: 'fa-compass', open: true,
                items: [
                    { href: 'workspace-guide.html', label: 'My Guide', icon: 'fa-compass' },
                    { href: 'feed.html', label: 'Launchpad', icon: 'fa-house' },
                    ...(canSeeChurchDashboard ? [{ href: 'church-dashboard.html', label: 'Dashboard', icon: 'fa-chart-line' }] : [])
                ]
            },
            {
                label: 'Church Community', icon: 'fa-users', open: true,
                items: [
                    { href: 'directory.html', label: 'Business Listings', icon: 'fa-store' },
                    { href: 'chat.html', label: 'Inbox', icon: 'fa-envelope' },
                    { href: 'groups.html', label: 'Groups', icon: 'fa-people-group' },
                    { href: 'fellowship-connect.html', label: 'Fellowship Connect', icon: 'fa-user-group' },
                    { href: 'events.html', label: 'Events', icon: 'fa-calendar-days' }
                ]
            },
            {
                label: 'Ministry', icon: 'fa-church', open: true,
                items: [
                    { href: 'sermons.html', label: 'Sermons & Media', icon: 'fa-book-bible' },
                    ...(active ? [{ href: 'discipleship-academy.html', label: 'Discipleship Academy', icon: 'fa-graduation-cap' }] : []),
                    ...(canAccessDiscipleshipAdmin ? [{ href: 'discipleship-admin.html', label: 'Academy Administration', icon: 'fa-chalkboard-user' }] : []),
                    { href: 'programmes.html', label: 'Programmes', icon: 'fa-calendar-check' },
                    ...(active ? [{ href: 'attendance.html', label: 'Attendance & Check-In', icon: 'fa-clipboard-check' }] : []),
                    ...(active ? [{ href: 'visitors.html', label: 'Visitors & Follow-Up', icon: 'fa-handshake-angle' }] : []),
                    { href: 'prayer-wall.html', label: 'Prayer Wall', icon: 'fa-hands-praying' },
                    ...(canAccessPastoralCare ? [{ href: 'pastoral-care.html', label: 'Pastoral Care', icon: 'fa-hand-holding-heart' }] : []),
                    { href: 'testimonies.html', label: 'Testimonies', icon: 'fa-heart' },
                    { href: 'gallery.html', label: 'Gallery', icon: 'fa-images' },
                    { href: 'volunteer.html', label: 'Volunteer', icon: 'fa-handshake-angle' },
                    ...(canUseLeadershipInbox ? [{ href: 'leadership-inbox.html', label: 'Leadership Inbox', icon: 'fa-inbox' }] : [])
                ]
            },
            {
                label: 'Giving & Finance', icon: 'fa-wallet', open: canSeeAccounting,
                items: [
                    { href: 'giving.html', label: 'Giving', icon: 'fa-hand-holding-heart' },
                    { href: 'giving-history.html', label: 'Giving History', icon: 'fa-receipt' },
                    ...(active && role === 'church_admin' ? [{ href: 'subscriptions.html', label: 'Subscriptions & Billing', icon: 'fa-file-invoice-dollar' }] : []),
                    ...(canSeeAccounting ? [{ href: 'accounting.html', label: 'Accounting', icon: 'fa-calculator' }] : []),
                    ...(canManageChurchContent ? [{ href: 'accounting-team.html', label: 'Accounting Team', icon: 'fa-people-arrows-left-right' }] : [])
                ]
            },
            {
                label: 'Resources', icon: 'fa-folder-open', open: false,
                items: [
                    { href: 'system-flow.html', label: 'How It Works & Help', icon: 'fa-book-open' },
                    { href: 'documents.html', label: 'File Manager', icon: 'fa-folder' },
                    { href: 'profile.html', label: 'My Profile', icon: 'fa-user-circle' },
                    { href: 'settings.html', label: 'Settings', icon: 'fa-gear' },
                    { href: 'community-standards.html', label: 'Community Standards', icon: 'fa-shield-halved' },
                    { href: 'believersmeet-ai.html', label: 'Ask BelieversMeet AI', icon: 'fa-robot' }
                ]
            }
        ];

        // Keep Organization Governance and its History together as one
        // workspace. The server-backed flags still control each destination.
        const governanceItems = [];
        if (canManageOrganizationGovernance) {
            governanceItems.push({ href: 'organization-governance.html', label: 'Governance Overview', icon: 'fa-building-shield' });
        }
        if (canAccessOrganizationGovernanceAudit) {
            governanceItems.push({ href: 'governance-audit.html', label: 'Governance History', icon: 'fa-clipboard-list' });
        }
        if (governanceItems.length) {
            sections.push({ label: 'Organization Governance', icon: 'fa-building-shield', open: false, items: governanceItems });
        }

        // Network-level tools are grouped separately from day-to-day church
        // administration so the governance workspace is easy to find.
        const networkItems = [];
        if (canAccessBranchCollaborations) {
            networkItems.push({ href: 'branch-collaborations.html', label: 'Branch Collaborations', icon: 'fa-people-arrows-left-right' });
        }
        if (canAccessNetworkIntelligence) {
            networkItems.push({ href: 'organization-intelligence.html', label: 'Network Intelligence', icon: 'fa-chart-pie' });
        }
        if (canAccessOrganizationAffiliations) {
            networkItems.push({ href: 'organization-affiliations.html', label: 'Network Affiliations', icon: 'fa-handshake' });
        }
        if (networkItems.length) {
            sections.push({ label: 'Organization Network', icon: 'fa-diagram-project', open: false, items: networkItems });
        }

        // Administration contains operational setup, not organization-level
        // governance or network oversight.
        const adminItems = [];
        if (canSeeAdmin || canManageChurchContent) {
            adminItems.push({ href: 'admin.html', label: 'Admin Panel', icon: 'fa-screwdriver-wrench' });
        }
        if (canManageLeadershipRouting) {
            adminItems.push({ href: 'leadership-routing.html', label: 'Leadership Routing', icon: 'fa-users-gear' });
        }
        if (canManagePastoralCare) {
            adminItems.push({ href: 'pastoral-care-admin.html', label: 'Pastoral Care Setup', icon: 'fa-hand-holding-heart' });
        }
        if (adminItems.length) {
            sections.push({ label: 'Administration', icon: 'fa-shield-halved', open: false, items: adminItems });
        }

        // Platform-only section links replace the old second Super Admin navbar.
        // They live inside the shared responsive workspace sidebar and appear only
        // after the server-backed Super Admin allowlist check succeeds.
        if (isPlatformAdmin) {
            sections.push({
                label: 'Platform Administration',
                icon: 'fa-shield-halved',
                open: true,
                items: [
                    { href: 'super-admin.html', label: 'Control Center', icon: 'fa-gauge-high' },
                    { href: 'super-admin.html#super-admin-billing-section', label: 'Subscriptions & Billing', icon: 'fa-file-invoice-dollar' },
                    { href: 'super-admin.html#super-admin-churches-section', label: 'Church Approvals', icon: 'fa-church' },
                    { href: 'super-admin.html#super-admin-users-section', label: 'Platform Users', icon: 'fa-users' },
                    { href: 'super-admin.html#super-admin-announcements-section', label: 'Announcements & Broadcasts', icon: 'fa-bullhorn' },
                    { href: 'super-admin.html#terms-violation-reports-section', label: 'Terms & Violation Reports', icon: 'fa-file-contract' },
                    { href: 'super-admin.html#super-admin-moderation-section', label: 'Moderation Register', icon: 'fa-shield-halved' },
                    { href: 'super-admin.html#signup-attribution-section', label: 'Growth & Referral Insights', icon: 'fa-chart-line' },
                    { href: 'super-admin.html#super-admin-audit-section', label: 'Audit History', icon: 'fa-clipboard-check' }
                ]
            });
        }

        return sections;
    }

    function iconLink(item, active) {
        return `
            <a class="bm-workspace-link${active ? ' is-active' : ''}"
               href="${escapeHtml(item.href)}"
               ${active ? 'aria-current="page"' : ''}
               title="${escapeHtml(item.label)}">
                <i class="fas ${escapeHtml(item.icon)}" aria-hidden="true"></i>
                <span class="bm-workspace-link-label">${escapeHtml(item.label)}</span>
            </a>`;
    }

    function itemMatchesCurrentLocation(item, file = currentFile()) {
        const [pathAndQuery, hashPart] = String(item.href || '').split('#', 2);
        const targetFile = (pathAndQuery.split('?')[0].split('/').pop() || '').toLowerCase();
        const targetHash = hashPart ? `#${hashPart}` : '';
        return targetFile === file && (targetHash ? targetHash === window.location.hash : !window.location.hash);
    }

    function updateCurrentWorkspaceLink() {
        const file = currentFile();
        document.querySelectorAll('.bm-workspace-link').forEach(link => {
            const [pathAndQuery, hashPart] = String(link.getAttribute('href') || '').split('#', 2);
            const targetFile = (pathAndQuery.split('?')[0].split('/').pop() || '').toLowerCase();
            const targetHash = hashPart ? `#${hashPart}` : '';
            const active = targetFile === file &&
                (targetHash ? targetHash === window.location.hash : !window.location.hash);
            link.classList.toggle('is-active', active);
            if (active) link.setAttribute('aria-current', 'page');
            else link.removeAttribute('aria-current');
        });
    }

    function sectionMarkup(section, file) {
        const items = section.items.map(item => {
            return iconLink(item, itemMatchesCurrentLocation(item, file));
        }).join('');
        const activeInSection = section.items.some(item => itemMatchesCurrentLocation(item, file));
        return `
            <details class="bm-workspace-section" ${section.open || activeInSection ? 'open' : ''}>
                <summary>
                    <i class="fas ${escapeHtml(section.icon)}" aria-hidden="true"></i>
                    <span>${escapeHtml(section.label)}</span>
                    <i class="fas fa-chevron-down bm-workspace-section-chevron" aria-hidden="true"></i>
                </summary>
                <div class="bm-workspace-section-items">${items}</div>
            </details>`;
    }

    function readSidebarPreference() {
        try {
            return window.localStorage.getItem(SIDEBAR_PREF_KEY) === 'true';
        } catch (_) {
            return false;
        }
    }

    function saveSidebarPreference(hidden) {
        try {
            window.localStorage.setItem(SIDEBAR_PREF_KEY, hidden ? 'true' : 'false');
        } catch (error) {
            console.warn('Workspace sidebar preference could not be saved.', error);
        }
    }

    function applySidebarState() {
        const toggle = document.getElementById('bm-workspace-sidebar-toggle');
        const overlay = document.getElementById('bm-workspace-sidebar-overlay');
        const isMobile = window.matchMedia(MOBILE_QUERY).matches;

        document.body.classList.remove('bm-workspace-mobile-open');
        if (overlay) overlay.setAttribute('tabindex', '-1');

        if (isMobile) {
            document.body.classList.remove('bm-workspace-sidebar-hidden');
            if (toggle) toggle.setAttribute('aria-expanded', 'false');
            return;
        }

        const hidden = readSidebarPreference();
        document.body.classList.toggle('bm-workspace-sidebar-hidden', hidden);
        if (toggle) {
            toggle.setAttribute('aria-expanded', String(!hidden));
            toggle.setAttribute('title', hidden ? 'Show navigation' : 'Hide navigation');
        }
    }

    async function performLogout(event) {
        if (event) event.preventDefault();
        const client = window.sbClient || window.supabaseClient;
        if (!client?.auth) {
            window.location.replace('login.html');
            return;
        }
        try {
            const { error } = await client.auth.signOut();
            if (error) throw error;
            window.location.replace('login.html');
        } catch (error) {
            console.error('BelieversMeet sign-out failed:', error);
            window.alert('We could not sign you out. Please try again.');
        }
    }

    function ensureWorkspaceNotifications() {
        // The shared workspace shell is used by authenticated pages that do not
        // all carry the legacy page-specific notifications.js script tag.
        // Load the notification system once so its bell and unread state are
        // available consistently throughout the workspace.
        if (document.documentElement.classList.contains('bm-public-donor-mode')) return;

        const notificationScriptAlreadyPresent = Array.from(document.scripts).some(script => {
            if (!script.src) return false;
            try {
                return new URL(script.src, window.location.href).pathname.endsWith('/js/notifications.js');
            } catch (_) {
                return false;
            }
        });

        if (notificationScriptAlreadyPresent || document.getElementById('bm-workspace-notifications-loader')) return;

        const script = document.createElement('script');
        script.id = 'bm-workspace-notifications-loader';
        script.src = 'js/notifications.js?v=20261216-workspace-shell-v1';
        script.async = false;
        script.addEventListener('error', () => {
            console.error('BelieversMeet workspace notifications could not be loaded.');
        }, { once: true });
        document.body.appendChild(script);
    }

    function ensureWorkspaceAppearance() {
        const assets = [
            {
                marker: 'data-bm-theme-script',
                src: 'js/theme.js?v=20261222-theme-v1',
                globalName: 'BelieversMeetTheme'
            },
            {
                marker: 'data-bm-seasonal-script',
                src: 'js/seasonal-ambiance.js?v=20261222-seasons-v1',
                globalName: 'BelieversMeetSeasonalAmbiance'
            }
        ];

        assets.forEach(asset => {
            if (window[asset.globalName]) {
                window[asset.globalName].mount(root);
                return;
            }
            let script = document.querySelector('script[' + asset.marker + ']');
            if (!script) {
                script = document.createElement('script');
                script.src = asset.src;
                script.async = true;
                script.setAttribute(asset.marker, 'true');
                script.addEventListener('load', () => window[asset.globalName]?.mount(root), { once: true });
                document.head.appendChild(script);
            } else {
                script.addEventListener('load', () => window[asset.globalName]?.mount(root), { once: true });
            }
        });
    }

    function render(profile, isPlatformAdmin, canManageChurchContent, canAccessAccounting = false) {
        const file = currentFile();
        const sections = buildSections(profile, isPlatformAdmin, canManageChurchContent, canAccessAccounting);
        ensureIconStylesheet();
        const displayName = profile?.display_name || profile?.full_name || 'My Account';
        const avatar = safeImageUrl(profile?.avatar_url || profile?.profile_picture || '');
        const initial = String(displayName).trim().charAt(0).toUpperCase() || 'U';

        root.innerHTML = `
            <header class="bm-workspace-topbar" role="banner">
                <div class="bm-workspace-brand-area">
                    <button type="button" class="bm-workspace-icon-button bm-workspace-menu-toggle"
                            id="bm-workspace-sidebar-toggle" aria-label="Toggle navigation" aria-expanded="true" title="Hide navigation">
                        <i class="fas fa-bars" aria-hidden="true"></i>
                    </button>
                    <a class="bm-workspace-brand" href="feed.html" aria-label="Open church workspace">
                        <span class="bm-workspace-brand-mark">
                            <img class="bm-platform-logo" src="images/BELIEVERS.LOGO.png" alt="BelieversMeet logo">
                        </span>
                        <span data-bm-church-name>BelieversMeet</span>
                    </a>
                </div>

                <div id="bm-workspace-branch-context" class="bm-workspace-branch-context hidden" aria-label="Active branch context">
                    <label for="bm-workspace-branch-select">ACTIVE BRANCH</label>
                    <select id="bm-workspace-branch-select" aria-label="Select active branch"></select>
                </div>

                <div class="bm-workspace-topbar-actions flex items-center">
                    <!-- Existing notifications.js inserts its bell before this hidden anchor. -->
                    <button type="button" class="bm-workspace-notification-anchor" title="Log out" aria-label="Log out" tabindex="-1" hidden></button>
                    <button type="button" id="bm-theme-toggle" data-bm-theme-toggle class="bm-workspace-icon-button" aria-label="Switch theme" title="Switch theme" aria-pressed="false">
                        <i class="fas fa-moon" data-bm-theme-icon aria-hidden="true"></i>
                        <span class="sr-only" data-bm-theme-label>Switch theme</span>
                    </button>
                    <a href="profile.html" id="bm-workspace-profile-link" class="bm-workspace-avatar-link" aria-label="Open profile" title="${escapeHtml(displayName)}">
                        ${avatar ? `<img id="bm-workspace-user-avatar" src="${escapeHtml(avatar)}" alt="" referrerpolicy="no-referrer">` : `<span id="bm-workspace-user-initial">${escapeHtml(initial)}</span>`}
                    </a>
                </div>
            </header>
            <div class="bm-community-standards-banner" role="note" aria-label="Community Standards">
                <span><strong>BelieversMeet Community Standard:</strong> Keep every interaction respectful. Vulgar, sexually explicit, abusive and threatening communication is not permitted and may be automatically blocked.</span>
                <a href="community-standards.html">Read the policy</a>
            </div>

            <button type="button" id="bm-workspace-sidebar-overlay" class="bm-workspace-sidebar-overlay" aria-label="Close navigation" tabindex="-1"></button>
            <aside class="bm-workspace-sidebar" id="bm-workspace-sidebar" aria-label="Main navigation">
                <div class="bm-workspace-sidebar-scroll">
                    ${sections.map(section => sectionMarkup(section, file)).join('')}
                </div>
                <div class="bm-workspace-sidebar-footer">
                    <div class="bm-workspace-sidebar-brand-note">
                        <span class="bm-workspace-status-dot" aria-hidden="true"></span>
                        <span>BelieversMeet Workspace</span>
                    </div>
                    <button type="button" class="bm-workspace-side-logout" data-bm-workspace-logout title="Log out" aria-label="Log out">
                        <i class="fas fa-right-from-bracket" aria-hidden="true"></i>
                        <span>Log out</span>
                    </button>
                </div>
            </aside>`;

        // notifications.js can initialize in parallel with this async navigation.
        // If it found a legacy profile link before this shell rendered, move its bell
        // into the new top-bar actions rather than leaving it stranded in page content.
        const existingBell = document.getElementById('notification-bell-container');
        const topbarActions = root.querySelector('.bm-workspace-topbar-actions');
        const notificationAnchor = topbarActions?.querySelector('.bm-workspace-notification-anchor');
        if (existingBell && topbarActions && !topbarActions.contains(existingBell)) {
            topbarActions.insertBefore(existingBell, notificationAnchor || topbarActions.querySelector('#bm-workspace-profile-link') || null);
        }

        document.body.classList.add('bm-workspace-shell');
        mountBranchContextSwitcher();
        bindInteractions();
        applySidebarState();
        ensureWorkspaceAppearance();
        ensureWorkspaceNotifications();
        ensureCommunityModeration();
        if (isActiveProfile(profile)) ensureGlobalAssistant();

        // The branding loader may have run before the asynchronous shell rendered.
        // Refresh now so the authenticated church logo is applied after its image exists.
        if (window.BelieversMeetChurchBranding?.refresh) {
            void window.BelieversMeetChurchBranding.refresh(
                window.BelieversMeetBranchContext?.getSelectedBranchId?.() || profile?.church_id || undefined
            );
        }
    }

    function ensureCommunityModeration() {
        if (window.BMCommunityModerationReady) return window.BMCommunityModerationReady;

        const script = document.getElementById('bm-community-moderation-loader') ||
            document.createElement('script');
        script.id = 'bm-community-moderation-loader';
        script.src = 'js/community-moderation.js?v=20261228-community-standards-v1';
        script.async = false;

        window.BMCommunityModerationReady = new Promise((resolve, reject) => {
            script.addEventListener('load', () => resolve(window.BMCommunityModeration), { once: true });
            script.addEventListener('error', () => {
                console.error('BelieversMeet Community Standards review helper could not be loaded.');
                resolve(null);
            }, { once: true });
        });

        if (!window.BMCommunityModeration) {
            const placeholder = Object.freeze({
                review: async (...args) => {
                    await window.BMCommunityModerationReady;
                    const helper = window.BMCommunityModeration;
                    if (!helper || helper === placeholder) {
                        throw new Error('Community Standards review is unavailable. Your content has not been published.');
                    }
                    return helper.review(...args);
                }
            });
            window.BMCommunityModeration = placeholder;
        }

        if (!script.isConnected) document.head.appendChild(script);
        return window.BMCommunityModerationReady;
    }

    function ensureGlobalAssistant() {
        if (document.documentElement.classList.contains('bm-public-donor-mode')) return;
        if (window.BelieversMeetAIGlobal?.mount) {
            window.BelieversMeetAIGlobal.mount();
            return;
        }
        if (document.querySelector('script[data-bm-ai-global]')) return;
        const script = document.createElement('script');
        script.src = 'js/believersmeet-ai-global.js?v=20261223-global-ai-v1';
        script.async = true;
        script.dataset.bmAiGlobal = 'true';
        script.addEventListener('load', () => window.BelieversMeetAIGlobal?.mount(), { once: true });
        document.head.appendChild(script);
    }

    function bindInteractions() {
        updateCurrentWorkspaceLink();
        window.addEventListener('hashchange', updateCurrentWorkspaceLink);
        const toggle = document.getElementById('bm-workspace-sidebar-toggle');
        const overlay = document.getElementById('bm-workspace-sidebar-overlay');
        if (toggle) {
            toggle.addEventListener('click', () => {
                if (window.matchMedia(MOBILE_QUERY).matches) {
                    const open = document.body.classList.toggle('bm-workspace-mobile-open');
                    toggle.setAttribute('aria-expanded', String(open));
                    toggle.setAttribute('title', open ? 'Close navigation' : 'Open navigation');
                    if (overlay) overlay.setAttribute('tabindex', open ? '0' : '-1');
                } else {
                    const hidden = !document.body.classList.contains('bm-workspace-sidebar-hidden');
                    document.body.classList.toggle('bm-workspace-sidebar-hidden', hidden);
                    saveSidebarPreference(hidden);
                    toggle.setAttribute('aria-expanded', String(!hidden));
                    toggle.setAttribute('title', hidden ? 'Show navigation' : 'Hide navigation');
                }
            });
        }

        const closeMobileSidebar = () => {
            document.body.classList.remove('bm-workspace-mobile-open');
            if (overlay) overlay.setAttribute('tabindex', '-1');
            if (toggle) {
                toggle.setAttribute('aria-expanded', 'false');
                toggle.setAttribute('title', 'Open navigation');
            }
        };

        if (overlay) overlay.addEventListener('click', closeMobileSidebar);

        document.querySelectorAll('[data-bm-workspace-logout]').forEach(button => {
            button.addEventListener('click', performLogout);
        });

        document.addEventListener('click', event => {
            if (window.matchMedia(MOBILE_QUERY).matches &&
                document.body.classList.contains('bm-workspace-mobile-open') &&
                event.target.closest('.bm-workspace-link')) {
                closeMobileSidebar();
            }
        });

        document.addEventListener('keydown', event => {
            if (event.key === 'Escape') {
                closeMobileSidebar();
            }
        });

        window.addEventListener('resize', applySidebarState);
    }

    async function initialize() {
        let profile = null;
        let isPlatformAdmin = false;
        let canManageChurchContent = false;
        let canAccessAccounting = false;
        let canAccessPastoralCare = false;
        let canManagePastoralCare = false;
        let canManageOrganizationGovernance = false;
        let canAccessOrganizationGovernanceAudit = false;
        let canAccessBranchCollaborations = false;
        let canAccessNetworkIntelligence = false;
        let canAccessOrganizationAffiliations = false;
        let canAccessDiscipleshipAdmin = false;
        let branchContext = null;

        try {
            let attempts = 0;
            while (!window.sbClient && attempts < 20) {
                await new Promise(resolve => setTimeout(resolve, 150));
                attempts++;
            }

            const client = window.sbClient || window.supabaseClient;
            if (client?.auth) {
                const { data: authData, error: authError } = await client.auth.getUser();
                if (authError) throw authError;
                const user = authData?.user;
                if (user) {
                    const [{ data: profileData, error: profileError }, { data: adminResult, error: adminError }] = await Promise.all([
                        client.from('profiles')
                            .select('role, church_id, status, is_blocked, display_name, full_name, avatar_url')
                            .eq('id', user.id)
                            .maybeSingle(),
                        client.rpc('is_super_admin')
                    ]);

                    if (profileError) console.warn('Workspace profile navigation data unavailable:', profileError);
                    profile = profileData || null;
                    if (profile && isActiveProfile(profile)) {
                        branchContext = await initializeBranchContext(client, user.id);
                    }
                    const navigationChurchId = branchContext ? branchContext.getSelectedBranchId() : (profile?.church_id || null);
                    if (adminError) console.warn('Platform administrator navigation check failed:', adminError);
                    isPlatformAdmin = !adminError && adminResult === true;

                    // Organization Governance navigation is shown only after the
                    // server-backed Owner/Administrator options RPC confirms access.
                    // Missing P3.1/M2 migrations fail closed and do not affect the
                    // existing single-church navigation.
                    if (profile && isActiveProfile(profile) && !isPlatformAdmin) {
                        // Network Affiliations is available to active Owners even
                        // in a single-church organisation. It is separate from
                        // multi-branch Governance and never grants private data access.
                        try {
                            const { data: affiliationOptions, error: affiliationOptionsError } =
                                await client.rpc('list_my_organization_affiliation_options');
                            if (affiliationOptionsError) throw affiliationOptionsError;
                            canAccessOrganizationAffiliations =
                                Array.isArray(affiliationOptions) && affiliationOptions.length > 0;
                        } catch (affiliationOptionsError) {
                            console.warn('Network affiliation navigation check failed closed:', affiliationOptionsError);
                            canAccessOrganizationAffiliations = false;
                        }

                        try {
                            const { data: organizationOptions, error: organizationOptionsError } =
                                await client.rpc('list_my_organization_governance_options');
                            if (organizationOptionsError) throw organizationOptionsError;
                            canManageOrganizationGovernance =
                                Array.isArray(organizationOptions) && organizationOptions.length > 0;
                        } catch (organizationGovernanceError) {
                            console.warn('Organization governance navigation check failed closed:', organizationGovernanceError);
                            canManageOrganizationGovernance = false;
                        }

                        // Governance history is a separate permission surface:
                        // active Owner/Admin/Auditor roles may view it, but Auditor
                        // access does not unlock the people-management directory.
                        try {
                            const { data: auditOptions, error: auditOptionsError } =
                                await client.rpc('list_my_organization_audit_options');
                            if (auditOptionsError) throw auditOptionsError;
                            canAccessOrganizationGovernanceAudit =
                                Array.isArray(auditOptions) && auditOptions.length > 0;
                        } catch (governanceAuditError) {
                            console.warn('Governance history navigation check failed closed:', governanceAuditError);
                            canAccessOrganizationGovernanceAudit = false;
                        }

                        // P3.2 collaboration navigation is independently gated by
                        // the server-backed list of organizations and exact branches
                        // where this account may propose or coordinate collaboration.
                        try {
                            const { data: collaborationOptions, error: collaborationOptionsError } =
                                await client.rpc('list_my_branch_collaboration_options');
                            if (collaborationOptionsError) throw collaborationOptionsError;
                            canAccessBranchCollaborations =
                                Array.isArray(collaborationOptions) && collaborationOptions.length > 0;
                        } catch (collaborationOptionsError) {
                            console.warn('Branch collaboration navigation check failed closed:', collaborationOptionsError);
                            canAccessBranchCollaborations = false;
                        }
                        
                        // P3.3 network intelligence is separately permission-gated
                        // for active Organization Owners, Administrators and Auditors.
                        try {
                            const { data: intelligenceOptions, error: intelligenceOptionsError } =
                                await client.rpc('list_my_organization_intelligence_options');
                            if (intelligenceOptionsError) throw intelligenceOptionsError;
                            canAccessNetworkIntelligence =
                                Array.isArray(intelligenceOptions) && intelligenceOptions.length > 0;
                        } catch (intelligenceOptionsError) {
                            console.warn('Network intelligence navigation check failed closed:', intelligenceOptionsError);
                            canAccessNetworkIntelligence = false;
                        }
                    }


                    if (isActiveProfile(profile) && !isPlatformAdmin) {
                        try {
                            const { data: academyOptions, error: academyOptionsError } =
                                await client.rpc('list_my_discipleship_admin_options');
                            if (academyOptionsError) throw academyOptionsError;
                            const hasCurriculumScope = Array.isArray(academyOptions?.organizations)
                                && academyOptions.organizations.length > 0;
                            const hasBranchScope = Array.isArray(academyOptions?.branches)
                                && academyOptions.branches.length > 0;
                            let hasAssignedCohort = false;
                            if (navigationChurchId) {
                                const { error: cohortAccessError } = await client.rpc(
                                    'list_my_discipleship_cohorts',
                                    { p_church_id: navigationChurchId }
                                );
                                hasAssignedCohort = !cohortAccessError;
                            }
                            canAccessDiscipleshipAdmin =
                                hasCurriculumScope || hasBranchScope || hasAssignedCohort;
                        } catch (academyOptionsError) {
                            console.warn('Discipleship Academy administration navigation check failed closed:', academyOptionsError);
                            canAccessDiscipleshipAdmin = false;
                        }
                    }

                    if (navigationChurchId && isActiveProfile(profile) && !isPlatformAdmin) {
                        const [
                            { data: managerResult, error: managerError },
                            { data: accountingResult, error: accountingError }
                        ] = await Promise.all([
                            client.rpc('can_manage_church_content', { p_church_id: navigationChurchId }),
                            client.rpc('has_church_financial_permission', {
                                p_church_id: navigationChurchId,
                                p_permission_key: 'accounting.accounts.read'
                            })
                        ]);
                        if (managerError) {
                            console.warn('Church-management navigation check failed:', managerError);
                        } else {
                            canManageChurchContent = managerResult === true;
                        }
                        if (accountingError) {
                            console.warn('Assigned financial-role navigation check failed:', accountingError);
                        } else {
                            canAccessAccounting = accountingResult === true;
                        }

                        // P2 Pastoral Care navigation is revealed only after the
                        // role-specific server RPC confirms access. Missing migrations,
                        // stale retention heartbeats and permission errors fail closed.
                        const role = String(profile.role || '').trim().toLowerCase();
                        try {
                            if (role === 'church_admin') {
                                const { error } = await client.rpc('get_pastoral_care_admin_policy', {
                                    p_church_id: navigationChurchId
                                });
                                canManagePastoralCare = !error;
                            } else if (role === 'pastor') {
                                const { error } = await client.rpc('get_my_pastoral_care_inbox');
                                canAccessPastoralCare = !error;
                            } else if (role === 'member') {
                                // Keep the member's Pastoral Care entry point available for
                                // their own existing requests even after new intake is disabled.
                                // Both RPCs enforce requester ownership and current membership.
                                const [policyResult, requestsResult] = await Promise.all([
                                    client.rpc('get_pastoral_care_intake_policy'),
                                    client.rpc('get_my_pastoral_care_requests')
                                ]);
                                const policy = Array.isArray(policyResult.data)
                                    ? policyResult.data[0]
                                    : policyResult.data;
                                const intakeEnabled = !policyResult.error && policy?.is_enabled === true;
                                const hasOwnRequests = !requestsResult.error
                                    && Array.isArray(requestsResult.data)
                                    && requestsResult.data.length > 0;
                                canAccessPastoralCare = intakeEnabled || hasOwnRequests;
                            }
                        } catch (pastoralCareError) {
                            console.warn('Pastoral Care navigation check failed closed:', pastoralCareError);
                            canAccessPastoralCare = false;
                            canManagePastoralCare = false;
                        }
                    } else {
                        canManageChurchContent = isPlatformAdmin;
                    }
                }
            }
        } catch (error) {
            console.warn('Workspace navigation initialized with restricted menu:', error);
        }

        resolveBranchContextReady(branchContext);

        if (profile) {
            // Keep the established four-argument render contract used elsewhere
            // while carrying the server-confirmed P2 navigation gates with the
            // authenticated profile object.
            profile.__bmCanAccessPastoralCare = canAccessPastoralCare;
            profile.__bmCanManagePastoralCare = canManagePastoralCare;
            profile.__bmCanManageOrganizationGovernance = canManageOrganizationGovernance;
            profile.__bmCanAccessOrganizationGovernanceAudit = canAccessOrganizationGovernanceAudit;
            profile.__bmCanAccessBranchCollaborations = canAccessBranchCollaborations;
            profile.__bmCanAccessNetworkIntelligence = canAccessNetworkIntelligence;
            profile.__bmCanAccessOrganizationAffiliations = canAccessOrganizationAffiliations;
            profile.__bmCanAccessDiscipleshipAdmin = canAccessDiscipleshipAdmin;
        }
        render(profile, isPlatformAdmin, canManageChurchContent, canAccessAccounting);
    }

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initialize, { once: true });
    } else {
        void initialize();
    }
})();
