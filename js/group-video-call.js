(function () {
    'use strict';

    const params = new URLSearchParams(window.location.search);
    const sessionId = params.get('session');
    const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    const client = window.sbClient || window.supabaseClient;
    const REACTIONS = new Set(['👍', '❤️', '🙌', '👏', '😂', '🔥', '🙏']);
    const MESSAGE_LIMIT = 60;

    const statusEl = document.getElementById('call-status');
    const errorEl = document.getElementById('call-error');
    const groupNameEl = document.getElementById('group-name');
    const callStage = document.getElementById('call-stage');
    const localPlayer = document.getElementById('local-player');
    const localPlaceholder = document.getElementById('local-placeholder');
    const localInitials = document.getElementById('local-initials');
    const localNameEl = document.getElementById('local-participant-name');
    const localMicStateEl = document.getElementById('local-mic-state');
    const localCameraStateEl = document.getElementById('local-camera-state');
    const remoteEmpty = document.getElementById('remote-empty');
    const participantCountEl = document.getElementById('participant-count');
    const participantPanelCountEl = document.getElementById('participant-panel-count');
    const participantsListEl = document.getElementById('participants-list');
    const networkQualityEl = document.getElementById('network-quality');
    const roomStatePill = document.getElementById('room-state-pill');
    const micButton = document.getElementById('mic-toggle');
    const cameraButton = document.getElementById('camera-toggle');
    const shareScreenButton = document.getElementById('share-screen-toggle');
    const leaveButton = document.getElementById('leave-call');
    const endButton = document.getElementById('end-call');
    const reactionButtons = Array.from(document.querySelectorAll('[data-reaction]'));
    const reactionLayer = document.getElementById('reaction-layer');
    const chatMessagesEl = document.getElementById('meeting-chat-messages');
    const chatForm = document.getElementById('meeting-chat-form');
    const chatInput = document.getElementById('meeting-chat-input');
    const chatSendButton = document.getElementById('meeting-chat-send');
    const chatConnectionStateEl = document.getElementById('chat-connection-state');
    const localScreenTile = document.getElementById('local-screen-tile');
    const localScreenPlayer = document.getElementById('local-screen-player');

    let currentUser = null;
    let session = null;
    let credentials = null;
    let rtcClient = null;
    let audioTrack = null;
    let videoTrack = null;
    let screenRtcClient = null;
    let screenTrack = null;
    let screenCredentials = null;
    let screenShareId = null;
    let joined = false;
    let joining = false;
    let muted = false;
    let cameraOff = false;
    let screenSharing = false;
    let screenStarting = false;
    let screenStopping = false;
    let ending = false;
    let terminal = false;
    let renewing = false;
    let renewingScreenToken = false;
    let presenceReady = false;
    let expiryTimer = null;
    let sessionChannel = null;
    let displayName = 'Group member';
    let avatarUrl = null;
    const rosterByUserId = new Map();
    const remoteUsers = new Map();
    const localExtraUids = new Set();
    const knownRemoteScreenUids = new Set();
    const seenMessageIds = new Set();

    function showStatus(message) {
        statusEl.textContent = message || '';
    }

    function showError(message) {
        errorEl.textContent = message || 'The group call could not be started.';
        errorEl.classList.remove('hidden');
    }

    function clearError() {
        errorEl.textContent = '';
        errorEl.classList.add('hidden');
    }

    function initialsFor(value) {
        const parts = String(value || '').trim().split(/\s+/).filter(Boolean);
        if (!parts.length) return 'BM';
        return parts.slice(0, 2).map(part => part[0]).join('').toUpperCase();
    }

    function safeImageUrl(value) {
        if (!value || typeof value !== 'string') return null;
        try {
            const parsed = new URL(value, window.location.href);
            if (!['https:', 'http:'].includes(parsed.protocol)) return null;
            return parsed.href;
        } catch (_) {
            return null;
        }
    }

    function userFallbackName(user) {
        const metadata = user?.user_metadata || {};
        const fromMetadata = metadata.full_name || metadata.display_name || metadata.name || metadata.username;
        if (fromMetadata && String(fromMetadata).trim()) return String(fromMetadata).trim();
        if (user?.email) return String(user.email).split('@')[0];
        return 'Group member';
    }

    function buildLocalIdentity() {
        const rosterEntry = rosterByUserId.get(currentUser?.id);
        const metadata = currentUser?.user_metadata || {};
        displayName = rosterEntry?.full_name || rosterEntry?.display_name || userFallbackName(currentUser);
        avatarUrl = safeImageUrl(rosterEntry?.avatar_url || metadata.avatar_url || metadata.picture || null);
        localNameEl.textContent = displayName;
        localInitials.textContent = initialsFor(displayName);
    }

    function getPresenceEntries() {
        if (!sessionChannel) return [];
        const state = sessionChannel.presenceState() || {};
        return Object.values(state).flatMap(entries => Array.isArray(entries) ? entries : []);
    }

    function getParticipantForUid(uid) {
        const target = String(uid);
        return getPresenceEntries().find(entry =>
            String(entry?.agora_uid ?? '') === target || String(entry?.screen_uid ?? '') === target
        ) || null;
    }

    function isScreenUid(uid) {
        const target = String(uid);
        return knownRemoteScreenUids.has(target) || getPresenceEntries().some(entry =>
            entry?.screen_sharing === true && String(entry?.screen_uid ?? '') === target
        );
    }

    function createAvatar(name, imageUrl, className) {
        const avatar = document.createElement('span');
        avatar.className = className || 'participant-avatar';
        if (imageUrl) {
            const img = document.createElement('img');
            img.src = imageUrl;
            img.alt = '';
            img.loading = 'lazy';
            img.referrerPolicy = 'no-referrer';
            img.addEventListener('error', () => {
                avatar.textContent = initialsFor(name);
            }, { once: true });
            avatar.appendChild(img);
        } else {
            avatar.textContent = initialsFor(name);
        }
        return avatar;
    }

    function updateParticipantCount() {
        const entries = getPresenceEntries();
        const ids = new Set(entries.map(entry => entry?.user_id).filter(Boolean));
        let count = ids.size;
        if (!count) {
            const remotes = Array.isArray(rtcClient?.remoteUsers)
                ? rtcClient.remoteUsers.filter(user =>
                    !localExtraUids.has(String(user.uid)) && !isScreenUid(user.uid)
                )
                : [];
            count = Math.max(1, remotes.length + (joined ? 1 : 0));
        }
        const label = `${count} ${count === 1 ? 'participant' : 'participants'}`;
        participantCountEl.textContent = label;
        participantPanelCountEl.textContent = `${count} here`;
    }

    function renderParticipants() {
        const entries = getPresenceEntries();
        const unique = new Map();
        entries.forEach(entry => {
            if (entry?.user_id && !unique.has(entry.user_id)) unique.set(entry.user_id, entry);
        });
        if (!unique.has(currentUser?.id) && currentUser) {
            unique.set(currentUser.id, {
                user_id: currentUser.id,
                agora_uid: credentials?.uid,
                display_name: displayName,
                avatar_url: avatarUrl,
                microphone_enabled: !muted,
                camera_enabled: !cameraOff,
                screen_sharing: screenSharing,
                is_local: true,
            });
        }

        participantsListEl.replaceChildren();
        const participants = Array.from(unique.values()).sort((a, b) => {
            if (a.user_id === currentUser?.id) return -1;
            if (b.user_id === currentUser?.id) return 1;
            return String(a.display_name || '').localeCompare(String(b.display_name || ''));
        });

        if (!participants.length) {
            const empty = document.createElement('div');
            empty.className = 'chat-empty';
            empty.textContent = 'Waiting for participants to join…';
            participantsListEl.appendChild(empty);
        } else {
            participants.forEach(participant => {
                const row = document.createElement('div');
                row.className = 'participant-row';
                const name = participant.display_name || (participant.user_id === currentUser?.id ? displayName : 'Group member');
                const avatar = createAvatar(name, safeImageUrl(participant.avatar_url));
                const copy = document.createElement('div');
                copy.className = 'participant-copy';
                const strong = document.createElement('strong');
                strong.textContent = participant.user_id === currentUser?.id ? `${name} (You)` : name;
                const small = document.createElement('small');
                const states = [];
                if (participant.screen_sharing) states.push('Sharing screen');
                if (participant.microphone_enabled === false) states.push('Muted');
                if (participant.camera_enabled === false) states.push('Camera off');
                small.textContent = states.length ? states.join(' · ') : 'In the meeting';
                copy.append(strong, small);
                const flags = document.createElement('span');
                flags.className = 'participant-flags';
                const mic = document.createElement('i');
                mic.className = participant.microphone_enabled === false ? 'fa-solid fa-microphone-slash is-off' : 'fa-solid fa-microphone';
                mic.title = participant.microphone_enabled === false ? 'Muted' : 'Microphone on';
                const camera = document.createElement('i');
                camera.className = participant.camera_enabled === false ? 'fa-solid fa-video-slash is-off' : 'fa-solid fa-video';
                camera.title = participant.camera_enabled === false ? 'Camera off' : 'Camera on';
                flags.append(mic, camera);
                row.append(avatar, copy, flags);
                participantsListEl.appendChild(row);
            });
        }

        updateParticipantCount();
        updateRemoteParticipantTiles();
    }

    function updateRemoteParticipantTiles() {
        getPresenceEntries().forEach(entry => {
            if (entry?.screen_uid) knownRemoteScreenUids.add(String(entry.screen_uid));
        });
        remoteUsers.forEach((tile, uid) => {
            const participant = getParticipantForUid(uid);
            const screenUid = isScreenUid(uid);
            const name = participant?.display_name || 'Group member';
            tile.article.classList.toggle('is-screen-share', screenUid);
            tile.name.textContent = screenUid ? `${name} · Screen` : name;
            tile.topBadge.textContent = screenUid ? 'Screen sharing' : 'Participant';
            tile.micState.classList.toggle('is-off', participant?.microphone_enabled === false);
            tile.micState.innerHTML = participant?.microphone_enabled === false
                ? '<i class="fa-solid fa-microphone-slash"></i> Muted'
                : '<i class="fa-solid fa-microphone"></i> Mic on';
        });
    }

    function updateLocalStateLabels() {
        localMicStateEl.classList.toggle('is-off', muted);
        localMicStateEl.innerHTML = muted
            ? '<i class="fa-solid fa-microphone-slash"></i> Muted'
            : '<i class="fa-solid fa-microphone"></i> Mic on';
        localCameraStateEl.classList.toggle('is-off', cameraOff);
        localCameraStateEl.innerHTML = cameraOff
            ? '<i class="fa-solid fa-video-slash"></i> Camera off'
            : '<i class="fa-solid fa-video"></i> Camera on';
    }

    function presencePayload() {
        return {
            user_id: currentUser?.id,
            agora_uid: credentials?.uid,
            screen_uid: screenCredentials?.uid || null,
            display_name: displayName,
            avatar_url: avatarUrl,
            microphone_enabled: !muted,
            camera_enabled: !cameraOff,
            screen_sharing: screenSharing,
            joined_at: new Date().toISOString(),
        };
    }

    async function updatePresence() {
        if (!sessionChannel || !presenceReady || terminal) return;
        try {
            await sessionChannel.track(presencePayload());
        } catch (error) {
            console.warn('Could not update meeting presence:', error);
        }
    }

    function createRemoteTile(uid) {
        const key = String(uid);
        let tile = remoteUsers.get(key);
        if (tile) return tile;

        const article = document.createElement('section');
        article.className = 'video-tile';
        article.dataset.remoteUid = key;
        article.setAttribute('aria-label', 'Group participant video');

        const player = document.createElement('div');
        player.className = 'tile-player';

        const placeholder = document.createElement('div');
        placeholder.className = 'tile-placeholder';
        const initials = document.createElement('span');
        initials.className = 'avatar-initials';
        initials.textContent = '…';
        const placeholderText = document.createElement('span');
        placeholderText.textContent = 'Connecting participant…';
        placeholder.append(initials, placeholderText);

        const overlay = document.createElement('div');
        overlay.className = 'tile-overlay';
        const plate = document.createElement('div');
        plate.className = 'tile-nameplate';
        const name = document.createElement('strong');
        name.textContent = 'Group member';
        const micState = document.createElement('span');
        micState.className = 'tile-state';
        micState.innerHTML = '<i class="fa-solid fa-microphone"></i> Mic on';
        plate.append(name, micState);
        overlay.appendChild(plate);

        const topBadge = document.createElement('span');
        topBadge.className = 'tile-top-badge';
        topBadge.textContent = 'Participant';

        article.append(player, placeholder, overlay, topBadge);
        callStage.insertBefore(article, remoteEmpty);
        remoteEmpty.classList.add('hidden');
        tile = { article, player, placeholder, placeholderText, initials, name, micState, topBadge };
        remoteUsers.set(key, tile);
        updateRemoteParticipantTiles();
        return tile;
    }

    function removeRemoteUser(uid) {
        const key = String(uid);
        const tile = remoteUsers.get(key);
        if (tile) tile.article.remove();
        remoteUsers.delete(key);
        knownRemoteScreenUids.delete(key);
        if (!remoteUsers.size) remoteEmpty.classList.remove('hidden');
        updateParticipantCount();
    }

    async function onUserPublished(remoteUser, mediaType) {
        const key = String(remoteUser.uid);
        if (localExtraUids.has(key)) return;
        try {
            await rtcClient.subscribe(remoteUser, mediaType);
            const tile = createRemoteTile(remoteUser.uid);
            const participant = getParticipantForUid(remoteUser.uid);
            const name = participant?.display_name || 'Group member';
            tile.name.textContent = isScreenUid(remoteUser.uid) ? `${name} · Screen` : name;
            tile.initials.textContent = initialsFor(name);

            if (mediaType === 'video' && remoteUser.videoTrack) {
                tile.player.replaceChildren();
                tile.placeholder.classList.add('hidden');
                remoteUser.videoTrack.play(tile.player);
            }
            if (mediaType === 'audio' && remoteUser.audioTrack) {
                remoteUser.audioTrack.play();
                if (!remoteUser.hasVideo) tile.placeholderText.textContent = 'Audio connected · camera off';
            }
            updateParticipantCount();
        } catch (error) {
            console.error('Could not subscribe to a group participant:', error);
            showStatus('A participant media stream could not be loaded. Reconnecting…');
        }
    }

    function makeUuid() {
        if (window.crypto?.randomUUID) return window.crypto.randomUUID();
        const bytes = new Uint8Array(16);
        window.crypto.getRandomValues(bytes);
        bytes[6] = (bytes[6] & 0x0f) | 0x40;
        bytes[8] = (bytes[8] & 0x3f) | 0x80;
        const hex = Array.from(bytes, value => value.toString(16).padStart(2, '0')).join('');
        return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
    }

    async function getCallAuthorization(mediaRole = 'camera', requestedScreenShareId = null) {
        const body = { sessionId, mediaRole };
        if (mediaRole === 'screen') body.screenShareId = requestedScreenShareId;
        const { data, error } = await client.functions.invoke('group-agora-token', { body });
        if (error) throw new Error(error.message || 'Could not obtain group-call authorization.');
        if (!data || data.sessionId !== sessionId || typeof data.appId !== 'string' ||
            typeof data.token !== 'string' || typeof data.channelName !== 'string' ||
            !Number.isSafeInteger(data.uid) || data.uid <= 0 || !Number.isFinite(Number(data.expiresAt)) ||
            !Number.isFinite(Number(data.callExpiresAt)) || data.mediaRole !== mediaRole) {
            throw new Error('The group-call authorization response is invalid.');
        }
        if (mediaRole === 'screen' && data.screenShareId !== requestedScreenShareId) {
            throw new Error('The screen-sharing authorization did not match this sharing session.');
        }
        return data;
    }

    async function renewToken() {
        if (!joined || renewing || terminal) return;
        renewing = true;
        try {
            const fresh = await getCallAuthorization('camera');
            if (fresh.appId !== credentials.appId || fresh.channelName !== credentials.channelName || fresh.uid !== credentials.uid) {
                throw new Error('Group-call identity changed during token renewal.');
            }
            await rtcClient.renewToken(fresh.token);
            credentials = fresh;
        } catch (error) {
            console.error('Group-call token renewal failed:', error);
            showError('Your call authorization could not be renewed. Please leave and rejoin if the session is still active.');
        } finally {
            renewing = false;
        }
    }

    async function renewScreenShareToken() {
        if (!screenSharing || !screenRtcClient || !screenCredentials || renewingScreenToken || terminal) return;
        renewingScreenToken = true;
        try {
            const fresh = await getCallAuthorization('screen', screenShareId);
            if (fresh.appId !== screenCredentials.appId || fresh.channelName !== screenCredentials.channelName || fresh.uid !== screenCredentials.uid) {
                throw new Error('Screen-sharing identity changed during token renewal.');
            }
            await screenRtcClient.renewToken(fresh.token);
            screenCredentials = fresh;
        } catch (error) {
            console.error('Screen-sharing token renewal failed:', error);
            showStatus('Screen-sharing authorization could not be renewed. Stop sharing and start again.');
            await stopScreenShare();
        } finally {
            renewingScreenToken = false;
        }
    }

    function subscribeToSession() {
        return new Promise(resolve => {
            const topic = `group-call:${sessionId}`;
            sessionChannel = client.channel(topic, {
                config: {
                    private: true,
                    presence: { key: String(credentials.uid) },
                    broadcast: { self: false },
                },
            })
                .on('presence', { event: 'sync' }, () => renderParticipants())
                .on('broadcast', { event: 'reaction' }, event => showReaction(event?.payload, false))
                .on('postgres_changes', {
                    event: 'UPDATE', schema: 'public', table: 'group_video_call_sessions', filter: `id=eq.${sessionId}`,
                }, payload => {
                    const fresh = payload.new;
                    if (['ended', 'expired'].includes(fresh?.status)) {
                        void finishLocal(fresh.status === 'ended' ? 'The group call was ended by its host.' : 'The group call expired.');
                    }
                })
                .on('postgres_changes', {
                    event: 'INSERT', schema: 'public', table: 'messages', filter: `group_id=eq.${session.group_id}`,
                }, payload => appendChatMessage(payload.new))
                .subscribe(async status => {
                    if (status === 'SUBSCRIBED') {
                        try {
                            await sessionChannel.track(presencePayload());
                            presenceReady = true;
                            chatConnectionStateEl.textContent = 'Live';
                            chatInput.disabled = false;
                            chatSendButton.disabled = false;
                            reactionButtons.forEach(button => { button.disabled = false; });
                            await loadMeetingMessages();
                            renderParticipants();
                            resolve(true);
                        } catch (error) {
                            console.error('Group-call presence setup failed:', error);
                            chatConnectionStateEl.textContent = 'Unavailable';
                            resolve(false);
                        }
                    } else if (['CHANNEL_ERROR', 'TIMED_OUT', 'CLOSED'].includes(status)) {
                        console.warn('Group-call Realtime channel status:', status);
                        chatConnectionStateEl.textContent = 'Offline';
                        showStatus('Video is connected, but live chat and participant presence could not connect. Check the group-call Realtime policies.');
                        resolve(false);
                    }
                });
        });
    }

    async function loadRoster() {
        try {
            const { data, error } = await client.rpc('get_group_member_roster', { p_group_id: session.group_id });
            if (error) throw error;
            (Array.isArray(data) ? data : []).forEach(member => {
                if (member?.user_id) {
                    rosterByUserId.set(member.user_id, {
                        full_name: member.full_name || member.display_name || 'Group member',
                        avatar_url: safeImageUrl(member.avatar_url),
                    });
                }
            });
        } catch (error) {
            console.warn('Meeting participant directory is unavailable; using account display names:', error);
        }
        buildLocalIdentity();
    }

    function formatMessageTime(value) {
        if (!value) return '';
        const date = new Date(value);
        if (!Number.isFinite(date.getTime())) return '';
        return date.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
    }

    function createChatMessage(message) {
        const senderId = message.sender_id;
        const isMine = senderId === currentUser?.id;
        const sender = rosterByUserId.get(senderId);
        const livePresence = getPresenceEntries().find(entry => entry?.user_id === senderId);
        const name = isMine ? displayName : (sender?.full_name || livePresence?.display_name || 'Group member');
        const article = document.createElement('article');
        article.className = `chat-message${isMine ? ' is-mine' : ''}`;
        article.dataset.messageId = String(message.id);
        article.dataset.createdAt = message.created_at || '';

        const meta = document.createElement('div');
        meta.className = 'chat-message-meta';
        const strong = document.createElement('strong');
        strong.textContent = isMine ? 'You' : name;
        const time = document.createElement('time');
        time.dateTime = message.created_at || '';
        time.textContent = formatMessageTime(message.created_at);
        meta.append(strong, time);

        const bubble = document.createElement('div');
        bubble.className = 'chat-bubble';
        bubble.textContent = message.content || '';
        article.append(meta, bubble);
        return article;
    }

    function appendChatMessage(message, { scroll = true } = {}) {
        if (!message || !message.id || seenMessageIds.has(message.id)) return;
        seenMessageIds.add(message.id);
        chatMessagesEl.querySelector('.chat-empty')?.remove();
        const article = createChatMessage(message);
        const nextMessage = Array.from(chatMessagesEl.querySelectorAll('.chat-message')).find(existing => {
            const timeOrder = (existing.dataset.createdAt || '').localeCompare(article.dataset.createdAt || '');
            return timeOrder > 0 || (timeOrder === 0 && existing.dataset.messageId.localeCompare(article.dataset.messageId) > 0);
        });
        chatMessagesEl.insertBefore(article, nextMessage || null);
        if (scroll) chatMessagesEl.scrollTop = chatMessagesEl.scrollHeight;
    }

    async function loadMeetingMessages() {
        try {
            const { data, error } = await client.from('messages')
                .select('id, group_id, sender_id, content, created_at')
                .eq('group_id', session.group_id)
                .order('created_at', { ascending: false })
                .limit(MESSAGE_LIMIT);
            if (error) throw error;
            const rows = (Array.isArray(data) ? data : []).slice().reverse();
            if (!rows.length && !chatMessagesEl.querySelector('.chat-message')) {
                const empty = document.createElement('div');
                empty.className = 'chat-empty';
                empty.textContent = 'No messages yet. Send the first greeting to your group.';
                chatMessagesEl.appendChild(empty);
                return;
            }
            rows.forEach(message => {
                appendChatMessage(message, { scroll: false });
            });
            chatMessagesEl.scrollTop = chatMessagesEl.scrollHeight;
        } catch (error) {
            console.error('Could not load in-meeting group messages:', error);
            if (chatMessagesEl.querySelector('.chat-message')) return;
            chatMessagesEl.replaceChildren();
            const notice = document.createElement('div');
            notice.className = 'chat-empty';
            notice.textContent = 'Group chat is temporarily unavailable. Your video call can continue.';
            chatMessagesEl.appendChild(notice);
        }
    }

    async function sendMeetingMessage(event) {
        event.preventDefault();
        const content = chatInput.value.trim();
        if (!content || !currentUser || !session || !presenceReady || terminal) return;
        chatSendButton.disabled = true;
        try {
            const { data, error } = await client.from('messages').insert({
                sender_id: currentUser.id,
                group_id: session.group_id,
                content,
            }).select('id, group_id, sender_id, content, created_at').single();
            if (error) throw error;
            chatInput.value = '';
            appendChatMessage(data);
        } catch (error) {
            console.error('Could not send in-meeting group message:', error);
            showStatus(error.message || 'Your group message could not be sent.');
        } finally {
            chatSendButton.disabled = !presenceReady || terminal;
            chatInput.focus();
        }
    }

    function showReaction(payload, isLocal) {
        if (!payload || !REACTIONS.has(payload.emoji)) return;
        const toast = document.createElement('div');
        toast.className = 'reaction-toast';
        const emoji = document.createElement('span');
        emoji.textContent = payload.emoji;
        const label = document.createElement('span');
        const actor = payload.display_name || 'A group member';
        label.textContent = `${actor}${isLocal ? ' · You' : ''}`;
        toast.append(emoji, label);
        reactionLayer.appendChild(toast);
        window.setTimeout(() => toast.remove(), 3000);
    }

    async function sendReaction(emoji) {
        if (!REACTIONS.has(emoji) || !sessionChannel || !presenceReady || terminal) return;
        const payload = {
            emoji,
            user_id: currentUser.id,
            display_name: displayName,
            sent_at: new Date().toISOString(),
        };
        showReaction(payload, true);
        try {
            const status = await sessionChannel.send({ type: 'broadcast', event: 'reaction', payload });
            if (status !== 'ok') console.warn('Meeting reaction broadcast status:', status);
        } catch (error) {
            console.warn('Could not send meeting reaction:', error);
        }
    }

    async function startScreenShare() {
        if (!joined || terminal || screenSharing || screenStarting || screenStopping) return;
        screenStarting = true;
        shareScreenButton.disabled = true;
        clearError();
        if (!AgoraRTC?.createScreenVideoTrack || !navigator.mediaDevices?.getDisplayMedia) {
            screenStarting = false;
            shareScreenButton.disabled = true;
            shareScreenButton.title = 'Screen sharing requires a compatible desktop browser';
            showStatus('Screen sharing is not supported by this browser. Use a compatible desktop browser.');
            return;
        }

        let createdTrack = null;
        let nextClient = null;
        const newShareId = makeUuid();
        try {
            // Invoke the screen-capture API directly from the button gesture so the browser picker opens.
            createdTrack = await AgoraRTC.createScreenVideoTrack({
                encoderConfig: '720p_1',
                optimizationMode: 'detail',
            }, 'disable');
            screenTrack = createdTrack;
            screenShareId = newShareId;
            if (terminal || !joined) throw new Error('The group call ended before screen sharing could start.');

            const freshCredentials = await getCallAuthorization('screen', newShareId);
            if (terminal || !joined) throw new Error('The group call ended before screen sharing could start.');
            if (freshCredentials.channelName !== credentials.channelName || freshCredentials.uid === credentials.uid) {
                throw new Error('The screen-sharing identity is invalid for this meeting.');
            }
            screenCredentials = freshCredentials;
            localExtraUids.add(String(freshCredentials.uid));

            nextClient = AgoraRTC.createClient({ mode: 'rtc', codec: 'vp8' });
            screenRtcClient = nextClient;
            nextClient.on('token-privilege-will-expire', () => void renewScreenShareToken());
            await nextClient.join(freshCredentials.appId, freshCredentials.channelName, freshCredentials.token, freshCredentials.uid);
            await nextClient.publish(createdTrack);

            localScreenPlayer.replaceChildren();
            createdTrack.play(localScreenPlayer);
            localScreenTile.classList.remove('hidden');
            screenSharing = true;
            shareScreenButton.querySelector('span').textContent = 'Stop sharing';
            shareScreenButton.classList.add('is-active');
            shareScreenButton.querySelector('i').className = 'fa-solid fa-stop';
            createdTrack.getMediaStreamTrack?.().addEventListener('ended', () => {
                void stopScreenShare();
            }, { once: true });
            await updatePresence();
            renderParticipants();
            showStatus('You are sharing your screen with the group.');
        } catch (error) {
            console.warn('Screen sharing could not start:', error);
            if (nextClient) {
                try { await nextClient.leave(); } catch (_) { /* best-effort cleanup */ }
            }
            if (createdTrack) {
                try { createdTrack.stop(); createdTrack.close(); } catch (_) { /* best-effort cleanup */ }
            }
            if (screenCredentials?.uid) localExtraUids.delete(String(screenCredentials.uid));
            screenRtcClient = null;
            screenTrack = null;
            screenCredentials = null;
            screenShareId = null;
            screenSharing = false;
            localScreenTile.classList.add('hidden');
            localScreenPlayer.replaceChildren();
            shareScreenButton.querySelector('span').textContent = 'Share screen';
            shareScreenButton.classList.remove('is-active');
            shareScreenButton.querySelector('i').className = 'fa-solid fa-display';
            if (!terminal && (error?.name === 'NotAllowedError' || error?.name === 'AbortError')) {
                showStatus('Screen sharing was cancelled. Your camera and microphone are still connected.');
            } else if (!terminal) {
                showStatus(error?.message || 'Screen sharing could not be started.');
            }
        } finally {
            screenStarting = false;
            shareScreenButton.disabled = !joined || terminal || !AgoraRTC?.createScreenVideoTrack || !navigator.mediaDevices?.getDisplayMedia || /Android|iPhone|iPad|iPod/i.test(navigator.userAgent);
        }
    }

    async function stopScreenShare() {
        if (screenStopping || (!screenTrack && !screenRtcClient)) return;
        screenStopping = true;
        const oldTrack = screenTrack;
        const oldClient = screenRtcClient;
        const oldUid = screenCredentials?.uid;
        screenTrack = null;
        screenRtcClient = null;
        screenCredentials = null;
        screenShareId = null;
        screenSharing = false;
        if (oldUid) localExtraUids.delete(String(oldUid));

        try {
            if (oldClient && oldTrack) await oldClient.unpublish(oldTrack);
        } catch (error) {
            console.warn('Screen track unpublish warning:', error);
        }
        try { oldTrack?.stop(); } catch (_) { /* best effort */ }
        try { oldTrack?.close(); } catch (_) { /* best effort */ }
        try { if (oldClient) await oldClient.leave(); } catch (error) { console.warn('Screen client leave warning:', error); }

        localScreenTile.classList.add('hidden');
        localScreenPlayer.replaceChildren();
        shareScreenButton.querySelector('span').textContent = 'Share screen';
        shareScreenButton.classList.remove('is-active');
        shareScreenButton.querySelector('i').className = 'fa-solid fa-display';
        if (presenceReady && !terminal) await updatePresence();
        renderParticipants();
        if (!terminal) showStatus('Screen sharing stopped. Your camera and microphone remain connected.');
        screenStopping = false;
    }

    async function startCall() {
        if (joined || joining || terminal) return;
        joining = true;
        showStatus('Connecting your camera and microphone…');
        try {
            if (!window.AgoraRTC) throw new Error('Agora video service did not load.');
            credentials = await getCallAuthorization('camera');
            rtcClient = AgoraRTC.createClient({ mode: 'rtc', codec: 'vp8' });
            rtcClient.on('user-published', onUserPublished);
            rtcClient.on('user-unpublished', (user, mediaType) => {
                const key = String(user.uid);
                const tile = remoteUsers.get(key);
                if (!tile) return;
                if (mediaType === 'video') {
                    if (isScreenUid(user.uid)) {
                        removeRemoteUser(user.uid);
                    } else {
                        tile.player.replaceChildren();
                        tile.placeholder.classList.remove('hidden');
                        tile.placeholderText.textContent = 'Camera is off';
                    }
                }
            });
            rtcClient.on('user-joined', () => updateParticipantCount());
            rtcClient.on('user-left', user => removeRemoteUser(user.uid));
            rtcClient.on('token-privilege-will-expire', () => void renewToken());
            rtcClient.on('connection-state-change', state => {
                if (terminal) return;
                if (state === 'DISCONNECTED') showStatus('Connection lost. Checking call availability…');
                else if (state === 'RECONNECTING') showStatus('Reconnecting to the group call…');
                else if (state === 'CONNECTED') showStatus('Connected to the group call.');
            });
            rtcClient.on('network-quality', quality => {
                const level = Math.max(Number(quality?.uplinkNetworkQuality) || 0, Number(quality?.downlinkNetworkQuality) || 0);
                const labels = { 0: 'Unknown', 1: 'Excellent', 2: 'Good', 3: 'Fair', 4: 'Weak', 5: 'Poor', 6: 'Disconnected' };
                networkQualityEl.textContent = `Connection: ${labels[level] || 'Checking'}`;
                networkQualityEl.style.color = level >= 5 ? '#fca5a5' : level >= 3 ? '#fcd34d' : '#d7e1ef';
            });
            if (typeof AgoraRTC.on === 'function') {
                AgoraRTC.on('autoplay-failed', () => {
                    showStatus('Your browser blocked media autoplay. Click inside the meeting page to enable audio playback.');
                });
            }

            await rtcClient.join(credentials.appId, credentials.channelName, credentials.token, credentials.uid);
            joined = true;
            audioTrack = await AgoraRTC.createMicrophoneAudioTrack();
            videoTrack = await AgoraRTC.createCameraVideoTrack();
            localPlayer.replaceChildren();
            localPlaceholder.classList.add('hidden');
            videoTrack.play(localPlayer);
            await rtcClient.publish([audioTrack, videoTrack]);

            micButton.disabled = false;
            cameraButton.disabled = false;
            const canShareScreen = !!AgoraRTC.createScreenVideoTrack && !!navigator.mediaDevices?.getDisplayMedia && !/Android|iPhone|iPad|iPod/i.test(navigator.userAgent);
            shareScreenButton.disabled = !canShareScreen;
            shareScreenButton.title = canShareScreen ? 'Share your screen, an application window or a browser tab' : 'Screen sharing requires a compatible desktop browser';
            muted = false;
            cameraOff = false;
            updateLocalStateLabels();
            renderParticipants();
            const realtimeConnected = await subscribeToSession();
            showStatus(realtimeConnected
                ? 'You are connected. Your group can now chat, react and share screens.'
                : 'Video is connected. Live chat, participant presence and reactions are waiting for Realtime authorization.');

            if (Number(credentials.callExpiresAt) > 0) {
                expiryTimer = window.setTimeout(() => {
                    showStatus('The group call session has expired.');
                    void finishLocal('This group call has expired.');
                }, Math.max(1000, Number(credentials.callExpiresAt) * 1000 - Date.now()));
            }
        } catch (error) {
            console.error('Group call startup failed:', error);
            await releaseMedia();
            showError(error.message || 'Unable to join the group call.');
        } finally {
            joining = false;
        }
    }

    async function releaseMedia() {
        micButton.disabled = true;
        cameraButton.disabled = true;
        shareScreenButton.disabled = true;
        if (audioTrack) {
            try { audioTrack.stop(); audioTrack.close(); } catch (_) { /* best effort */ }
            audioTrack = null;
        }
        if (videoTrack) {
            try { videoTrack.stop(); videoTrack.close(); } catch (_) { /* best effort */ }
            videoTrack = null;
        }
        if (rtcClient && joined) {
            try { await rtcClient.leave(); } catch (error) { console.warn('Agora leave warning:', error); }
        }
        joined = false;
    }

    async function finishLocal(message) {
        if (terminal) return;
        terminal = true;
        if (expiryTimer) clearTimeout(expiryTimer);
        await stopScreenShare();
        if (sessionChannel) {
            try { if (presenceReady) await sessionChannel.untrack(); } catch (_) { /* best effort */ }
            try { await client.removeChannel(sessionChannel); } catch (_) { /* best effort */ }
            sessionChannel = null;
        }
        presenceReady = false;
        reactionButtons.forEach(button => { button.disabled = true; });
        chatInput.disabled = true;
        chatSendButton.disabled = true;
        await releaseMedia();

        roomStatePill.replaceChildren();
        const endedDot = document.createElement('span');
        endedDot.className = 'meeting-ended-dot';
        roomStatePill.append(endedDot, document.createTextNode(' Ended'));
        chatConnectionStateEl.textContent = 'Ended';
        participantCountEl.textContent = '0 participants';
        participantPanelCountEl.textContent = '0 here';
        participantsListEl.replaceChildren();
        const endedNotice = document.createElement('div');
        endedNotice.className = 'chat-empty';
        endedNotice.textContent = 'This meeting has ended.';
        participantsListEl.appendChild(endedNotice);
        remoteUsers.forEach(tile => tile.article.remove());
        remoteUsers.clear();
        knownRemoteScreenUids.clear();
        remoteEmpty.classList.remove('hidden');
        remoteEmpty.textContent = 'This group meeting has ended.';
        localPlayer.replaceChildren();
        localPlaceholder.classList.remove('hidden');
        localPlaceholder.querySelector('span:last-child').textContent = 'This meeting has ended.';
        reactionLayer.replaceChildren();

        if (message) showStatus(message);
        leaveButton.querySelector('span').textContent = 'Return to Group Chat';
        endButton.classList.add('hidden');
    }

    async function leaveCall() {
        if (!session?.group_id) {
            window.location.replace('groups.html');
            return;
        }
        if (!terminal) await finishLocal('You left the group call.');
        window.location.replace(`group-chat.html?groupId=${encodeURIComponent(session.group_id)}`);
    }

    async function endCallForEveryone() {
        if (ending || terminal) return;
        ending = true;
        endButton.disabled = true;
        try {
            const { error } = await client.rpc('end_group_video_call', { p_session_id: sessionId });
            if (error) throw error;
            await finishLocal('The group call has ended for everyone.');
        } catch (error) {
            console.error('Unable to end group call:', error);
            showError(error.message || 'Unable to end the group call.');
        } finally {
            ending = false;
            endButton.disabled = false;
        }
    }

    async function initialize() {
        try {
            if (!UUID.test(sessionId || '')) throw new Error('A valid group-call session ID is required.');
            if (!client) throw new Error('The Supabase client is unavailable.');
            const { data: authData, error: authError } = await client.auth.getUser();
            if (authError || !authData?.user) {
                window.location.replace('login.html');
                return;
            }
            currentUser = authData.user;

            const { data: sessionRow, error: sessionError } = await client.from('group_video_call_sessions')
                .select('id, group_id, church_id, created_by, status, expires_at')
                .eq('id', sessionId).maybeSingle();
            if (sessionError || !sessionRow) throw new Error('This group call was not found or you do not have access.');
            if (sessionRow.status !== 'active' || Date.parse(sessionRow.expires_at) <= Date.now()) {
                throw new Error('This group call has expired or has already ended.');
            }
            session = sessionRow;

            const { data: group, error: groupError } = await client.from('groups')
                .select('name').eq('id', session.group_id).maybeSingle();
            if (groupError || !group) throw new Error('The group for this call could not be loaded.');
            groupNameEl.textContent = group.name || 'Group Video Call';
            document.title = `${group.name || 'Group'} Meeting | BelieversMeet`;
            document.getElementById('back-link').href = `group-chat.html?groupId=${encodeURIComponent(session.group_id)}`;

            await loadRoster();
            const { data: canEndCall, error: canEndCallError } = await client.rpc('can_end_group_video_call', { p_session_id: sessionId });
            if (canEndCallError) throw canEndCallError;
            if (canEndCall === true) endButton.classList.remove('hidden');

            await startCall();
        } catch (error) {
            console.error('Group call initialization failed:', error);
            showError(error.message || 'Unable to initialize this group call.');
            micButton.disabled = true;
            cameraButton.disabled = true;
            shareScreenButton.disabled = true;
            chatConnectionStateEl.textContent = 'Unavailable';
        }
    }

    micButton.addEventListener('click', async () => {
        if (!audioTrack || !joined || terminal) return;
        try {
            muted = !muted;
            await audioTrack.setEnabled(!muted);
            micButton.classList.toggle('is-active', muted);
            micButton.querySelector('i').className = muted ? 'fa-solid fa-microphone-slash' : 'fa-solid fa-microphone';
            micButton.querySelector('span').textContent = muted ? 'Unmute' : 'Mute';
            updateLocalStateLabels();
            await updatePresence();
            renderParticipants();
        } catch (error) {
            muted = !muted;
            showError('Could not change your microphone state. Check browser and device permissions.');
            console.error('Group-call microphone toggle failed:', error);
        }
    });

    cameraButton.addEventListener('click', async () => {
        if (!videoTrack || !joined || terminal) return;
        try {
            cameraOff = !cameraOff;
            await videoTrack.setEnabled(!cameraOff);
            cameraButton.classList.toggle('is-active', cameraOff);
            cameraButton.querySelector('i').className = cameraOff ? 'fa-solid fa-video-slash' : 'fa-solid fa-video';
            cameraButton.querySelector('span').textContent = cameraOff ? 'Turn camera on' : 'Turn camera off';
            updateLocalStateLabels();
            if (cameraOff) localPlaceholder.classList.remove('hidden');
            else localPlaceholder.classList.add('hidden');
            if (cameraOff) localPlaceholder.querySelector('span:last-child').textContent = 'Your camera is off';
            await updatePresence();
            renderParticipants();
        } catch (error) {
            cameraOff = !cameraOff;
            showError('Could not change your camera state. Check browser and device permissions.');
            console.error('Group-call camera toggle failed:', error);
        }
    });

    shareScreenButton.addEventListener('click', () => {
        if (screenSharing) void stopScreenShare();
        else void startScreenShare();
    });
    reactionButtons.forEach(button => button.addEventListener('click', () => void sendReaction(button.dataset.reaction)));
    chatForm.addEventListener('submit', sendMeetingMessage);
    leaveButton.addEventListener('click', () => void leaveCall());
    endButton.addEventListener('click', () => void endCallForEveryone());

    void initialize();

    window.addEventListener('beforeunload', () => {
        if (expiryTimer) clearTimeout(expiryTimer);
        try { screenTrack?.close(); } catch (_) { /* best effort */ }
        try { audioTrack?.close(); } catch (_) { /* best effort */ }
        try { videoTrack?.close(); } catch (_) { /* best effort */ }
        if (screenRtcClient) void screenRtcClient.leave();
        if (rtcClient && joined) void rtcClient.leave();
    });
})();
