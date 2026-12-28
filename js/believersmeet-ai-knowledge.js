/* Curated, public/help-safe BelieversMeet product guidance.
 * This file is intentionally static: it contains no member records, private
 * content, network requests, provider keys or account-specific data.
 */
(function () {
    'use strict';

    window.BELIEVERSMEET_HELP_CONTENT = Object.freeze([
        {
            id: 'find-a-church',
            title: 'Find a church and plan a visit',
            questions: ['How do I find a church?', 'Where is the Public Church directory?', 'How can I see service times or a church location?'],
            keywords: ['find church', 'public church', 'directory', 'service schedule', 'location', 'map', 'visit', 'programmes', 'activities'],
            answer: 'Open the Public Church directory to browse approved public church profiles. A profile can show the church’s published service schedule, location and map, programmes, activities and available connection routes. Only information the church has chosen to publish is shown there.\n\nYou can also start from the Home page and choose Find a Church.',
            links: [
                { label: 'Find a Church', href: 'public-church.html' },
                { label: 'How It Works', href: 'system-flow.html' }
            ],
            availability: 'available',
            sources: ['public-church.html', 'system-flow.html', 'index.html']
        },
        {
            id: 'join-a-church',
            title: 'Join an existing church',
            questions: ['How do I join my church?', 'Where do I enter my church join code?', 'Why do I need an email verification code?'],
            keywords: ['join church', 'church code', 'join code', 'membership', 'member signup', 'otp', 'email verification', 'six digit code', 'church membership'],
            answer: 'Ask your church administrator or leadership for the official church join code. Open Join Your Church, create an account or sign in, and enter that code. The page then asks you to verify that you can access the email address on your account by entering the six-digit code sent to your inbox. The join page explains that church membership is linked only after email verification.\n\nThe join code is part of the first step; the email OTP is a separate verification step. You should not be asked to start the join process over after entering the OTP. If the page sends you back to the join-code step after successful verification, treat that as a problem and contact support rather than repeatedly submitting the same details.',
            links: [
                { label: 'Join Your Church', href: 'join-church.html' },
                { label: 'Sign in', href: 'login.html' }
            ],
            availability: 'available',
            sources: ['join-church.html']
        },
        {
            id: 'register-a-church',
            title: 'Register a new church',
            questions: ['How can my church register on BelieversMeet?', 'Where do I check my church application?', 'Why is my church registration pending?'],
            keywords: ['register church', 'new church', 'church application', 'church registration', 'email otp', 'verification', 'pending review', 'super admin approval', 'status'],
            answer: 'Use Register Your Church to begin a church application. The registration flow requires email verification before submission. After a successful submission, the page displays a Pending Super Admin Review and Approval message. Use Church Registration Status to follow the application and its next steps. A pending application is not the same as an approved church.',
            links: [
                { label: 'Register Your Church', href: 'register-church.html' },
                { label: 'Church Registration Status', href: 'church-status.html' }
            ],
            availability: 'available',
            sources: ['register-church.html', 'church-status.html']
        },
        {
            id: 'give-online-or-manually',
            title: 'Give to a church',
            questions: ['How do I tithe or make an offering?', 'Can I give without an account?', 'How do I choose which church receives my donation?'],
            keywords: ['giving', 'donation', 'donate', 'tithe', 'offering', 'pesapal', 'bank transfer', 'mobile money', 'mtn', 'airtel', 'guest giving', 'receiving church'],
            answer: 'Open Giving and confirm the Receiving Church before continuing. Guest giving is supported, so an account is not required for the guest checkout flow. Where the church has completed its Pesapal setup, you can use secure online checkout. The page may also show the church’s published bank-transfer, MTN Mobile Money or Airtel Money instructions. Follow the instructions shown for the selected church and keep your payment reference.',
            links: [
                { label: 'Open Giving', href: 'giving.html' },
                { label: 'Find a Church', href: 'public-church.html' }
            ],
            availability: 'available',
            sources: ['giving.html', 'system-flow.html', 'public-church.html']
        },
        {
            id: 'pending-giving-payment',
            title: 'A donation payment is still pending',
            questions: ['What does Payment is still pending mean?', 'Should I pay again if Pesapal has not confirmed my donation?', 'How can I check my donation status?'],
            keywords: ['pending payment', 'payment pending', 'pesapal pending', 'not confirmed', 'check payment status', 'pay again', 'duplicate payment', 'transaction'],
            answer: 'Pending means the payment has not yet been confirmed. Do not submit another payment for the same donation while it is processing. Use the payment-status check shown on the Giving page. If it remains unresolved, contact the receiving church’s finance team and provide the transaction reference. A pending status must not be treated as a completed donation.',
            links: [
                { label: 'Open Giving and check status', href: 'giving.html' },
                { label: 'Giving History', href: 'giving-history.html' }
            ],
            availability: 'available',
            sources: ['giving.html', 'giving-history.html']
        },
        {
            id: 'giving-history',
            title: 'View your giving history and receipts',
            questions: ['Where can I see my donations?', 'Why is my guest donation not in My Giving History?', 'How do I open a giving receipt?'],
            keywords: ['giving history', 'my giving', 'donation history', 'receipt', 'guest donation', 'latest donations'],
            answer: 'Open Giving History while signed in to the same BelieversMeet account used for the donation. The page lists up to the latest 100 donations associated with that signed-in account and provides receipt details where available. Guest donations are not included because they are not linked to a signed-in account. A Pending payment is not confirmed; use Check payment status and do not pay again for the same donation.',
            links: [
                { label: 'Open Giving History', href: 'giving-history.html' },
                { label: 'Open Giving', href: 'giving.html' }
            ],
            availability: 'available',
            sources: ['giving-history.html', 'giving.html']
        },
        {
            id: 'events-and-tickets',
            title: 'Find events, tickets and coupons',
            questions: [
                'Where do I find church events?',
                'How do I buy an event ticket?',
                'Where is my event coupon or ticket?',
                'How do I save an event as a draft?',
                'Where do I find my event drafts?',
                'Can attendees see an unpublished event draft?',
                'How do I set event start and end times?',
                'When do free coupons expire?',
                'Can I use a coupon after the event date?',
                'How do I print an event QR ticket?'
            ],
            keywords: [
                'events','event ticket','tickets','coupon','admission pass','free event','paid event',
                'event registration','event currency','ticket currency','multi currency','pesapal merchant',
                'manual ticket payment','event draft','save draft','my drafts','unpublished event',
                'coupon expiry','coupon expiration','event expiry','expired coupon','coupon validity',
                'single use coupon','coupon already used','reuse coupon','redeem coupon','qr admission pass',
                'event check in','event start','event end','start time','end time','event schedule',
                'event date','kampala time','east africa time','eat','midnight'
            ],
            answer: 'Open Events to browse published church events and follow the registration or ticket options displayed for the event. Each event displays its date, start time and end time in Kampala time (EAT). Your event page includes the My Tickets & Coupons area. A free-event coupon remains valid throughout the event calendar date and expires at 00:00 (midnight) Africa/Kampala on the next calendar day. The expiry is based on the event date, not the event start or end hour. Once a coupon is redeemed at check-in, it cannot be used again. Expired or redeemed coupons cannot be used for admission and do not show a usable QR code or print action. Each event may use its own ticket currency; event currency is independent of the church subscription currency. The chosen currency must be enabled in the church Accounting settings. Online Pesapal checkout is available only when that receiving church’s own merchant has been verified for the currency. If it has not, the organiser may offer the recorded manual/offline payment workflow. Paid admission must use verified checkout or the approved manual-payment process; a manually entered amount or pending/unverified message is not proof of payment. Do not pay again while an attempt is pending or under review. For a free event, an authorised church administrator can issue a coupon to an active approved account. Church administrators can choose Save Draft while preparing an event, then open My Drafts to continue editing, delete it or publish it when all required details are ready. Drafts are private and are not visible to attendees; they cannot accept registrations or payments before publication.',
            links: [
                { label: 'Open Events', href: 'events.html' }
            ],
            availability: 'available',
            sources: ['events.html']
        },
        {
            id: 'merchant-verification-communications',
            title: 'Respond to a Pesapal merchant verification request',
            questions: ['How do I respond to a merchant verification request?', 'Where do I send Pesapal confirmation for my church?', 'How do I attach merchant evidence?', 'Does accepting evidence enable ticket checkout?'],
            keywords: ['merchant verification', 'pesapal verification', 'pesapal confirmation', 'merchant evidence', 'merchant communication', 'church admin reply', 'verification conversation', 'event currency approval'],
            answer: 'An active Church Admin can open Church Dashboard and use the Pesapal Merchant Verification section to read a private request from BelieversMeet Super Admin, reply and attach the permitted PDF or image evidence (up to five files, 10 MB each). Follow the request and provide written Pesapal confirmation for the church’s own merchant, including supported currency, payment methods and settlement arrangements. Never send Pesapal consumer keys, secrets, passwords, one-time codes or other login credentials. The Super Admin reviews the evidence and records a status and review note in the same conversation. Evidence accepted means the review is recorded; it does not activate online event-ticket checkout. Super Admin must still complete the separate audited merchant-currency capability action.',
            links: [
                { label: 'Open Church Dashboard', href: 'church-dashboard.html' },
                { label: 'Open How It Works', href: 'system-flow.html' }
            ],
            availability: 'preview',
            sources: ['church-dashboard.html', 'super-admin.html', 'system-flow.html', 'terms-of-use.html']
        },
        {
            id: 'event-admission-checkin',
            title: 'Check in an attendee to an event',
            questions: ['How does event admission check-in work?', 'Can I use a member attendance QR for event entry?', 'How do I verify a ticket or free coupon?'],
            keywords: ['event check in', 'event check-in', 'admission', 'attendee', 'ticket reference', 'bm-tkt', 'coupon number', 'qr'],
            answer: 'Event admission check-in is a separate workflow from service or small-group attendance. The Events page describes verification using the BM-TKT reference from a verified paid pass or the coupon number from an issued free pass. The server validates admission before recording check-in. Do not substitute a service attendance QR code for an event ticket.',
            links: [
                { label: 'Open Events', href: 'events.html' }
            ],
            availability: 'available',
            sources: ['events.html', 'system-flow.html']
        },
        {
            id: 'attendance-checkin',
            title: 'Check in to a church service or small group',
            questions: ['How do I check in for Sunday service?', 'Where do I enter my session ID and code?', 'How do leaders manage attendance?'],
            keywords: ['attendance', 'service check in', 'service check-in', 'group attendance', 'session id', 'short code', 'qr code', 'attendance schedule', 'roster'],
            answer: 'Open Attendance & Check-In. A signed-in member can open the check-in link from the church session QR code or enter the session ID and short check-in code. You must belong to the church or approved group for that session. Church Admins and Pastors manage church service schedules; assigned group leaders manage their own small-group attendance.',
            links: [
                { label: 'Attendance & Check-In', href: 'attendance.html' }
            ],
            availability: 'available',
            sources: ['attendance.html', 'system-flow.html']
        },
        {
            id: 'groups',
            title: 'Find and participate in groups',
            questions: ['Where are my small groups?', 'How do I open the groups page?', 'Where can I see group membership requests?'],
            keywords: ['groups', 'small groups', 'fellowship', 'group membership', 'membership requests', 'group leader'],
            answer: 'Open Groups to view the small groups and fellowships available in your church. The page includes group-management areas and, for authorized leaders, pending membership requests and group details. Access to management actions depends on your current church role and permissions.',
            links: [
                { label: 'Open Groups', href: 'groups.html' }
            ],
            availability: 'available',
            sources: ['groups.html']
        },
        {
            id: 'messages-and-chat',
            title: 'Use Inbox and Chat',
            questions: ['Where do I send a message?', 'How do I open my inbox?', 'Where can I find a church contact?'],
            keywords: ['chat', 'inbox', 'messages', 'message', 'direct message', 'church contact', 'attachments', 'voice message'],
            answer: 'Open Inbox to see the contacts and conversations available to your account. Select an available contact to start or continue a conversation. BelieversMeet applies connection and role checks to messaging; a person or church role shown in a profile is not by itself permission to access a private conversation.',
            links: [
                { label: 'Open Inbox', href: 'chat.html' },
                { label: 'My Profile', href: 'profile.html' }
            ],
            availability: 'available',
            sources: ['chat.html', 'profile.html']
        },
        {
            id: 'sermons-and-media',
            title: 'Watch sermons and worship media',
            questions: ['Where can I watch sermons?', 'How do I find the church live broadcast?', 'Where are sermon notes?'],
            keywords: ['sermons', 'media', 'live stream', 'broadcast', 'youtube', 'worship', 'sermon notes', 'audio'],
            answer: 'Open Sermons & Worship Media to browse available sermons and worship media. The page includes the live church broadcast area, media search/player sections and My Sermon Notes. Whether a church broadcast is live depends on that church’s current stream.',
            links: [
                { label: 'Sermons & Worship Media', href: 'sermons.html' }
            ],
            availability: 'available',
            sources: ['sermons.html']
        },
        {
            id: 'volunteering',
            title: 'Find volunteer and serving opportunities',
            questions: ['Where can I volunteer?', 'How do I see open serving slots?', 'Where is the Volunteer Board?'],
            keywords: ['volunteer', 'serving', 'ministry slot', 'serve', 'roster', 'open slots'],
            answer: 'Open Volunteer to view the church’s volunteer and serving board and any currently available slots. The opportunities shown depend on what the church has published and your eligibility for the relevant assignment.',
            links: [
                { label: 'Open Volunteer Board', href: 'volunteer.html' }
            ],
            availability: 'available',
            sources: ['volunteer.html']
        },
        {
            id: 'accounting-and-budgeting',
            title: 'Open Accounting and Budgets',
            questions: ['Where do I manage church finances?', 'How do I open budgets and forecasts?', 'Why can I not see Accounting?'],
            keywords: ['accounting', 'budget', 'budgets', 'finance', 'financial roles', 'financial approver', 'accountant', 'treasurer', 'reconciliation', 'journal'],
            answer: 'Open Accounting from the workspace navigation when it is available to your account. Budgets & Forecasts is a workspace inside the Accounting dashboard. Accounting screens and actions are controlled by active church-scoped financial permissions; a profile label or a hidden menu link does not grant access. Ask your Church Admin to review your assigned financial role if you believe access is missing.',
            links: [
                { label: 'Open Accounting', href: 'accounting.html' },
                { label: 'Open Admin Panel', href: 'admin.html' }
            ],
            availability: 'available',
            sources: ['accounting.html', 'js/workspace-nav.js', 'js/accounting.js']
        },
        {
            id: 'subscriptions-available',
            title: 'Church subscriptions and self-service payments',
            questions: [
                'Where can a Church Admin subscribe?',
                'How do I renew or pay my church subscription?',
                'Can I choose two, three or six months?',
                'Does the 12-month subscription receive a discount?',
                'Can a church in Kenya or Tanzania subscribe in local currency now?',
                'Why is my country or subscription currency unavailable?',
                'How do I check a pending subscription payment?'
            ],
            keywords: [
                'subscription', 'subscribe', 'renew subscription', 'church billing',
                'pesapal subscription', 'invoice', 'trial', 'two months',
                'quarterly', 'six months', 'annual', 'billing term',
                'currency', 'kenya', 'tanzania', 'uganda', 'kes', 'tzs', 'usd',
                'country not supported', 'subscription currency unavailable'
            ],
            answer: 'Church Admins can use Subscriptions & Billing in the church workspace. Approved churches receive a 60-day free trial. BelieversMeet issues invoices automatically when the scheduled billing date arrives. A Church Admin can save 1, 2, 3, 6 or 12 months for the next invoice; only the 12-month annual term receives the 20% discount. Saving a billing preference does not create an invoice or start a charge. Pay an issued invoice from Invoice History. Pesapal handles the secure payment form, and BelieversMeet checks the result directly with Pesapal before marking the invoice paid or extending access. If a payment is pending or under review, check its status and do not pay again. At present, only UGX is enabled for new church approvals. KES, TZS and USD have draft catalogue prices but are disabled until the BelieversMeet platform Pesapal merchant has confirmed the relevant live market, payment methods and settlement arrangements. Other countries are not automatically assigned USD; contact BelieversMeet support to ask about a market that is not yet configured.',
            links: [
                { label: 'Open Subscriptions & Billing', href: 'subscriptions.html' }
            ],
            availability: 'available',
            sources: ['subscriptions.html', 'js/subscriptions.js', 'terms-of-use.html']
        },
        {
            id: 'benevolence-not-yet-available',
            title: 'Benevolence and Community Welfare',
            questions: ['How do I request welfare assistance?', 'Where do I manage benevolence support?', 'Can a church approve a welfare payment?'],
            keywords: ['benevolence', 'welfare', 'assistance request', 'community support', 'relief', 'beneficiary', 'disbursement'],
            answer: 'Benevolence & Community Welfare is a planned workstream and is not available as an active request or disbursement page in this Preview baseline. Please do not send confidential welfare details through ordinary chat, public prayer requests or general member profile fields. The church workflow will be announced after its privacy, approval and Accounting controls have passed review.',
            links: [],
            availability: 'planned',
            sources: ['Benevolence release status review', 'Welfare privacy and workflow review']
        },
        {
            id: 'pastoral-care-not-yet-available',
            title: 'Pastoral Care requests',
            questions: ['Where do I submit a private pastoral-care request?', 'Can I access Pastoral Care in this Preview?', 'Where is the Pastor request queue?'],
            keywords: ['pastoral care', 'pastor request', 'pastoral support', 'private care request'],
            answer: 'The Pastoral Care pages and database workflow are still a separate Draft candidate and are not installed in the current shared Staging database. Do not treat Pastoral Care intake as live in this Preview baseline. Use the church’s existing approved support channel until the feature is separately released.',
            links: [],
            availability: 'planned',
            sources: ['Pastoral Care release status review']
        },
        {
            id: 'theme-and-seasonal-ambiance',
            title: 'Change Light or Dark mode and seasonal appearance',
            questions: ['How do I switch to dark mode?', 'Where is the light mode button?', 'Why is there a Christmas banner?', 'Can I change the app appearance?'],
            keywords: ['dark mode','light mode','theme','appearance','seasonal banner','christmas theme','easter','workspace theme'],
            answer: 'Use the sun/moon button in the shared workspace header to switch between Light and Dark mode. Your choice is remembered on this browser. When you have not chosen a mode, BelieversMeet follows your device appearance setting. Seasonal banners appear during selected calendar seasons; they are decorative only and do not change your church settings, permissions, event dates or records.',
            links: [{ label: 'Open Home / Launchpad', href: 'feed.html' }],
            availability: 'preview',
            sources: ['js/theme.js', 'js/seasonal-ambiance.js', 'system-flow.html']
        },
        {
            id: 'chat-voice-preview-message-edit',
            title: 'Preview voice messages and edit sent text',
            questions: ['Can I listen before sending a voice message?', 'How do I edit a sent chat message?', 'Can I edit a voice message?', 'Can I edit a message after ten minutes?'],
            keywords: ['voice preview','listen before send','edit message','edit sent message','ten minutes','10 minutes','group chat edit','direct chat edit'],
            answer: 'In Direct Chat or Group Chat, record and stop your voice message. Use the audio player to listen to it, then choose Send voice message or Discard. A voice note is not uploaded until you press Send. You can edit your own plain-text general message after delivery; there is no ten-minute edit cutoff. Voice messages, file attachments and protected Finance inquiries cannot be edited.',
            links: [
                { label: 'Open Direct Chat', href: 'chat.html' },
                { label: 'Open Groups', href: 'groups.html' }
            ],
            availability: 'preview',
            sources: ['chat.html', 'group-chat.html', 'js/voice-message-recorder.js']
        },
        {
            id: 'group-leader-chat-access',
            title: 'Enter Group Chat as an appointed Group Leader',
            questions: ['How does a Group Leader enter the group chat?', 'Why can I not manage group members?', 'Does a Group Leader become Group Admin?'],
            keywords: ['group leader','group chat','appointed leader','enter group chat','group admin'],
            answer: 'An appointed Group Leader can open Groups and use Enter Group Chat for the group they lead, even when they are not an approved group member. This grants chat participation only; it does not automatically grant permission to edit group details or approve/reject membership requests. Group management remains with the Group Admin and authorised Church Admin.',
            links: [{ label: 'Open Groups', href: 'groups.html' }],
            availability: 'preview',
            sources: ['groups.html', 'group-chat.html']
        },
        {
            id: 'volunteer-past-slots',
            title: 'Past volunteer slots are archived',
            questions: ['Why is volunteer signup closed?', 'Can I sign up for a past slot?', 'Where are archived volunteer slots?'],
            keywords: ['volunteer','archived slot','past slot','signup closed','volunteer roster'],
            answer: 'Volunteer signups are available only for active slots on the current or a future calendar date. When the scheduled date has passed, the slot is marked Archived and new signups are blocked both in the page and by the database. Contact your Church Admin if a new serving opportunity is needed.',
            links: [{ label: 'Open Volunteers', href: 'volunteer.html' }],
            availability: 'preview',
            sources: ['volunteer.html', 'supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql']
        },
        {
            id: 'visitor-assignment-worker-verification',
            title: 'Pastors, Deacons and Ushers assigned to visitor follow-up',
            questions: ['Does a Pastor need Super Admin verification to follow up visitors?', 'How can an Usher be assigned to visitor follow-up?', 'Does assignment change global account verification?'],
            keywords: ['visitor followup','visitor follow-up','pastor assignment','deacon assignment','usher assignment','local verification'],
            answer: 'An active, unblocked Pastor, Deacon or Usher from the same approved church can be selected by the Church Admin for a specific visitor follow-up assignment without waiting for global profile verification. The assignment records verification for that visitor task only; it does not change the worker’s global profiles.is_verified status. The worker can see only their current assigned visitors. Other unverified roles still require normal account verification.',
            links: [{ label: 'Open Visitors & Follow-Up', href: 'visitors.html' }],
            availability: 'preview',
            sources: ['visitors.html', 'js/visitors.js', 'supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql']
        },
        {
            id: 'prayer-wall-and-feed',
            title: 'Submit prayer requests in the Prayer Wall',
            questions: ['Where do I submit a prayer request?', 'Why is Prayer Request missing from the Feed?', 'Where can I follow prayer requests?'],
            keywords: ['prayer request','prayer wall','feed post','submit prayer','prayer followup'],
            answer: 'Prayer requests are submitted and followed in the dedicated Prayer Wall. The Community Feed is for its available post categories such as Encouragement and Testimony; it no longer offers a second Prayer Request submission path.',
            links: [{ label: 'Open Prayer Wall', href: 'prayer-wall.html' }],
            availability: 'preview',
            sources: ['feed.html', 'prayer-wall.html']
        },
        {
            id: 'programmes-date-to-be-announced',
            title: 'Programme dates shown as to be announced',
            questions: ['Why does a programme not have a date?', 'What does Date to be announced mean?', 'Why was TBD removed from the image?'],
            keywords: ['programme','program','date to be announced','TBD','programme date'],
            answer: 'A programme card shows a date badge only when a valid date has been published. When the church has not set a date, the card displays Date to be announced in its details rather than showing a misleading TBD overlay.',
            links: [{ label: 'Open Programmes', href: 'programmes.html' }],
            availability: 'preview',
            sources: ['programmes.html']
        },
        {
            id: 'church-dashboard-access',
            title: 'Who can open the Church Leadership Dashboard?',
            questions: ['Why can I not see Church Dashboard?', 'Can Finance open the Church Dashboard?', 'Can a Pastor or Deacon open the Church Dashboard?', 'Where does a Super Admin manage the platform?'],
            keywords: ['church dashboard', 'dashboard access', 'church admin only', 'finance dashboard', 'pastor dashboard', 'deacon dashboard', 'admin permission'],
            answer: 'The Church Leadership Dashboard is reserved for an active, unblocked Church Admin account linked to that church (the legacy admin role is treated as a Church Admin alias). Finance and accounting users should use the Accounting workspace according to their assigned financial permissions. Pastors, Deacons, Ushers, group leaders and ordinary members do not receive Church Dashboard access because of their ministry role. BelieversMeet Super Admin uses the separate platform administration workspace. Ask your Church Admin if your role or access assignment needs correction.',
            links: [
                { label: 'Open Accounting', href: 'accounting.html' },
                { label: 'Open How It Works', href: 'system-flow.html' }
            ],
            availability: 'preview',
            sources: ['church-dashboard.html', 'js/workspace-nav.js', 'system-flow.html', 'terms-of-use.html']
        },
        {
            id: 'fellowship-connect',
            title: 'Discover and connect with church members',
            questions: ['Where do I find Fellowship Connect?', 'How do I find members from my church?', 'How do I connect with believers from another church?', 'Where do incoming connection requests appear?'],
            keywords: ['fellowship connect', 'member directory', 'church members', 'connection request', 'other churches', 'member search', 'verified member'],
            answer: 'Open Fellowship Connect from the Church Community navigation. Use My church to browse members from your own approved church, or Other churches to find members from other approved churches. Search by member or church name and filter by verification status. The directory shows only the approved public member fields and the current connection state. Send a connection request to start a cross-church connection. Incoming requests are reviewed in My Profile under Pending Requests. The same-church directory does not require a separate friend request.',
            links: [
                { label: 'Open Fellowship Connect', href: 'fellowship-connect.html' },
                { label: 'Review incoming requests', href: 'profile.html#pending-requests-section' }
            ],
            availability: 'preview',
            sources: ['fellowship-connect.html', 'profile.html', 'js/fellowship-connect.js']
        },
        {
            id: 'profile-settings-responsibilities',
            title: 'Manage your profile and account settings',
            questions: ['Where do I change my profile photo?', 'Where can I update my name and biography?', 'Where are notification preferences?', 'Why is Edit Profile no longer in the menu?'],
            keywords: ['my profile', 'profile photo', 'avatar', 'edit profile', 'settings', 'notification preferences', 'account settings', 'church logo'],
            answer: 'My Profile is the single place for personal profile details such as your name, biography, home cell, favourite Scripture and personal photo. It also contains incoming Fellowship Connect requests and your group-chat identity settings. Settings is for notification preferences and, for Church Admins, the official church logo. The old Edit Profile address redirects to My Profile so there is only one personal profile editor.',
            links: [
                { label: 'Open My Profile', href: 'profile.html' },
                { label: 'Open Settings', href: 'settings.html' }
            ],
            availability: 'preview',
            sources: ['profile.html', 'settings.html', 'edit-profile.html']
        },
        {
            id: 'ai-guide-status',
            title: 'What is BelieversMeet AI?',
            questions: ['Can BelieversMeet AI answer questions about using the app?', 'Does this assistant see my private church records?', 'Is generative AI enabled?'],
            keywords: ['believersmeet ai', 'ai assistant', 'help assistant', 'privacy', 'generative ai', 'ask questions'],
            answer: 'BelieversMeet AI is the conversational product-navigation assistant. It uses reviewed BelieversMeet product guidance and a configured server-side AI provider. It can search approved events, groups, sermons, programmes, active volunteer opportunities and Accounting names/references that your account is already allowed to view. Existing database permissions control every result. Accounting result titles stay inside the app and are not sent to the AI provider. Private messages, visitor contact records, donation details, attendance identities and Pastoral Care records are not connected to AI search in this release. The current page name and limited non-sensitive search-result titles/dates may be sent to the configured provider with your question and short recent turns. The app does not store the AI conversation. Provider-side processing or retention may still apply under the provider API terms. A daily fair-use limit applies. When the provider is unavailable, the reviewed local Help search remains available.',
            links: [
                { label: 'How It Works', href: 'system-flow.html' },
                { label: 'Privacy Notice', href: 'privacy-notice.html' }
            ],
            availability: 'preview',
            sources: ['BelieversMeet AI Help Preview scope']
        }
    ]);
})();
