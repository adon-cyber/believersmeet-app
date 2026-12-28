/* Role-aware signed-in landing guide.
 * Links are navigation only; each destination keeps its own server-side authorization.
 */
(function () {
    'use strict';

    const state = { client: null, user: null, profile: null, isPlatformAdmin: false, destination: 'feed.html' };
    const $ = id => document.getElementById(id);

    const escapeHtml = value => String(value ?? '').replace(/[&<>"']/g, ch => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    })[ch]);

    function showStatus(message, kind = 'info') {
        const node = $('guide-status');
        if (!node) return;
        node.className = 'mb-6 rounded-xl border px-4 py-3 text-sm';
        const styles = kind === 'error'
            ? ['border-rose-200', 'bg-rose-50', 'text-rose-800']
            : kind === 'warning'
                ? ['border-amber-200', 'bg-amber-50', 'text-amber-900']
                : ['border-blue-200', 'bg-blue-50', 'text-blue-800'];
        node.classList.add(...styles);
        node.textContent = message;
        node.classList.remove('hidden');
    }

    async function waitForClient() {
        for (let attempt = 0; attempt < 40; attempt += 1) {
            const client = window.sbClient || window.supabaseClient;
            if (client?.auth) return client;
            await new Promise(resolve => setTimeout(resolve, 100));
        }
        throw new Error('BelieversMeet could not connect. Refresh the page and try again.');
    }

    function card(icon, title, description, links) {
        return '<article class="bm-guide-card flex h-full flex-col p-5">' +
            '<div class="bm-guide-icon"><i class="fas ' + escapeHtml(icon) + '"></i></div>' +
            '<h3 class="mt-4 text-base font-bold text-slate-900">' + escapeHtml(title) + '</h3>' +
            '<p class="mt-2 text-sm leading-6 text-slate-600">' + escapeHtml(description) + '</p>' +
            '<div class="mt-auto flex flex-wrap gap-x-4 gap-y-2 pt-4">' +
            links.map(link => '<a class="bm-guide-link" href="' + escapeHtml(link.href) + '">' +
                escapeHtml(link.label) + ' <i class="fas fa-arrow-right text-xs"></i></a>').join('') +
            '</div></article>';
    }

    function roleCards(role) {
        const common = [
            card('fa-comments', 'Connect with your church family',
                'Share updates, use your inbox and take part in groups and church activities.',
                [{ href: 'feed.html', label: 'Community feed' }, { href: 'chat.html', label: 'Inbox' }, { href: 'groups.html', label: 'Groups' }]),
            card('fa-calendar-days', 'Events and ministry',
                'Find church activities, register for events, view programmes and discover teaching resources.',
                [{ href: 'events.html', label: 'Events' }, { href: 'programmes.html', label: 'Programmes' }, { href: 'sermons.html', label: 'Sermons & media' }])
        ];

        if (state.isPlatformAdmin) {
            return [
                card('fa-shield-halved', 'Platform control centre',
                    'Oversee platform operations, church approvals, users, subscription governance and moderation through the protected platform workspace.',
                    [{ href: 'super-admin.html', label: 'Platform control centre' }]),
                card('fa-chart-line', 'Platform oversight',
                    'Review platform-level administration and audit areas. Church-private Pastoral Care notes are not part of routine platform administrator access.',
                    [{ href: 'super-admin.html#super-admin-churches-section', label: 'Church approvals' }, { href: 'super-admin.html#super-admin-audit-section', label: 'Audit history' }]),
                card('fa-book-open', 'Product documentation',
                    'Use the system handbook for the full explanation of how churches, members and ministry teams work.',
                    [{ href: 'system-flow.html', label: 'Full handbook' }])
            ];
        }

        if (role === 'church_admin' || role === 'admin') {
            return [
                card('fa-gauge-high', 'Church operations',
                    'Manage the church workspace, member administration, church dashboard and subscriptions. Your role and subscription status are checked again inside each area.',
                    [{ href: 'admin.html', label: 'Admin Panel' }, { href: 'church-dashboard.html', label: 'Church dashboard' }, { href: 'subscriptions.html', label: 'Billing' }]),
                card('fa-users', 'Members and leadership',
                    'Support member onboarding, appoint church leaders and manage the workflows each role is permitted to use.',
                    [{ href: 'admin.html#members', label: 'Member management' }, { href: 'leadership-routing.html', label: 'Leadership routing' }]),
                card('fa-calendar-check', 'Church life and follow-up',
                    'Publish events and programmes, record attendance, welcome visitors and coordinate eligible Pastoral Care service settings.',
                    [{ href: 'admin-events.html', label: 'Event administration' }, { href: 'attendance.html', label: 'Attendance' }, { href: 'visitors.html', label: 'Visitors' }, { href: 'pastoral-care-admin.html', label: 'Pastoral Care setup' }]),
                card('fa-calculator', 'Finance and reporting',
                    'Review accounting areas according to your approved finance permissions and church separation of duties.',
                    [{ href: 'accounting.html', label: 'Accounting' }, { href: 'accounting-team.html', label: 'Finance team' }])
            ];
        }

        if (role === 'finance') {
            return [
                card('fa-calculator', 'Accounting workspace',
                    'Work with the finance areas enabled for your assigned finance permissions. Posting, approval, reconciliation and period-close controls are checked by the server.',
                    [{ href: 'accounting.html', label: 'Open Accounting' }]),
                card('fa-file-invoice-dollar', 'Church billing and records',
                    'Review authorised finance processes and use the church handbook for how the accounting workflows connect.',
                    [{ href: 'accounting.html', label: 'Finance workspace' }, { href: 'system-flow.html', label: 'How It Works' }])
            ];
        }

        if (role === 'pastor') {
            return [
                card('fa-inbox', 'Your Leadership Inbox',
                    'Review requests assigned to your Pastor account. You only see assignments within your active church membership.',
                    [{ href: 'leadership-inbox.html', label: 'Leadership Inbox' }]),
                card('fa-hand-holding-heart', 'Pastoral Care',
                    'For assigned adult, non-clinical Pastoral Care requests, agree a proposed appointment, record operational follow-up notes and review generic appointment reminders.',
                    [{ href: 'pastoral-care.html', label: 'Pastoral Care workspace' }]),
                card('fa-book-bible', 'Ministry and teaching',
                    'Use ministry resources and church communications to support the activities you lead.',
                    [{ href: 'sermons.html', label: 'Sermons & media' }, { href: 'programmes.html', label: 'Programmes' }, { href: 'groups.html', label: 'Groups' }])
            ];
        }

        if (role === 'deacon') {
            return [
                card('fa-inbox', 'Your Leadership Inbox',
                    'Review only the church requests assigned to your Deacon account. Deacon status does not grant access to confidential counselling or Pastoral Care notes.',
                    [{ href: 'leadership-inbox.html', label: 'Leadership Inbox' }]),
                ...common
            ];
        }

        if (role === 'member') {
            return [
                card('fa-house', 'Your church launchpad',
                    'Catch up with church updates, conversations and the people connected to your church.',
                    [{ href: 'feed.html', label: 'Open my Feed' }, { href: 'chat.html', label: 'Messages' }]),
                ...common,
                card('fa-hand-holding-heart', 'Giving and personal records',
                    'Give to a church, review your own giving history and maintain your account profile.',
                    [{ href: 'giving.html', label: 'Giving' }, { href: 'giving-history.html', label: 'My Giving History' }, { href: 'profile.html', label: 'My profile' }]),
                card('fa-hands-praying', 'Prayer and Pastoral Care',
                    'Use the Prayer Wall for prayer sharing. Your church may separately enable the private Pastoral Care request service.',
                    [{ href: 'prayer-wall.html', label: 'Prayer Wall' }, { href: 'pastoral-care.html', label: 'Pastoral Care' }])
            ];
        }
        return [
            card('fa-book-open', 'Getting started',
                'Review the church handbook or contact your church administrator to confirm the correct account role.',
                [{ href: 'system-flow.html', label: 'Full handbook' }, { href: 'profile.html', label: 'My profile' }])
        ];
    }

    function roleTitle(role) {
        if (state.isPlatformAdmin) return 'Platform administrator';
        return ({
            church_admin: 'Church administrator',
            admin: 'Church administrator',
            finance: 'Finance team',
            pastor: 'Pastor',
            deacon: 'Deacon',
            member: 'Church member'
        })[role] || 'BelieversMeet account';
    }


    function initializeGuideEnhancements(role) {
        const search = $('guide-search');
        const searchStatus = $('guide-search-status');
        const searchEmpty = $('guide-search-empty');
        const taskCards = $('guide-workspace-cards');
        const faqList = $('guide-faq-list');

        if (search) {
            const updateSearch = () => {
                const query = search.value.trim().toLowerCase();
                const items = [
                    ...Array.from(taskCards?.querySelectorAll(':scope > article') || []),
                    ...Array.from(faqList?.querySelectorAll('[data-guide-help]') || [])
                ];
                let visible = 0;
                items.forEach(item => {
                    const matches = !query || item.textContent.toLowerCase().includes(query);
                    item.hidden = !matches;
                    if (matches) visible += 1;
                });
                if (searchStatus) {
                    searchStatus.textContent = query
                        ? visible + ' matching task or help topic' + (visible === 1 ? '' : 's') + '.'
                        : 'Showing all available tasks and help topics.';
                }
                if (searchEmpty) searchEmpty.classList.toggle('hidden', visible > 0);
            };
            search.addEventListener('input', updateSearch);
        }

        const checklistHost = $('guide-checklist');
        if (!checklistHost || !state.user?.id) return;
        const destinationLabel = state.destination && state.destination.includes('accounting')
            ? 'Open your Accounting workspace'
            : state.destination && state.destination.includes('super-admin')
                ? 'Open the platform control centre'
                : state.destination && state.destination.includes('subscriptions')
                    ? 'Review your church billing'
                    : role === 'pastor' || role === 'deacon'
                        ? 'Open your Leadership Inbox'
                        : 'Open your main workspace';
        const tasks = [
            { id: 'profile', label: 'Review your profile information', href: 'profile.html' },
            { id: 'notifications', label: 'Review your notification preferences', href: 'settings.html' },
            { id: 'workspace', label: destinationLabel, href: state.destination || 'workspace-guide.html' },
            { id: 'handbook', label: 'Read the user handbook', href: 'system-flow.html' }
        ];
        const storageKey = 'believersmeet:guide-checklist:v1:' + state.user.id;
        let completed = [];
        try {
            const stored = JSON.parse(window.localStorage.getItem(storageKey) || '[]');
            if (Array.isArray(stored)) completed = stored.filter(id => tasks.some(task => task.id === id));
        } catch (error) {
            showStatus('Checklist progress could not be loaded in this browser. You can still use every guide link.', 'warning');
        }

        checklistHost.innerHTML = tasks.map(task => {
            const checked = completed.includes(task.id);
            return '<label class="flex items-start gap-3 rounded-xl border border-slate-200 px-3 py-3 text-sm transition hover:border-blue-200">' +
                '<input type="checkbox" data-guide-check="' + task.id + '"' + (checked ? ' checked' : '') +
                    ' class="mt-0.5 h-4 w-4 rounded border-slate-300 text-blue-700 focus:ring-blue-500">' +
                '<span class="min-w-0 flex-1"><span class="block font-semibold text-slate-800">' + escapeHtml(task.label) + '</span>' +
                '<a href="' + escapeHtml(task.href) + '" class="mt-1 inline-flex text-xs font-semibold text-blue-700 hover:underline">Open <i class="fas fa-arrow-right ml-1 mt-0.5"></i></a></span></label>';
        }).join('');

        const progress = $('guide-progress');
        const progressLabel = $('guide-progress-label');
        const progressBar = $('guide-progress-bar');
        const updateProgress = () => {
            const selected = Array.from(checklistHost.querySelectorAll('[data-guide-check]:checked'))
                .map(input => input.getAttribute('data-guide-check'));
            const percent = Math.round((selected.length / tasks.length) * 100);
            if (progressLabel) progressLabel.textContent = selected.length + ' of ' + tasks.length + ' completed';
            if (progress) progress.setAttribute('aria-valuenow', String(selected.length));
            if (progressBar) progressBar.style.width = percent + '%';
            try {
                window.localStorage.setItem(storageKey, JSON.stringify(selected));
            } catch (error) {
                showStatus('This browser could not save checklist progress. You can still use the checklist.', 'warning');
            }
        };
        checklistHost.addEventListener('change', event => {
            if (event.target?.matches('[data-guide-check]')) updateProgress();
        });
        updateProgress();
    }

    async function initialize() {
        try {
            state.client = await waitForClient();
            const { data: authData, error: authError } = await state.client.auth.getUser();
            if (authError) throw authError;
            if (!authData?.user) {
                window.location.replace('login.html');
                return;
            }
            state.user = authData.user;

            const [{ data: profile, error: profileError }, { data: platformAdmin, error: platformAdminError }] = await Promise.all([
                state.client.from('profiles')
                    .select('id, church_id, role, status, is_blocked, display_name, full_name')
                    .eq('id', state.user.id)
                    .maybeSingle(),
                state.client.rpc('is_super_admin')
            ]);
            if (profileError) throw profileError;
            if (!profile) throw new Error('Your account profile could not be found. Contact support.');
            if (profile.status !== 'active' || profile.is_blocked === true) {
                throw new Error('Your account is not currently active. Please contact your church administrator.');
            }
            if (platformAdminError) throw platformAdminError;

            state.profile = profile;
            state.isPlatformAdmin = platformAdmin === true;
            const role = String(profile.role || '').trim().toLowerCase();
            const name = profile.display_name || profile.full_name || state.user.email?.split('@')[0] || 'there';
            $('guide-user-name').textContent = name;
            $('guide-role-label').textContent = roleTitle(role);
            $('guide-role-summary').textContent = 'Showing the starting points and guidance for your ' + roleTitle(role).toLowerCase() + ' account. Links never grant permissions.';
            $('guide-intro').textContent = 'Welcome to BelieversMeet. Start with the tasks for your role, then open the complete handbook whenever you need a step-by-step explanation.';

            let destination = 'feed.html';
            let billingRequired = false;
            if (state.isPlatformAdmin) {
                destination = 'super-admin.html';
            } else if (role === 'church_admin' || role === 'admin') {
                if (!profile.church_id) destination = 'register-church.html';
                else {
                    const { data: entitlementRows, error } = await state.client.rpc('get_my_subscription_entitlement');
                    if (error) {
                        destination = 'subscriptions.html?access=check';
                        billingRequired = true;
                        showStatus('We could not verify the church subscription yet. Continue to Billing to review access.', 'warning');
                    } else {
                        const entitlement = Array.isArray(entitlementRows) ? entitlementRows[0] : entitlementRows;
                        billingRequired = entitlement?.has_subscription_entitlement !== true ||
                            String(entitlement?.subscription_status || '').toLowerCase() === 'past_due';
                        destination = billingRequired ? 'subscriptions.html?access=expired' : 'admin.html';
                        if (billingRequired) showStatus('Your church subscription needs attention. You can use this guide, but open Billing to restore the church workspace.', 'warning');
                    }
                }
            } else if (role === 'finance') {
                destination = profile.church_id ? 'accounting.html' : 'workspace-guide.html';
                if (!profile.church_id) showStatus('Your Finance account is not linked to a church. Contact your Church Admin.', 'warning');
            } else if (role === 'pastor' || role === 'deacon') {
                if (!profile.church_id) showStatus('Your leadership account is not linked to a church. Contact your Church Admin.', 'warning');
                destination = 'leadership-inbox.html';
            } else if (role === 'member') {
                destination = profile.church_id ? 'feed.html' : 'join-church.html';
            } else {
                showStatus('Your account role is not recognised by this guide. Contact support to confirm access.', 'warning');
            }

            state.destination = destination;
            const continueLink = $('guide-continue');
            continueLink.href = destination;
            continueLink.innerHTML = billingRequired
                ? 'Review church billing <i class="fas fa-arrow-right"></i>'
                : 'Continue to my workspace <i class="fas fa-arrow-right"></i>';

            $('guide-workspace-cards').innerHTML = roleCards(role).join('');
            initializeGuideEnhancements(role);
        } catch (error) {
            showStatus(error?.message || 'Your guide could not be loaded. Refresh and try again.', 'error');
            $('guide-workspace-cards').innerHTML =
                '<article class="bm-guide-card p-5"><p class="text-sm text-slate-600">Workspace links are hidden until your account can be verified.</p><a class="bm-guide-link mt-3" href="login.html">Return to sign in <i class="fas fa-arrow-right"></i></a></article>';
            $('guide-continue').classList.add('hidden');
        }
    }

    document.addEventListener('DOMContentLoaded', initialize);
})();
