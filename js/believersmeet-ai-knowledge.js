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
            questions: ['Where do I find church events?', 'How do I buy an event ticket?', 'Where is my event coupon or ticket?'],
            keywords: ['events', 'event ticket', 'tickets', 'coupon', 'admission pass', 'free event', 'paid event', 'event registration', 'event currency', 'ticket currency', 'multi currency', 'pesapal merchant', 'manual ticket payment'],
            answer: 'Open Events to browse published church events and follow the registration or ticket options displayed for the event. Your event page includes the My Tickets & Coupons area. Each event may use its own ticket currency; event currency is independent of the church subscription currency. The chosen currency must be enabled in the church Accounting settings. Online Pesapal checkout is available only when that receiving church’s own merchant has been verified for the currency. If it has not, the organiser may offer the recorded manual/offline payment workflow. Paid admission must use verified checkout or the approved manual-payment process; a manually entered amount or pending/unverified message is not proof of payment. Do not pay again while an attempt is pending or under review. For a free event, an authorised church administrator can issue a coupon to an active approved account.',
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
                'How do I check a pending subscription payment?'
            ],
            keywords: [
                'subscription', 'subscribe', 'renew subscription', 'church billing',
                'pesapal subscription', 'invoice', 'trial', 'two months',
                'quarterly', 'six months', 'annual', 'billing term'
            ],
            answer: 'Church Admins can use Subscriptions & Billing in the church workspace. Approved churches receive a 60-day free trial. BelieversMeet issues invoices automatically when the scheduled billing date arrives. A Church Admin can save 1, 2, 3, 6 or 12 months for the next invoice; only the 12-month annual term receives the 20% discount. Saving a billing preference does not create an invoice or start a charge. Pay an issued invoice from Invoice History. Pesapal handles the secure payment form, and BelieversMeet checks the result directly with Pesapal before marking the invoice paid or extending access. If a payment is pending or under review, check its status and do not pay again.',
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
            id: 'group-leader-chat-access',
            title: 'Open your group chat as an appointed group leader',
            questions: ['Can a group leader enter group chat?', 'Why can I see my group but not the chat?', 'Can I access a group chat from another church?'],
            keywords: ['group leader chat', 'group chat access', 'group creator', 'group administrator', 'group messages', 'group leader'],
            answer: 'An appointed group creator, leader or group administrator can open the chat for the specific group when their profile is active, unblocked and linked to the same approved church. The database checks this appointment before allowing group messages, voice recordings or attachments. It does not give access to other churches or unrelated private conversations. Ordinary participants still need approved group membership.',
            links: [
                { label: 'Open Groups', href: 'groups.html' },
                { label: 'Open Inbox', href: 'chat.html' }
            ],
            availability: 'preview',
            sources: ['groups.html', 'group-chat.html', 'js/workspace-nav.js']
        },
        {
            id: 'visitor-followup-ministry-assignment',
            title: 'Assign visitor follow-up to a Pastor, Deacon or Usher',
            questions: ['Can I assign a visitor to a Pastor who is not verified?', 'Why is an assigned Usher able to view a visitor?', 'Does visitor assignment verify the account?'],
            keywords: ['visitor follow up', 'visitor assignment', 'pastor', 'deacon', 'usher', 'assigned visitor', 'follow-up worker'],
            answer: 'A Church Admin can assign a consented visitor to an active, unblocked Pastor, Deacon or Usher who belongs to the same church. These three ministry roles are eligible for this specific follow-up assignment without changing the profile’s general is_verified status. The assigned worker can access only the visitor records currently assigned to them. An unassigned worker, a person from another church or an ordinary unverified member cannot use the assignment to view a visitor record.',
            links: [
                { label: 'Open Visitor Management', href: 'visitors.html' },
                { label: 'Open How It Works', href: 'system-flow.html' }
            ],
            availability: 'preview',
            sources: ['visitors.html', 'js/visitors.js', 'terms-of-use.html']
        },
        {
            id: 'volunteer-slot-archiving',
            title: 'Why a past volunteer slot is no longer available',
            questions: ['Why can nobody sign up for an old volunteer slot?', 'Are past serving slots archived?', 'What timezone decides when a slot expires?'],
            keywords: ['past volunteer slot', 'archive volunteer', 'expired signup', 'serving opportunity', 'volunteer roster', 'Kampala time'],
            answer: 'Volunteer slots are for future or currently open dates. BelieversMeet archives a dated slot after its date passes in Africa/Kampala local time and blocks new signups at the database level. Churches can retain archived slots for roster history, but members can sign up only for active, non-archived and upcoming opportunities. Ask your Church Admin to publish a new slot when another serving opportunity is available.',
            links: [
                { label: 'Open Volunteer Board', href: 'volunteer.html' }
            ],
            availability: 'preview',
            sources: ['volunteer.html', 'terms-of-use.html']
        },
        {
            id: 'ai-guide-status',
            title: 'What is BelieversMeet AI?',
            questions: ['Can BelieversMeet AI answer questions about using the app?', 'Does this assistant see my private church records?', 'Is generative AI enabled?'],
            keywords: ['believersmeet ai', 'ai assistant', 'help assistant', 'privacy', 'generative ai', 'ask questions'],
            answer: 'This Help Preview answers by searching a reviewed set of BelieversMeet product instructions. It does not connect to your private church records, giving history, messages, Pastoral Care or welfare cases. A generative model provider is not connected in this first slice; answers are selected from the published help content rather than generated from account data.',
            links: [
                { label: 'How It Works', href: 'system-flow.html' },
                { label: 'Privacy Notice', href: 'privacy-notice.html' }
            ],
            availability: 'preview',
            sources: ['BelieversMeet AI Help Preview scope']
        }
    ]);
})();
